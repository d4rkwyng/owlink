import Foundation

/// Find in Files: walks a folder, skips excluded paths, binaries and big
/// files, and reports every matching line. Runs off the main thread,
/// streams results in batches and can be cancelled.
public struct FileSearchOptions: Sendable {
    public var root: URL
    public var query: String
    public var regex: Bool
    public var caseSensitive: Bool
    /// File-name globs to search ("*.swift"); empty means every file. A
    /// glob with a "/" is matched against the path relative to `root`.
    public var include: [String]
    /// Globs for files or folders to skip, matched against each path
    /// component's name (and the relative path if the glob has a "/").
    public var exclude: [String]
    public var maxResults: Int
    public var maxFileSize: Int
    /// Skip what the tree's .gitignore files (and .git/info/exclude) ignore.
    public var respectGitIgnore: Bool

    public static let defaultExclude = [".git", "node_modules", "build", "dist"]

    public init(root: URL, query: String, regex: Bool = false, caseSensitive: Bool = false,
                include: [String] = [], exclude: [String] = FileSearchOptions.defaultExclude,
                maxResults: Int = 10_000, maxFileSize: Int = 20 * 1024 * 1024, respectGitIgnore: Bool = false) {
        self.root = root
        self.query = query
        self.regex = regex
        self.caseSensitive = caseSensitive
        self.include = include
        self.exclude = exclude
        self.maxResults = maxResults
        self.maxFileSize = maxFileSize
        self.respectGitIgnore = respectGitIgnore
    }

    /// "*.swift, *.md;*.txt" → ["*.swift", "*.md", "*.txt"].
    public static func globs(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }).map(String.init).filter { !$0.isEmpty }
    }
}

public struct FileSearchResult: Sendable, Equatable {
    /// Whether `range` of `document` still holds what was found: a result
    /// can be older than the file (edited, or renamed and another put there).
    public func isStill(at range: NSRange, in document: NSString) -> Bool {
        guard range.location >= 0, NSMaxRange(range) <= document.length else { return false }
        let line = text as NSString
        guard let shown = ranges.first, shown.location >= 0, NSMaxRange(shown) <= line.length else { return true }
        // `text` is cut to one line: a longer match begins with it.
        let n = min(shown.length, range.length)
        return document.substring(with: NSRange(location: range.location, length: n))
            == line.substring(with: NSRange(location: shown.location, length: n))
    }

    public var url: URL
    public var relativePath: String
    /// 1-based.
    public var line: Int
    /// 1-based, in UTF-16 units, of the first match on the line.
    public var column: Int
    /// The line, cut to 400 UTF-16 units around the first match.
    public var text: String
    /// The matches within `text`.
    public var ranges: [NSRange]
    /// Up to the first 400 nonempty matches on the line, in UTF-16 offsets
    /// into the decoded file (line endings normalized to LF, BOM dropped).
    public var matchRanges: [NSRange] = []
    /// The whole match `column` points at, in the same offsets as
    /// `matchRanges`: not cut to the line or to `text`, so a match over
    /// several lines (or past the 400 units kept) can still be selected whole.
    public var primaryRange: NSRange?
    /// The file's modification date and size when it was searched.
    public var stamp: DiskStamp?

    public init(url: URL, relativePath: String, line: Int, column: Int, text: String, ranges: [NSRange],
                matchRanges: [NSRange] = [], primaryRange: NSRange? = nil, stamp: DiskStamp? = nil) {
        self.url = url
        self.relativePath = relativePath
        self.line = line
        self.column = column
        self.text = text
        self.ranges = ranges
        self.matchRanges = matchRanges
        self.primaryRange = primaryRange
        self.stamp = stamp
    }
}

public struct FileSearchSummary: Sendable, Equatable {
    public var filesSearched = 0
    public var filesMatched = 0
    public var results = 0
    public var skippedBinary = 0
    public var skippedLarge = 0
    public var skippedUnreadable = 0
    /// Files skipped as .binary, .tooLarge, or .unreadable, in path order.
    public var skippedFiles: [SkippedFile] = []
    public var truncated = false
    public var cancelled = false
}

public final class FileSearch: @unchecked Sendable {
    // Nonempty matches do not overlap, so the preview fits at most this many.
    private static let previewLength = 400

    public let options: FileSearchOptions
    private let lock = NSLock()
    private var _cancelled = false

    /// Tests only: run around each file's read (TextCodec.ReadHooks).
    public let readHooks: TextCodec.ReadHooks?

    public init(_ options: FileSearchOptions, readHooks: TextCodec.ReadHooks? = nil) {
        self.options = options
        self.readHooks = readHooks
    }

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    public func cancel() { lock.lock(); _cancelled = true; lock.unlock() }

    /// Starts on a background queue. `batch` and `done` are called on
    /// `callbackQueue` (results arrive in batches, at most every ~50 ms).
    public func start(callbackQueue: DispatchQueue = .main,
                      batch: @escaping @Sendable ([FileSearchResult]) -> Void,
                      done: @escaping @Sendable (Result<FileSearchSummary, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var pending: [FileSearchResult] = []
            var last = Date()
            do {
                let summary = try run { r in
                    pending.append(r)
                    if pending.count >= 200 || Date().timeIntervalSince(last) > 0.05 {
                        let b = pending
                        pending = []
                        last = Date()
                        callbackQueue.async { batch(b) }
                    }
                }
                let b = pending
                callbackQueue.async {
                    if !b.isEmpty { batch(b) }
                    done(.success(summary))
                }
            } catch {
                callbackQueue.async { done(.failure(error)) }
            }
        }
    }

    /// Searches synchronously on the calling thread.
    public func run(_ found: (FileSearchResult) -> Void) throws -> FileSearchSummary {
        let re = try FindEngine.regex(options.query, FindOptions(regex: options.regex, caseSensitive: options.caseSensitive))
        var summary = FileSearchSummary()
        let root = options.root.standardizedFileURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let ignore = options.respectGitIgnore ? GitIgnore(folder: root) : nil
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in true }) else { return summary }
        // Collect first and sort, so results come in a stable order (the
        // enumerator's order is the file system's).
        var files: [(URL, String, Int, Date?)] = []
        while let obj = walker.nextObject() {
            if isCancelled { summary.cancelled = true; return summary }
            guard let url = obj as? URL else { continue }
            let path = url.resolvingSymlinksInPath().path
            // Its place in the root by the path bytes (FolderTree.relativePath):
            // a text prefix test fused "root/" with a name starting with a
            // combining mark and fell back to the basename, so two files
            // showed as one name and filters saw the wrong string. One that
            // resolves outside the root is skipped.
            guard let rel = FolderTree.relativePath(of: URL(fileURLWithPath: path), in: root), !rel.isEmpty else { continue }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if isExcluded(rel) || ignore?.isIgnored(URL(fileURLWithPath: path), isDirectory: v.isDirectory == true) == true {
                if v.isDirectory == true { walker.skipDescendants() }
                continue
            }
            guard v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            guard isIncluded(rel) else { continue }
            files.append((url, rel, v.fileSize ?? 0, v.contentModificationDate))
        }
        files.sort { $0.1.localizedStandardCompare($1.1) == .orderedAscending }

        for (url, rel, size, modified) in files {
            if isCancelled { summary.cancelled = true; break }
            func skip(_ reason: ReplaceSkip) {
                switch reason {
                case .binary: summary.skippedBinary += 1
                case .tooLarge: summary.skippedLarge += 1
                case .unreadable: summary.skippedUnreadable += 1
                default: break
                }
                summary.skippedFiles.append(SkippedFile(url: url, relativePath: rel, reason: reason))
            }
            if size > options.maxFileSize { skip(.tooLarge); continue }
            // Bytes of its own, not mapped: a file rewritten in place while
            // it's decoded gave text and line endings from other bytes. And
            // a regular file still: one swapped for a FIFO since the walk
            // blocked the search for good.
            // The size limit again on the file as opened and as read: it
            // may have grown, or been replaced, since the walk.
            readHooks?.before?(url)
            let data: Data
            do {
                data = try TextCodec.snapshot(of: url, maxBytes: options.maxFileSize)
            } catch {
                skip(TextCodec.isTooLarge(error) ? .tooLarge : .unreadable)
                continue
            }
            readHooks?.after?(url)
            if Self.looksBinary(data) { skip(.binary); continue }
            guard let decoded = TextCodec.decode(data) else { skip(.binary); continue }
            summary.filesSearched += 1
            let text = decoded.text as NSString
            var index: LineIndex?
            var lastLine = -1
            var fileHit = false
            var binary = false
            var stop = false
            re.enumerateMatches(in: decoded.text, range: NSRange(location: 0, length: text.length)) { m, _, flag in
                guard let r = m?.range, r.length > 0 else { return }
                if index == nil {
                    // The rest of Replace's binary rule, only for a file with a match: it would add a quarter to the
                    // time of a search over files without one.
                    if FileReplace.skipsAsBinary(data) { binary = true; flag.pointee = true; return }
                    index = LineIndex(text)
                }
                let line = index!.line(containing: r.location)
                let content = index!.contentRange(ofLine: line)
                // One result per matching line.
                if line == lastLine { return }
                lastLine = line
                fileHit = true
                // FileReplace searches each candidate file again when planning edits.
                var ranges: [NSRange] = []
                var fileRanges: [NSRange] = []
                re.enumerateMatches(in: decoded.text, range: content) { mm, _, lineStop in
                    if let rr = mm?.range, rr.length > 0 {
                        fileRanges.append(rr)
                        ranges.append(NSRange(location: rr.location - content.location, length: rr.length))
                        if fileRanges.count == Self.previewLength { lineStop.pointee = true }
                    }
                }
                // A match over several lines (or past the snippet) is not found again
                // inside this one line: keep the match found, its part on the line to highlight.
                if !fileRanges.contains(where: { $0.location == r.location }) {
                    fileRanges.append(r)
                    fileRanges.sort { $0.location < $1.location }
                    let onLine = min(NSMaxRange(r), NSMaxRange(content)) - r.location
                    if onLine > 0 {
                        ranges.append(NSRange(location: r.location - content.location, length: onLine))
                        ranges.sort { $0.location < $1.location }
                    }
                }
                var lineText = text.substring(with: content)
                var shift = 0
                let lineLen = (lineText as NSString).length
                if lineLen > Self.previewLength {
                    let first = ranges.first?.location ?? 0
                    shift = max(0, min(first - 100, lineLen - Self.previewLength))
                    lineText = (lineText as NSString).substring(with: NSRange(location: shift, length: Self.previewLength))
                    ranges = ranges.compactMap {
                        let loc = $0.location - shift
                        return loc >= 0 && loc + $0.length <= Self.previewLength ? NSRange(location: loc, length: $0.length) : nil
                    }
                }
                found(FileSearchResult(url: url, relativePath: rel, line: line + 1, column: r.location - content.location + 1,
                                       text: lineText, ranges: ranges, matchRanges: fileRanges, primaryRange: r,
                                       stamp: DiskStamp(modified: modified, size: size)))
                summary.results += 1
                if summary.results >= self.options.maxResults { summary.truncated = true; stop = true; flag.pointee = true }
                if summary.results % 256 == 0, self.isCancelled { stop = true; flag.pointee = true }
            }
            if binary { summary.filesSearched -= 1; skip(.binary); continue }
            if fileHit { summary.filesMatched += 1 }
            if stop {
                if isCancelled { summary.cancelled = true }
                break
            }
        }
        return summary
    }

    /// Whether a search with `options` would visit the file at `url`: it is
    /// a regular file (not a symbolic link) inside the root, not excluded,
    /// not ignored (when .gitignore is respected) and included by the
    /// Include globs. The same rules as the walk in `run`, for files that
    /// come from somewhere else (open tabs, astra-181).
    public static func visits(_ url: URL, options: FileSearchOptions) -> (relativePath: String, size: Int)? {
        let root = options.root.standardizedFileURL.resolvingSymlinksInPath()
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        let path = url.resolvingSymlinksInPath().path
        guard let rel = FolderTree.relativePath(of: URL(fileURLWithPath: path), in: root), !rel.isEmpty else { return nil }
        let search = FileSearch(options)
        if search.isExcluded(rel) { return nil }
        if options.respectGitIgnore, GitIgnore(folder: root).isIgnored(URL(fileURLWithPath: path), isDirectory: false) { return nil }
        guard search.isIncluded(rel) else { return nil }
        return (rel, Int(st.st_size))
    }

    /// A NUL byte in the first 8 KB (UTF-16 files with a BOM excepted).
    public static func looksBinary(_ data: Data) -> Bool {
        let head = data.prefix(8192)
        if TextCodec.hasUTF32BOM(data) { return true }
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return false }
        return head.contains(0)
    }

    /// Filters split at the "/" bytes (FolderTree.components): a slash
    /// before a combining mark is one Swift character.
    func isExcluded(_ rel: String) -> Bool {
        let comps = FolderTree.components(rel)
        for g in options.exclude {
            if g.utf8.contains(0x2f) {
                if Self.glob(g, rel) { return true }
            } else if comps.contains(where: { Self.glob(g, $0) }) {
                return true
            }
        }
        return false
    }

    func isIncluded(_ rel: String) -> Bool {
        guard !options.include.isEmpty else { return true }
        let name = FolderTree.components(rel).last ?? rel
        return options.include.contains { g in g.utf8.contains(0x2f) ? Self.glob(g, rel) : Self.glob(g, name) }
    }

    /// Shell-style glob (`*`, `?`, `[...]`), via fnmatch(3). `**/` in a
    /// path glob matches any number of folders. `**/` and the folders are
    /// found by the "/" bytes, so a name starting with a combining mark
    /// after them is still its own.
    public static func glob(_ pattern: String, _ s: String) -> Bool {
        if pattern.utf8.starts(with: "**/".utf8) {
            let rest = String(decoding: pattern.utf8.dropFirst(3), as: UTF8.self)
            if glob(rest, s) { return true }
            var parts = FolderTree.components(s)
            while parts.count > 1 {
                parts.removeFirst()
                if glob(rest, parts.joined(separator: "/")) { return true }
            }
            return false
        }
        let folders = pattern.utf8.split(separator: 0x2f, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        if folders.count > 1, folders.contains("**") { return glob(folders: folders, FolderTree.components(s)) }
        // FNM_PATHNAME: `*`, `?`, and `[...]` never match a "/".
        return fnmatch(pattern, s, FNM_PATHNAME) == 0
    }

    /// A path glob with a `**` of its own further in, as in .gitignore: `a/**/b` is `b` at any depth in `a`, also
    /// right in it, and `a/**` is everything in `a` (astra-892). `reach[k]`: the names so far can be the pattern's
    /// first k parts.
    private static func glob(folders pattern: [String], _ names: [String]) -> Bool {
        func skipping(_ r: [Bool]) -> [Bool] {
            var r = r
            // Any number of folders can be none, except at the end.
            for k in pattern.indices.dropLast() where pattern[k] == "**" && r[k] { r[k + 1] = true }
            return r
        }
        var reach = [Bool](repeating: false, count: pattern.count + 1)
        reach[0] = true
        reach = skipping(reach)
        for name in names {
            var next = [Bool](repeating: false, count: pattern.count + 1)
            for k in pattern.indices where reach[k] {
                if pattern[k] == "**" {
                    next[k] = true
                    next[k + 1] = true
                } else if fnmatch(pattern[k], name, FNM_PATHNAME) == 0 {
                    next[k + 1] = true
                }
            }
            reach = skipping(next)
        }
        return reach[pattern.count]
    }
}
