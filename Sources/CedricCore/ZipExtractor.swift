import Foundation

/// Extracts files and folders from an untrusted zip.
///
/// - Nothing outside the chosen folder: every name on disk is one plain
///   component from `ZipContents`; links are never made.
/// - Nothing is overwritten: all is written in a new, hidden folder beside
///   the result and then moved to a name that is free ("a 2.txt").
/// - The disk isn't filled: the declared sizes must fit with room to
///   spare, and an entry can't grow past its declared size.
/// - Stopped or failed, it leaves nothing behind. A damaged or unreadable
///   entry is skipped and reported; the rest is extracted.
public struct ZipExtractor: Sendable {
    public enum Failure: Error, Equatable {
        case notEnoughRoom(needed: Int, available: Int)
        /// None of what was asked for could be extracted.
        case nothingExtracted([Skipped])
    }

    public enum Reason: Sendable, Equatable {
        case problem(ZipNode.Problem), damaged
        /// The disk refused it (a name too long, say).
        case notWritten(String)
    }

    public struct Skipped: Sendable, Equatable {
        public var name: String
        public var reason: Reason
    }

    public struct Result: Sendable {
        /// The files and folders made in the destination.
        public var created: [URL] = []
        public var files = 0
        public var skipped: [Skipped] = []
    }

    /// Always left free on the disk.
    static let reserve = 500 << 20

    let contents: ZipContents
    /// The zip's quarantine mark, put on each file so macOS still checks it.
    let quarantine: [UInt8]?
    /// Tests: the free space to believe.
    var available: Int?

    public init(_ contents: ZipContents, zip: URL?) {
        self.contents = contents
        quarantine = zip.flatMap { Self.quarantine(of: $0) }
    }

    /// Everything: into a new folder named `name`, or, when the zip holds
    /// one file or folder at its top, as that.
    public func extractAll(named name: String, into destination: URL, isCancelled: @escaping () -> Bool = { false },
                           progress: (Int) -> Void = { _ in }) throws -> Result {
        try extract(contents.roots, wrapper: contents.roots.count == 1 ? nil : name, into: destination, isCancelled: isCancelled, progress: progress)
    }

    /// The chosen files and folders, each directly in `destination`.
    /// `progress` gets the bytes written so far. Blocks: call it off the
    /// main thread. Throws CancellationError when `isCancelled` says so.
    public func extract(_ nodes: [ZipNode], wrapper: String? = nil, into destination: URL, isCancelled: @escaping () -> Bool = { false },
                        progress: (Int) -> Void = { _ in }) throws -> Result {
        try extract(nodes, wrapper: wrapper, as: nil, into: destination, isCancelled: isCancelled, progress: progress)
    }

    /// One file or folder as `url` (dragged out: the place it was dropped).
    /// If something is there already, it gets the next free name instead.
    public func extract(_ node: ZipNode, to url: URL, isCancelled: @escaping () -> Bool = { false },
                        progress: (Int) -> Void = { _ in }) throws -> Result {
        // The same name: as the zip spells it (a URL respells accents).
        let name = url.lastPathComponent == node.name ? node.name : url.lastPathComponent
        return try extract([node], wrapper: nil, as: name, into: url.deletingLastPathComponent(), isCancelled: isCancelled, progress: progress)
    }

    /// `name`: what the (one) item is called in `destination`; nil is its own name.
    private func extract(_ nodes: [ZipNode], wrapper: String?, as name: String?, into destination: URL, isCancelled: @escaping () -> Bool,
                         progress: (Int) -> Void) throws -> Result {
        try checkRoom(nodes, at: destination)
        let work = destination.appendingPathComponent(".Owlink extracting \(UUID().uuidString)", isDirectory: true)
        guard mkdir(work.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: work) }
        var run = Run(archive: contents.archive, quarantine: quarantine, isCancelled: isCancelled)
        var made: [(path: String, name: String)] = []
        try withoutActuallyEscaping(progress) { p in
            for n in nodes { if let path = try run.write(n, in: work.path, progress: p) { made.append((path, n.name)) } }
        }
        // Folders alone don't count when every file in them was skipped.
        guard !made.isEmpty, run.files > 0 || run.skipped.isEmpty else { throw Failure.nothingExtracted(run.skipped) }
        if isCancelled() { throw CancellationError() }
        var result = Result(files: run.files, skipped: run.skipped)
        if let wrapper {
            chmod(work.path, 0o755)
            result.created = [try Self.move(work.path, into: destination, named: Self.plain(wrapper))]
        } else {
            do {
                for item in made { result.created.append(try Self.move(item.path, into: destination, named: name ?? item.name)) }
            } catch {
                // All or nothing: these are ours, made a moment ago.
                for url in result.created { try? FileManager.default.removeItem(at: url) }
                throw error
            }
        }
        return result
    }

    private func checkRoom(_ nodes: [ZipNode], at destination: URL) throws {
        var needed = 0
        func count(_ n: ZipNode) {
            if n.isDirectory { n.children.forEach(count) }
            guard n.isDirectory || n.problem == nil else { return }
            // Whole disk blocks: many tiny files take more than their bytes.
            let (sum, overflow) = needed.addingReportingOverflow((n.isDirectory ? 0 : min(n.size, .max / 2)) + 4096)
            needed = overflow ? .max : sum
        }
        nodes.forEach(count)
        guard let free = available ?? Self.freeSpace(at: destination) else { return }
        guard needed <= free - Self.reserve else { throw Failure.notEnoughRoom(needed: needed, available: max(0, free - Self.reserve)) }
    }

    /// Nil when the volume doesn't say (some network ones answer 0).
    static func freeSpace(at url: URL) -> Int? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let n = v?.volumeAvailableCapacityForImportantUsage, n > 0 { return Int(n) }
        return v?.volumeAvailableCapacity.flatMap { $0 > 0 ? $0 : nil }
    }

    /// A name for one item: no separators, not `.` or `..`, not hidden by accident.
    static func plain(_ name: String) -> String {
        let s = name.replacingOccurrences(of: "/", with: "-")
        return s.isEmpty || s == "." || s == ".." ? "Archive" : s
    }

    /// "a.txt", then "a 2.txt", "a 3.txt"…
    static func candidate(_ name: String, _ n: Int) -> String {
        if n == 1 { return name }
        let ns = name as NSString, ext = ns.pathExtension
        return ext.isEmpty ? "\(name) \(n)" : "\(ns.deletingPathExtension) \(n).\(ext)"
    }

    /// Moves `item` to the first free name. The move itself refuses an
    /// existing one, so a file made in the meantime is safe too.
    private static func move(_ item: String, into folder: URL, named name: String) throws -> URL {
        for n in 1...10_000 {
            let to = folder.path + "/" + candidate(name, n)
            if renamex_np(item, to, UInt32(RENAME_EXCL)) == 0 { return URL(fileURLWithPath: to) }
            switch errno {
            case EEXIST, ENOTEMPTY: continue
            case ENOTSUP, EINVAL:
                // A volume without exclusive rename: FileManager refuses an existing name.
                var st = stat()
                if lstat(to, &st) == 0 { continue }
                try FileManager.default.moveItem(atPath: item, toPath: to)
                return URL(fileURLWithPath: to)
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        throw POSIXError(.EEXIST)
    }

    static let quarantineName = "com.apple.quarantine"

    private static func quarantine(of url: URL) -> [UInt8]? {
        let n = getxattr(url.path, quarantineName, nil, 0, 0, 0)
        guard n > 0, n < 4096 else { return nil }
        var value = [UInt8](repeating: 0, count: n)
        let got = getxattr(url.path, quarantineName, &value, n, 0, 0)
        return got > 0 ? Array(value.prefix(got)) : nil
    }

    /// One extraction under way.
    ///
    /// Paths are strings here, not URLs: a URL respells accented names
    /// (decomposed), and the zip's own bytes are kept.
    private struct Run {
        let archive: ZipArchive
        let quarantine: [UInt8]?
        let isCancelled: () -> Bool
        var files = 0
        var bytes = 0
        var skipped: [Skipped] = []

        /// Writes a node in `folder` (ours alone); nil if it was skipped.
        mutating func write(_ n: ZipNode, in folder: String, progress: (Int) -> Void) throws -> String? {
            if isCancelled() { throw CancellationError() }
            if let problem = n.problem { skipped.append(Skipped(name: n.name, reason: .problem(problem))); return nil }
            do {
                if n.isDirectory {
                    let path = try create(n.name, in: folder) { mkdir($0, 0o755) }.path
                    for c in n.children { _ = try write(c, in: path, progress: progress) }
                    setDate(n, path)
                    return path
                }
                return try writeFile(n, in: folder, progress: progress)
            } catch let e as POSIXError where [.ENAMETOOLONG, .EILSEQ, .EINVAL].contains(e.code) {
                skipped.append(Skipped(name: n.name, reason: .notWritten(e.localizedDescription)))
                return nil
            }
        }

        private mutating func writeFile(_ n: ZipNode, in folder: String, progress: (Int) -> Void) throws -> String? {
            guard let entry = n.entry else { return nil }
            let (path, fd) = try create(n.name, in: folder) { open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600) }
            defer { close(fd) }
            let before = bytes
            do {
                try archive.stream(entry, isCancelled: isCancelled) { piece in
                    var done = 0
                    while done < piece.count {
                        let w = Darwin.write(fd, piece.baseAddress! + done, piece.count - done)
                        if w < 0, errno == EINTR { continue }
                        guard w > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                        done += w
                    }
                    bytes += piece.count
                    progress(bytes)
                }
            } catch let e where e is ZipArchive.ZipError || e is OfficeLimitError {
                unlink(path)
                bytes = before + entry.size
                skipped.append(Skipped(name: n.name, reason: .damaged))
                return nil
            }
            // Read and write for the owner always; never setuid and the like.
            let mode = entry.unixMode == 0 ? 0o644 : entry.unixMode & 0o755 | 0o600
            fchmod(fd, mode_t(mode))
            if let quarantine { fsetxattr(fd, ZipExtractor.quarantineName, quarantine, quarantine.count, 0, 0) }
            setDate(n, path)
            files += 1
            return path
        }

        /// The first free name in `folder`: two entries with one name (or
        /// names that differ only in case) both survive.
        private func create(_ name: String, in folder: String, _ make: (String) -> Int32) throws -> (path: String, result: Int32) {
            for i in 1...10_000 {
                let path = folder + "/" + ZipExtractor.candidate(name, i)
                let r = make(path)
                if r >= 0 { return (path, r) }
                guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            throw POSIXError(.EEXIST)
        }

        private func setDate(_ n: ZipNode, _ path: String) {
            guard let date = n.entry?.modified else { return }
            var times = [timeval(tv_sec: Int(date.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(date.timeIntervalSince1970), tv_usec: 0)]
            utimes(path, &times)
        }
    }
}

/// An extraction running in the background, that can be stopped.
public final class ZipExtraction: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let group = DispatchGroup()

    public init() {}

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// Stops it at the next piece; `done` gets CancellationError.
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }

    /// Quitting: stops it and waits (briefly) until its files are gone.
    public func cancelAndWait() {
        cancel()
        _ = group.wait(timeout: .now() + 5)
    }

    /// Extracts one item to `url` on the calling thread (a file promise's
    /// queue), so that `cancel` and `cancelAndWait` work for it too.
    public func run(_ extractor: ZipExtractor, _ node: ZipNode, to url: URL, progress: (Int) -> Void = { _ in }) throws -> ZipExtractor.Result {
        group.enter()
        defer { group.leave() }
        return try extractor.extract(node, to: url, isCancelled: { self.isCancelled }, progress: progress)
    }

    /// `nodes` nil is everything, in a folder named `name`. `progress`
    /// (bytes written, at most ten times a second) and `done` come on the
    /// main queue.
    public static func start(_ extractor: ZipExtractor, nodes: [ZipNode]?, named name: String, into folder: URL,
                             progress: @escaping @MainActor @Sendable (Int) -> Void,
                             done: @escaping @MainActor @Sendable (Swift.Result<ZipExtractor.Result, any Error>) -> Void) -> ZipExtraction {
        let job = ZipExtraction()
        DispatchQueue.global(qos: .userInitiated).async(group: job.group) {
            var last = DispatchTime.now().uptimeNanoseconds
            let report: (Int) -> Void = { bytes in
                let now = DispatchTime.now().uptimeNanoseconds
                guard now - last > 100_000_000 else { return }
                last = now
                DispatchQueue.main.async { MainActor.assumeIsolated { progress(bytes) } }
            }
            let result = Swift.Result {
                if let nodes { return try extractor.extract(nodes, into: folder, isCancelled: { job.isCancelled }, progress: report) }
                return try extractor.extractAll(named: name, into: folder, isCancelled: { job.isCancelled }, progress: report)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
        return job
    }
}

/// What the zip views say.
public enum ZipText {
    /// "12 files, 3.4 MB".
    public static func summary(files: Int, size: Int) -> String {
        let bytes = ImageInfoText.fileSize(Int64(size))
        return files == 1 ? String(localized: "1 file, \(bytes)") : String(localized: "\(files) files, \(bytes)")
    }

    /// Beside a listed entry that can't be extracted.
    public static func note(_ p: ZipNode.Problem) -> String {
        switch p {
        case .unsafePath: return String(localized: "unsafe path")
        case .link: return String(localized: "link")
        case .encrypted: return String(localized: "password protected")
        case .unsupported: return String(localized: "unknown compression")
        }
    }

    /// Title and details when a file in the zip can't be opened from the list.
    public static func cantShow(_ name: String, _ problem: ZipNode.Problem?) -> (title: String, detail: String) {
        let title = String(localized: "“\(name)” can’t be opened")
        switch problem {
        case .encrypted: return (title, String(localized: "It is password protected."))
        case .link: return (title, String(localized: "It is a link to another file."))
        case .unsafePath: return (title, String(localized: "Its path leads outside the zip."))
        case .unsupported: return (title, String(localized: "Owlink doesn’t know how it is compressed."))
        case nil: return (title, String(localized: "It isn’t text or another kind of file Owlink shows. To use it in another app, drag it to Finder or choose Extract Selected."))
        }
    }

    /// The zip can't be listed.
    public static func cantOpen(_ error: any Error, name: String) -> String {
        if case OfficeLimitError.tooLarge = error { return String(localized: "“\(name)” holds too many files to list.") }
        if error is POSIXError { return String(localized: "“\(name)” couldn’t be read.") }
        return String(localized: "“\(name)” is damaged or incomplete, so its contents can’t be listed.")
    }

    /// Title and details when an extraction failed; nil when it was stopped.
    public static func failure(_ error: any Error) -> (title: String, detail: String)? {
        switch error {
        case is CancellationError: return nil
        case ZipExtractor.Failure.notEnoughRoom(let needed, let available):
            return (String(localized: "Not enough room to extract"),
                    String(localized: "This needs \(ImageInfoText.fileSize(Int64(needed))), and \(ImageInfoText.fileSize(Int64(available))) can be used. Nothing was extracted."))
        case ZipExtractor.Failure.nothingExtracted(let skipped):
            return (String(localized: "Nothing could be extracted"), list(skipped))
        case let e as POSIXError where e.code == .ENOSPC:
            return (String(localized: "The disk is full"), String(localized: "Nothing was extracted."))
        default: return (String(localized: "Couldn’t extract"), error.localizedDescription)
        }
    }

    /// Title and details when some entries were left out; nil when none were.
    public static func leftOut(_ skipped: [ZipExtractor.Skipped]) -> (title: String, detail: String)? {
        guard !skipped.isEmpty else { return nil }
        return (skipped.count == 1 ? String(localized: "1 item wasn’t extracted") : String(localized: "\(skipped.count) items weren’t extracted"), list(skipped))
    }

    private static func list(_ skipped: [ZipExtractor.Skipped]) -> String {
        var lines = skipped.prefix(8).map { s -> String in
            let why: String
            switch s.reason {
            case .problem(let p): why = note(p)
            case .damaged: why = String(localized: "damaged")
            case .notWritten(let e): why = e
            }
            return "\(s.name.prefix(80)): \(why)"
        }
        if skipped.count > 8 { lines.append(String(localized: "and \(skipped.count - 8) more")) }
        return lines.joined(separator: "\n")
    }
}
