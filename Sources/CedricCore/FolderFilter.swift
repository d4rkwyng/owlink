import Foundation

/// The folder sidebar's filter field (0.6.4): every file and folder name
/// below the root, read once off the main thread when the user first
/// types in the field, then narrowed by each keystroke in memory. Names
/// match by substring, ignoring case and diacritics; a typed `/` matches
/// against the path below the root instead (`src/view`). The result is a
/// tree of the matches with the folders above them, so each match shows
/// where it is.
///
/// Foundation only, so the iPad port can reuse it.
public struct FolderIndex: Sendable {
    /// Paths relative to the root, `/`-separated.
    public private(set) var paths: [String] = []
    public private(set) var isDirectory: [Bool] = []
    public private(set) var isHidden: [Bool] = []
    public private(set) var isSymlink: [Bool] = []
    public private(set) var isAlias: [Bool] = []
    /// Folded (lowercased, no diacritics) UTF-8 names, back to back.
    private var nameBytes: [UInt8] = []
    private var nameStart: [Int32] = [0]
    /// Folded paths, back to back (for a query with a `/`).
    private var pathBytes: [UInt8] = []
    private var pathStart: [Int32] = [0]
    /// Stopped at `limit` entries: the rest of the folder isn't searched.
    public private(set) var isTruncated = false

    public var count: Int { paths.count }

    public init() {}

    /// Folds a name or query the way the index stores names.
    public static func fold(_ s: String) -> [UInt8] {
        // ASCII is most names: lowercase it byte by byte; anything else
        // goes through Foundation's folding.
        let u = s.utf8
        if u.allSatisfy({ $0 < 0x80 }) {
            return u.map { ($0 >= 0x41 && $0 <= 0x5a) ? $0 + 0x20 : $0 }
        }
        return Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
    }

    public mutating func append(path: String, isDirectory dir: Bool, isHidden hidden: Bool = false,
                                isSymlink link: Bool = false, isAlias: Bool = false) {
        paths.append(path)
        isDirectory.append(dir)
        isHidden.append(hidden)
        isSymlink.append(link)
        self.isAlias.append(isAlias)
        let name = FolderTree.components(path).last ?? path
        nameBytes += Self.fold(name)
        nameStart.append(Int32(nameBytes.count))
        pathBytes += Self.fold(path)
        pathStart.append(Int32(pathBytes.count))
    }

    /// Reads every entry below `root`: the sidebar's rules (`.git` and
    /// `.DS_Store` never; hidden ones only with `showHidden`; packages
    /// are files and aren't entered; symbolic links aren't followed, so a
    /// link can't loop). Stops after `limit` entries (`isTruncated`).
    /// `cancelled` is polled every few hundred entries.
    public static func build(root: URL, showHidden: Bool, limit: Int = 200_000,
                             cancelled: () -> Bool = { false }) -> FolderIndex {
        var index = FolderIndex()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !showHidden { options.insert(.skipsHiddenFiles) }
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: options,
                                                     errorHandler: { _, _ in true }) else { return index }
        let rootPath = root.standardizedFileURL
        // The enumerator may spell paths with the root's links resolved (/private/var).
        let realRoot = rootPath.resolvingSymlinksInPath()
        let prefix = Array((rootPath.path.hasSuffix("/") ? rootPath.path : rootPath.path + "/").utf8)
        var n = 0
        while let u = e.nextObject() as? URL {
            n += 1
            if n % 512 == 0, cancelled() { break }
            let name = u.lastPathComponent
            let v = try? u.resourceValues(forKeys: Set(keys))
            if FolderTree.alwaysHidden.contains(name) {
                if v?.isDirectory == true { e.skipDescendants() }
                continue
            }
            // The enumerator builds each URL under the root as given: cut its
            // bytes (no standardizing per entry); anything else the slow way.
            let p = u.path.utf8
            let rel: String
            if p.count > prefix.count, p.starts(with: prefix) {
                rel = String(decoding: p.dropFirst(prefix.count), as: UTF8.self)
            } else if let r = FolderTree.relativePath(of: u, in: rootPath) ?? FolderTree.relativePath(of: u, in: realRoot), !r.isEmpty {
                rel = r
            } else { continue }
            let link = v?.isSymbolicLink ?? false
            let alias = !link && v?.isAliasFile == true
            let dir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false) && !link && !alias
            if index.count >= limit { index.isTruncated = true; break }
            index.append(path: rel, isDirectory: dir || (link && isFolderLink(u)),
                         isHidden: v?.isHidden ?? name.hasPrefix("."), isSymlink: link, isAlias: alias)
        }
        return index
    }

    private static func isFolderLink(_ u: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// The indexes of the entries matching `query` (empty: none), at most
    /// `limit`, in index order. `total` is every match, past the limit too.
    public func matches(_ query: String, limit: Int = .max) -> (indexes: [Int], total: Int) {
        let q = Self.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return ([], 0) }
        let byPath = q.contains(0x2f)
        var out: [Int] = []
        var total = 0
        (byPath ? pathBytes : nameBytes).withUnsafeBufferPointer { bytes in
            let starts = byPath ? pathStart : nameStart
            for i in 0..<paths.count {
                let a = Int(starts[i]), b = Int(starts[i + 1])
                if Self.contains(bytes, a, b, q) {
                    total += 1
                    if out.count < limit { out.append(i) }
                }
            }
        }
        return (out, total)
    }

    /// Whether `bytes[a..<b]` contains `q`.
    @inline(__always)
    private static func contains(_ bytes: UnsafeBufferPointer<UInt8>, _ a: Int, _ b: Int, _ q: [UInt8]) -> Bool {
        let len = b - a
        let n = q.count
        guard len >= n, let base = bytes.baseAddress else { return false }
        return q.withUnsafeBufferPointer { qb in
            guard let needle = qb.baseAddress else { return false }
            return memmem(base.advanced(by: a), len, needle, n) != nil
        }
    }
}

/// A filter's result as a tree: the matches and the folders above them.
/// At most `limit` matches (300 by default) are put in the tree: past
/// that the user types more, and opening thousands of rows on every
/// keystroke would make typing lag.
public struct FolderFilterResult {
    /// A root standing in for the folder's: its loaded descendants are
    /// the matches and their folders (Finder's order). A matching folder
    /// with nothing matching below it is left unlisted, so expanding it
    /// lists its whole contents.
    public let root: FolderNode
    /// Matches in the tree (at most the limit asked for).
    public let shown: Int
    /// Every match (more than `shown` when the limit cut it short).
    public let total: Int
    /// The folders to expand to show every match: relative paths, parents first.
    public let expand: [String]
    /// The same folders as nodes of `root`, parents first.
    public let expandNodes: [FolderNode]

    /// Builds the tree for `query` from `index` below `rootURL`.
    public static func make(_ index: FolderIndex, query: String, rootURL: URL, limit: Int = 300) -> FolderFilterResult {
        let (hits, total) = index.matches(query, limit: limit)
        // Folder relative path -> its entries in the result.
        var listing = FolderTree.PathMap<[FolderEntry]>()
        var listed = Set<FolderTree.PathKey>()
        var matchedFolders = Set<FolderTree.PathKey>()
        listing[""] = []
        listed.insert(FolderTree.PathKey(""))
        for i in hits {
            let path = index.paths[i]
            let parts = FolderTree.components(path)
            var parent = ""
            for (k, name) in parts.enumerated() {
                let rel = parent.isEmpty ? name : parent + "/" + name
                let isLast = k == parts.count - 1
                let key = FolderTree.PathKey(rel)
                if !listed.contains(key) {
                    listed.insert(key)
                    let dir = isLast ? index.isDirectory[i] : true
                    let hidden = isLast ? index.isHidden[i] : name.hasPrefix(".")
                    listing[parent, default: []].append(FolderEntry(name: name, isDirectory: dir, isHidden: hidden,
                                                                     isSymlink: isLast && index.isSymlink[i],
                                                                     isAlias: isLast && index.isAlias[i]))
                    if dir && !isLast { listing[rel] = listing[rel] ?? [] }
                }
                if isLast && index.isDirectory[i] { matchedFolders.insert(key) }
                if !isLast, listing[rel] == nil { listing[rel] = [] }
                parent = rel
            }
        }
        let root = FolderNode(root: rootURL)
        var expand: [String] = []
        var expandNodes: [FolderNode] = []
        func fill(_ node: FolderNode, _ rel: String) {
            guard let entries = listing[rel] else { return }
            // A matching folder with no match below it: left unlisted.
            if entries.isEmpty, matchedFolders.contains(FolderTree.PathKey(rel)), !rel.isEmpty { return }
            node.apply(FolderTree.sorted(entries))
            if !rel.isEmpty { expand.append(rel); expandNodes.append(node) }
            for c in node.children ?? [] where c.isDirectory {
                fill(c, rel.isEmpty ? c.name : rel + "/" + c.name)
            }
        }
        fill(root, "")
        return FolderFilterResult(root: root, shown: hits.count, total: total, expand: expand, expandNodes: expandNodes)
    }
}

extension FolderTree.PathMap {
    subscript(_ key: String, default value: @autoclosure () -> Value) -> Value {
        get { self[key] ?? value() }
        set { self[key] = newValue }
    }
}

/// When the filter's index must be read again (0.6.4 review): a change
/// on disk can land while a read is under way, and that read may already
/// have passed the changed folder. Each change bumps a generation; a read
/// remembers the one it started at, and when it ends it is current only if
/// nothing changed meanwhile. Otherwise the index stays stale and the
/// caller reads it again at once. Not thread-safe: the main thread owns it.
public struct FolderIndexRefresh: Equatable, Sendable {
    public private(set) var generation = 0
    public private(set) var isBuilding = false
    /// No index yet, or one older than the last change.
    public private(set) var isStale = true

    public init() {}

    /// Something below the root changed (FSEvents, a file operation, the
    /// hidden-files setting).
    public mutating func changed() {
        generation += 1
        isStale = true
    }

    /// Starts a read: the token to hand to `finish`, or nil if one is
    /// already under way (its `finish` will ask for another if needed).
    public mutating func start() -> Int? {
        guard !isBuilding else { return nil }
        isBuilding = true
        return generation
    }

    /// The read started with `token` ended. Returns true if a change came
    /// in during it: the index it produced is still stale, read again.
    @discardableResult
    public mutating func finish(_ token: Int) -> Bool {
        isBuilding = false
        if token == generation {
            isStale = false
            return false
        }
        isStale = true
        return true
    }
}
