import CryptoKit
import Foundation

/// The SHA-256 of a file's bytes, fed as they come (FileTail's appends) or whole.
public struct ContentHasher: Sendable {
    private var sha = SHA256()
    public init() {}
    public mutating func update(_ data: Data) { sha.update(data: data) }
    /// The digest of everything fed so far; more can follow.
    public var digest: Data { Data(sha.finalize()) }

    public static func digest(of data: Data) -> Data { Data(SHA256.hash(data: data)) }

    /// `data`'s digest and what `work` makes of the same bytes.
    public static func digest<T>(of data: Data, while work: @Sendable () -> T) -> (digest: Data, made: T) {
        sideBySide(data.count, { digest(of: data) }, work)
    }

    /// What `hash` and `work` make of the same `count` bytes: side by side
    /// for a big file, so opening one takes no longer than decoding it. (The
    /// calling thread does one of the two itself: nothing waits for a free
    /// thread of the pool.)
    static func sideBySide<H, T>(_ count: Int, _ hash: @Sendable () -> H, _ work: @Sendable () -> T) -> (H, T) {
        guard count >= 4 << 20 else { return (hash(), work()) }
        // Each is set by one of the two, and read once both are done.
        nonisolated(unsafe) var sum: H?
        nonisolated(unsafe) var made: T?
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            if i == 0 { made = work() } else { sum = hash() }
        }
        return (sum!, made!)
    }
}

/// Whether an open file is still what its tab last read or wrote, looking
/// at the bytes when its date, size and identity can't tell (pat-01,
/// astra-593). A program that writes in place, keeps the size and puts the
/// date back leaves only another change time, as do a chmod, a Finder tag,
/// a rename (our own save's too) and iCloud's bookkeeping. So when only the
/// change time moved, the file is read and its digest compared with the
/// stamp's: the same bytes are no change, whoever touched them.
public struct DiskCheck: Sendable {
    /// Why the file is looked at.
    public enum Purpose: Sendable {
        /// Noticing a change (a window becoming key, the file watch). A
        /// file iCloud has evicted isn't downloaded for this.
        case look
        /// A save is about to write over it: on a volume whose change time
        /// can't be relied on, the bytes are compared even when every
        /// field matches.
        case save
    }

    public var status: DiskStamp.Status
    /// The file as this check saw it (nil: it can't be read), for the
    /// writer (`seen`): any write after it, even one during the comparison,
    /// has another change time.
    public var seen: DiskStamp.Exact?
    /// The stamp from the same `stat` as `seen`.
    public var current: DiskStamp?
    /// What the tab should know the file by from now on: `known`, with the
    /// change time brought up to date once the bytes were found the same
    /// (so they aren't compared again for the same tag or chmod).
    public var stamp: DiskStamp?
    /// What the writer may write over (`expecting`). No file was there: none
    /// at all, so one that comes back before the write (a share mounted
    /// again, a move undone) is refused, even with the bytes the tab knows:
    /// nobody compared them, and the next ⌘S does.
    public var expected: DiskStamp? { seen == nil ? DiskStamp(modified: nil) : stamp }

    /// `progress`: how far the read of the bytes has got, and a cancel,
    /// after which the result means nothing. `trustsChangeTime`: tests
    /// only (nil: by the volume).
    public static func run(known: DiskStamp?, at url: URL, for purpose: Purpose, progress: LoadProgress? = nil, trustsChangeTime: Bool? = nil) -> DiskCheck {
        // Nil only for a limit.
        check(known, at: url, for: purpose, readingBelow: nil, progress, trustsChangeTime) ?? DiskCheck(status: .changed, stamp: known)
    }

    /// Whether a save of `data` may take the place of the file at `url`, last read or written as `known` (nil: nothing
    /// is known, or the person chose to replace it). Unlike `run`, a file put there anew with the same bytes, as a sync
    /// service does, is no change; nor is one that already holds `data`. For a document that only asks when text could
    /// be lost (iOS). It may read the whole file: not for the main thread.
    public static func mayReplace(_ known: DiskStamp?, at url: URL, with data: Data) -> Bool {
        guard run(known: known, at: url, for: .save).status == .changed else { return true }
        let fd = open(SafePaths.writeTarget(for: url).path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, known?.size == Int(st.st_size) || data.count == Int(st.st_size),
              let found = DiskContent.digest(fd, expecting: st) else { return false }
        return found == known?.digest || found == ContentHasher.digest(of: data)
    }

    /// `run` for the main thread: nil when it would take reading the bytes
    /// of a big file (`DiskReloadPolicy.backgroundThreshold`), or of one
    /// iCloud has evicted, whatever its size (the read downloads it), and
    /// the caller runs it off the main thread instead. Decided from the same
    /// `stat` as the check, so a file that grows or a touch that lands
    /// meanwhile can't make it read a big one.
    public static func runWithoutBigRead(known: DiskStamp?, at url: URL, for purpose: Purpose, trustsChangeTime: Bool? = nil) -> DiskCheck? {
        check(known, at: url, for: purpose, readingBelow: DiskReloadPolicy.backgroundThreshold, nil, trustsChangeTime)
    }

    /// `dataless`: tests put their own answer in (no test can evict a file).
    static func check(_ known: DiskStamp?, at url: URL, for purpose: Purpose, readingBelow limit: Int64?, _ progress: LoadProgress?,
                      _ trustsChangeTime: Bool?, dataless: (stat) -> Bool = DiskContent.isDataless) -> DiskCheck? {
        let path = SafePaths.writeTarget(for: url).path
        // Again when the file was touched while its bytes were compared.
        for _ in 0..<3 {
            var st = stat()
            guard stat(path, &st) == 0 else {
                let exists = FileManager.default.fileExists(atPath: url.path)
                return DiskCheck(status: DiskStamp.status(known: known, current: nil, exists: exists), stamp: known)
            }
            let current = DiskStamp(st)
            func result(_ status: DiskStamp.Status, _ stamp: DiskStamp? = known) -> DiskCheck {
                DiskCheck(status: status, seen: DiskStamp.Exact(st), current: current, stamp: stamp)
            }
            if DiskStamp.changed(known: known, current: current) { return result(.changed) }
            // No change time known (DiskStamp.restored says when): as before.
            guard let known, let then = known.changeTime else { return result(.same) }
            if then == current.changeTime {
                if purpose == .look || (trustsChangeTime ?? DiskContent.trustsChangeTime(path)) { return result(.same) }
            } else if purpose == .look, dataless(st) {
                return result(.same)
            }
            // Nothing to compare the bytes with: ask rather than guess.
            guard let digest = known.digest else { return result(.changed) }
            if let limit, Int64(st.st_size) >= limit || dataless(st) { return nil }
            let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return result(.changed) }
            defer { close(fd) }
            switch DiskContent.compare(fd, with: digest, expecting: st, progress) {
            case .same:
                var stamp = known
                stamp.changeTime = current.changeTime
                return result(.same, stamp)
            case .different: return result(.changed)
            case .touched: continue
            }
        }
        // Written to all the time.
        let now = DiskStamp.Exact.of(url)
        return DiskCheck(status: .changed, seen: now?.exact, current: now?.stamp, stamp: known)
    }

    /// `run` to look, unless that takes reading the file's bytes: then nil,
    /// and for a big file the caller runs it off the main thread. Decided
    /// from one `stat`, so a touch landing meanwhile can't make it read.
    /// `.save` (a clean tab's ⌘S, left to the background): nil too where
    /// the change time can't be relied on, as `run` compares the bytes there.
    public static func quickLook(known: DiskStamp?, at url: URL, for purpose: Purpose = .look, trustsChangeTime: Bool? = nil) -> DiskCheck? {
        var st = stat()
        let path = SafePaths.writeTarget(for: url).path
        guard stat(path, &st) == 0 else {
            let exists = FileManager.default.fileExists(atPath: url.path)
            return DiskCheck(status: DiskStamp.status(known: known, current: nil, exists: exists), stamp: known)
        }
        let current = DiskStamp(st)
        let changed = DiskStamp.changed(known: known, current: current)
        if !changed, let known, known.digest != nil, let then = known.changeTime, then != current.changeTime, !DiskContent.isDataless(st) { return nil }
        if !changed, case .save = purpose, let known, known.digest != nil, known.changeTime != nil,
           !(trustsChangeTime ?? DiskContent.trustsChangeTime(path)) { return nil }
        // Without a digest another change time counts as a change (`run`).
        let moved = known?.digest == nil && known?.changeTime != nil && known?.changeTime != current.changeTime && !DiskContent.isDataless(st)
        return DiskCheck(status: changed || moved ? .changed : .same, seen: DiskStamp.Exact(st), current: current, stamp: known)
    }

    /// The file at `url` now, for an answer about it later (the conflict
    /// sheet, Keep Mine): its stamp with its digest. Without one when it is
    /// over `maxBytes`, can't be read or changes meanwhile: any later touch
    /// then counts as a change, and the next ⌘S asks. (On a volume whose
    /// change time may not show a touch, hashed whatever its size.) No file
    /// there: a stamp without a date, so one that appears since is a change.
    public static func snapshot(_ url: URL, maxBytes: Int = 64 << 20, progress: LoadProgress? = nil, trustsChangeTime: Bool? = nil) -> DiskStamp {
        stamp(of: url, maxBytes: maxBytes, readingBelow: nil, progress, trustsChangeTime) ?? DiskStamp(modified: nil)
    }

    /// `snapshot` for the main thread: nil when it would take reading a big
    /// file, as `runWithoutBigRead`. The caller takes it off the main
    /// thread then, with no `maxBytes`, so the writer needn't read the file
    /// to have something to compare with.
    public static func snapshotWithoutBigRead(_ url: URL) -> DiskStamp? {
        stamp(of: url, maxBytes: .max, readingBelow: DiskReloadPolicy.backgroundThreshold, nil, nil)
    }

    private static func stamp(of url: URL, maxBytes: Int, readingBelow limit: Int64?, _ progress: LoadProgress?, _ trustsChangeTime: Bool?) -> DiskStamp? {
        let path = SafePaths.writeTarget(for: url).path
        var stamp = DiskStamp(modified: nil)
        // Again when the file was touched (a tag, a chmod) while its bytes
        // were read: without its digest, Keep would ask about the same bytes.
        for _ in 0..<3 {
            var st = stat()
            guard stat(path, &st) == 0 else { return DiskStamp(modified: nil) }
            stamp = DiskStamp(st)
            guard !DiskContent.isDataless(st),
                  Int(st.st_size) <= maxBytes || !(trustsChangeTime ?? DiskContent.trustsChangeTime(path)) else { return stamp }
            if let limit, Int64(st.st_size) >= limit { return nil }
            let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return stamp }
            defer { close(fd) }
            stamp.digest = DiskContent.digest(fd, expecting: st, progress)
            var now = stat()
            if stamp.digest != nil || progress?.isCancelled == true || fstat(fd, &now) != 0 || DiskStamp.Exact(st).matches(now) { return stamp }
        }
        return stamp
    }

    /// Whether a look may answer for the tab while a comparison (`running`:
    /// its purpose) is still on: not a plain look that saw nothing while a
    /// save's comparison runs, which would drop the answer that says more.
    public static func counts(_ found: DiskStamp.Status, for purpose: Purpose, during running: Purpose?) -> Bool {
        !(running == .save && purpose == .look && found == .same)
    }

    /// Keep Mine: whether the file read for it is still the version that
    /// was there at the click (nil: none was). Another one written in
    /// between is a change nobody has seen.
    public static func keeps(clicked: DiskStamp?, read: DiskStamp) -> Bool {
        guard let clicked else { return read.modified == nil }
        return clicked == read && clicked.changeTime == read.changeTime
    }

    /// What a tab was when a check of its file started off the main thread.
    /// The result is used only if all of it still holds: otherwise the tab
    /// was saved, reloaded or saved elsewhere meanwhile, and the result is
    /// about something else. An edit of the tab's text doesn't matter: the
    /// question is about the file, and a save writes the text as it is
    /// when it writes.
    public struct Ticket: Sendable {
        let url: URL?
        let stamp: DiskStamp
        let replacements: Int

        /// `replacements`: how many times the tab's whole text was
        /// replaced, for a read that will replace it again: a link pointed
        /// at another file and back leaves the same stamp.
        public init(url: URL?, stamp: DiskStamp, replacements: Int = 0) {
            self.url = url
            self.stamp = stamp
            self.replacements = replacements
        }

        public func holds(url: URL?, stamp: DiskStamp, replacements: Int = 0) -> Bool {
            self.url == url && self.stamp.isExactly(stamp) && self.replacements == replacements
        }
    }

    /// Whether iCloud has evicted the file at `url`: reading it downloads it.
    public static func isEvicted(_ url: URL) -> Bool {
        var st = stat()
        return stat(SafePaths.writeTarget(for: url).path, &st) == 0 && DiskContent.isDataless(st)
    }
}

/// A file's bytes on disk against a digest, through one open descriptor.
enum DiskContent {
    enum Comparison { case same, different, touched }

    #if DEBUG
    /// Tests only: holds the hook a test sets, so the task-local keeps a
    /// nominal value, never a bare closure (TaskLocalTypeLintTests).
    struct WillRead: Sendable {
        let run: @Sendable () -> Void
        init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    }

    /// Tests only: called before a file's bytes are read to be hashed, by
    /// the task that set it (tests run side by side).
    @TaskLocal static var willRead: WillRead?
    #endif

    /// Whether the file open at `fd`, the one `st` describes, holds the
    /// bytes `digest` was made of. `touched`: it isn't that file, or it
    /// was written or touched since `st` (nothing is known then).
    static func compare(_ fd: Int32, with digest: Data, expecting st: stat, _ progress: LoadProgress? = nil) -> Comparison {
        guard st.st_mode & S_IFMT == S_IFREG else { return .different }
        let seen = DiskStamp.Exact(st)
        var now = stat()
        guard fstat(fd, &now) == 0, seen.matches(now) else { return .touched }
        guard let found = self.digest(fd, expecting: st, progress) else {
            // Unreadable is as good as different: never a reason to overwrite.
            return fstat(fd, &now) == 0 && seen.matches(now) ? .different : .touched
        }
        return found == digest ? .same : .different
    }

    /// The digest of the whole file open at `fd`, read a piece at a time;
    /// nil if it can't be read, or isn't exactly the file `st` describes
    /// before and after, or `progress` was cancelled.
    static func digest(_ fd: Int32, expecting st: stat, _ progress: LoadProgress? = nil) -> Data? {
        #if DEBUG
        willRead?.run()
        #endif
        let seen = DiskStamp.Exact(st)
        var now = stat()
        guard st.st_mode & S_IFMT == S_IFREG, fstat(fd, &now) == 0, seen.matches(now) else { return nil }
        var sha = SHA256()
        var buffer = [UInt8](repeating: 0, count: min(max(Int(st.st_size), 1), 1 << 20))
        var at: off_t = 0
        progress?.begin(total: Int(st.st_size))
        while at < st.st_size {
            if progress?.isCancelled == true { return nil }
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, at) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            buffer.withUnsafeBytes { sha.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            at += off_t(n)
            progress?.advance(to: Int(at))
        }
        guard at == st.st_size, fstat(fd, &now) == 0, seen.matches(now) else { return nil }
        return Data(sha.finalize())
    }

    /// Whether `name` in the open folder `dir` is still the file `known`
    /// describes: its fields, and its bytes when its change time moved or
    /// (`trusted` false) says nothing; with no digest to compare them
    /// with, not known to be. For a writer's last look, through
    /// the folder it renames in. Nil: there is no such file to look at.
    static func holds(_ known: DiskStamp, name: String, in dir: Int32, trusted: Bool) -> Bool? {
        for _ in 0..<3 {
            var st = stat()
            var code: Int32 = 0
            repeat { code = fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? 0 : errno } while code == EINTR
            // Only "no such file" is gone; a look that failed has seen nothing.
            guard code == 0 else { return code == ENOENT ? nil : false }
            let current = DiskStamp(st)
            if DiskStamp.changed(known: known, current: current) { return false }
            guard known.modified != nil, let then = known.changeTime else { return true }
            if then == current.changeTime, trusted { return true }
            guard let digest = known.digest else { return false }
            let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            switch compare(fd, with: digest, expecting: st) {
            case .same:
                // Still the file at this name, not one put there while it was read.
                var now = stat()
                if fstatat(dir, name, &now, AT_SYMLINK_NOFOLLOW) == 0, DiskStamp.Exact(st).matches(now) { return true }
            case .different: return false
            case .touched: break
            }
        }
        return false
    }

    /// Whether every write on `path`'s volume shows in its change time.
    /// APFS keeps one to the nanosecond. Others don't promise it: HFS+ has
    /// whole seconds, FAT has none (the date stands in for it), and a
    /// server's is whatever the server says. There an edit made while a
    /// save's last comparison runs, with the date put back, can still be
    /// missed: no stat shows it.
    static func trustsChangeTime(_ path: String) -> Bool {
        var fs = statfs()
        return statfs(path, &fs) == 0 && isAPFS(fs)
    }

    static func trustsChangeTime(_ fd: Int32) -> Bool {
        var fs = statfs()
        return fstatfs(fd, &fs) == 0 && isAPFS(fs)
    }

    private static func isAPFS(_ fs: statfs) -> Bool {
        withUnsafeBytes(of: fs.f_fstypename) { $0.prefix(5).elementsEqual(Array("apfs\0".utf8)) }
    }

    /// iCloud has evicted the file's bytes (SF_DATALESS): reading it
    /// downloads it. Evicting moves the change time and nothing else.
    static func isDataless(_ st: stat) -> Bool {
        #if os(macOS) || os(iOS)
        return st.st_flags & 0x4000_0000 != 0
        #else
        return false
        #endif
    }
}

extension KeepOverDisk {
    /// `action(edited:shown:now:)` from a save's check of the file against
    /// the stamp the sheet was put up with: an edit that kept the date and
    /// the size while the sheet was open asks again too.
    public static func action(edited: EditedState, check: DiskCheck) -> Action {
        if check.status == .changed { return .askAgain }
        return action(edited: edited, shown: check.stamp, now: check.current)
    }
}
