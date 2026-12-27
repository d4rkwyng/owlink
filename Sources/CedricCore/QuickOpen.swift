import Foundation

/// File › Open Quickly… (0.4.0; CommandPalette.swift in the app): the
/// command palette's file mode. Pure and Foundation only, so the index,
/// the ranking and the query prefixes are unit-tested here.
///
/// - **Query prefixes**, as in VS Code: `#` searches the headings of the
///   current Markdown document, `>` the menu commands; anything else in
///   file mode is a file name.
/// - **The index** (`FileIndex`) lists the sidebar's folder breadth first,
///   so the files nearest the top are in it when the cap stops the walk.
///   Hidden files follow the sidebar's Show Hidden Files switch, and what
///   the folder's .gitignore files ignore is left out (`FolderIgnore`).
///   Folders reached through a symbolic link are not walked (no loops, no
///   file listed twice). Built off the main thread; a change the folder
///   watcher reports re-lists that folder only (`refresh`).
/// - **Ranking** (`FileMatchIndex`): CommandMatcher's fuzzy scoring, on
///   the file name first (a name match always beats a match that needs the
///   folders), else on the whole relative path, which is also what a query
///   with a `/` in it matches ("app/del" finds Sources/CedricApp/AppDelegate.swift).
///   A query made of the name's word starts ("fs", FolderSidebar.swift)
///   earns a bonus over a name that only contains it (offsets.txt).
///   Ties: the shorter name, then the shallower path, then by name.
public enum QuickOpen {
    /// Files indexed at most (VS Code's quick open stops at a similar
    /// order of magnitude); `FileIndex.truncated` says when it stopped.
    public static let fileLimit = 20_000
    /// Rows shown at most for one query.
    public static let shownLimit = 200

    /// Without watcher events, a cached listing is good only for the current palette session.
    public static func needsIndexBuild(hasIndex: Bool, stale: Bool, openingWithoutWatcher: Bool) -> Bool {
        !hasIndex || stale || openingWithoutWatcher
    }

    public enum Query: Equatable, Sendable {
        case files(String)
        case headings(String)
        case commands(String)
    }

    /// What `raw` asks for in a palette opened for files (`filesMode`) or
    /// for commands: a leading `#` is headings, `>` commands (whitespace
    /// before them, and after them, ignored).
    public static func parse(_ raw: String, filesMode: Bool) -> Query {
        let t = raw.drop { $0.isWhitespace }
        if t.hasPrefix("#") { return .headings(String(t.dropFirst().drop { $0.isWhitespace })) }
        if t.hasPrefix(">") { return .commands(String(t.dropFirst().drop { $0.isWhitespace })) }
        return filesMode ? .files(raw) : .commands(raw)
    }

    /// As `parse`, where there are no menu commands to list (iPhone and iPad): with no folder to list files
    /// from, plain text searches the document's headings, the only list there is (astra-430).
    public static func parseWithoutMenu(_ raw: String, canListFiles: Bool) -> Query {
        let q = parse(raw, filesMode: canListFiles)
        guard !canListFiles, case .commands = q, raw.first(where: { !$0.isWhitespace }) != ">" else { return q }
        return .headings(String(raw.drop { $0.isWhitespace }))
    }

    /// The headings to show for `query`, as indices into `headings`: all
    /// of them in document order for an empty query, else the fuzzy
    /// matches, best first (document order on a tie).
    public static func rankHeadings(_ headings: [MarkdownOutline.Heading], query: String) -> [Int] {
        if query.trimmingCharacters(in: .whitespaces).isEmpty { return Array(headings.indices) }
        let candidates = headings.enumerated().map { i, h in
            CommandMatcher.Candidate(id: "\(i)", title: h.title, path: "")
        }
        return CommandIndex(candidates).rank(query: query)
    }

    /// A file Open Quickly may open. The real path, symbolic links resolved,
    /// has to be an existing file under `root` — the same rule as a preview
    /// link (`PreviewFolder.linkTarget` / `SafePaths.isInside`). A link that
    /// leaves the folder, a directory, and a missing path are refused.
    public static func containedFile(_ url: URL, under root: URL, fileManager fm: FileManager = .default) -> URL? {
        guard SafePaths.isInside(url, root) else { return nil }
        let target = PreviewFolder.resolved(url.standardizedFileURL)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: target.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        return url.standardizedFileURL
    }

    /// The folder Open Quickly lists. A directory listing is not access:
    /// the document's folder counts only when `readable` (a sibling, or the
    /// lone document, actually opened — see `PreviewFolderAccess`). Otherwise
    /// the granted folder, whose security scope was started once. Nil when
    /// neither holds, so nothing is listed that cannot be opened.
    public static func folderRoot(documentFolder: URL, readable: Bool, granted: URL?) -> URL? {
        if readable { return documentFolder }
        return granted
    }
}

/// The files below a folder, for Open Quickly: names per folder (relative
/// paths, "" for the root), walked breadth first up to `limit` files.
public struct FileIndex: Sendable {
    struct Dir: Sendable, Equatable {
        var files: [String]
        var subdirs: [String]
        /// The Finder aliases among `files` (usually none): opened as what they point to.
        var aliases: Set<String> = []
        /// The file names were cut to the room left under `limit`.
        var clipped = false
        /// It has a .gitignore, so losing it changes what is listed below.
        var gitignore = false
        /// The walk tried to list this folder and could not. It holds no
        /// files. Not a reason to show the limited-results note: the cap
        /// did not leave readable files out. A later walk with room
        /// replaces it once the folder can be read.
        var unreadable = false
    }

    public let root: URL
    public let showHidden: Bool
    public let limit: Int
    /// By the listed relative paths' bytes (`FolderTree.PathKey`): two
    /// canonically equivalent folders keep two listings. A watcher event's
    /// spelling is matched to these keys in `refresh`.
    var dirs: FolderTree.PathMap<Dir> = [:]
    /// Readable files were left out because the walk stopped at `limit`.
    public private(set) var truncated = false
    public private(set) var fileCount = 0
    /// Clipped file lists, plus subfolder names that have no stored entry.
    /// A folder the walk could not read is stored empty (`Dir.unreadable`),
    /// so it is not counted. A finished refresh drops `truncated` when this
    /// is zero. Kept as listings change, so a refresh that stores nothing
    /// does not scan `dirs`.
    private var unindexed = 0

    /// Lists `root` (breadth first, off the main thread: this reads the
    /// disk). `cancelled` is polled between folders.
    public static func build(root: URL, showHidden: Bool, limit: Int = QuickOpen.fileLimit,
                             cancelled: () -> Bool = { false }) -> FileIndex {
        var idx = FileIndex(root: root.standardizedFileURL, showHidden: showHidden, limit: limit)
        idx.walk(from: [""], ignore: FolderIgnore(root: idx.root), cancelled: cancelled)
        return idx
    }

    init(root: URL, showHidden: Bool, limit: Int) {
        self.root = root
        self.showHidden = showHidden
        self.limit = limit
    }

    /// Every file's path relative to the root (unordered).
    public var paths: [String] {
        var out: [String] = []
        out.reserveCapacity(fileCount)
        for (rel, d) in dirs {
            for f in d.files { out.append(rel.isEmpty ? f : rel + "/" + f) }
        }
        return out
    }

    /// Whether the file at `rel` (one of `paths`) is a Finder alias.
    public func isAlias(_ rel: String) -> Bool {
        guard let (parent, name) = Self.parentAndName(rel) else { return false }
        return dirs[parent]?.aliases.contains(name) == true
    }

    private func url(_ rel: String) -> URL {
        rel.isEmpty ? root : root.appendingPathComponent(rel, isDirectory: true)
    }

    /// One folder's listing: files and the folders to walk into, without
    /// what is ignored (and hidden, unless `showHidden`). nil: unreadable.
    private func list(_ rel: String, ignore: FolderIgnore) -> Dir? {
        guard let entries = try? FolderTree.list(url(rel), showHidden: showHidden, ignore: ignore) else { return nil }
        var d = Dir(files: [], subdirs: [])
        d.gitignore = FileManager.default.fileExists(atPath: url(rel).appendingPathComponent(".gitignore").path)
        for e in entries where !e.isIgnored {
            if e.isDirectory {
                if !e.isSymlink { d.subdirs.append(e.name) }
            } else {
                d.files.append(e.name)
                if e.isAlias { d.aliases.insert(e.name) }
            }
        }
        return d
    }

    /// Lists the folders in `queue` and everything below them, breadth
    /// first, while there is room under `limit`. False: `cancelled` stopped
    /// the walk (`truncated` stays set).
    @discardableResult
    private mutating func walk(from queue: [String], ignore: FolderIgnore, cancelled: () -> Bool) -> Bool {
        var queue = queue[...]
        while let rel = queue.popFirst() {
            if cancelled() { truncated = true; return false }
            guard var d = list(rel, ignore: ignore) else {
                // Tried, and the folder cannot be read. Store an empty
                // entry so it stops counting as files the cap left out.
                if !rel.isEmpty, dirs[rel] == nil {
                    insertListed(rel, Dir(files: [], subdirs: [], unreadable: true))
                }
                continue
            }
            let room = limit - fileCount
            if d.files.count > room {
                d.files.removeLast(d.files.count - room)
                d.clipped = true
                truncated = true
            }
            // A previous walk stored this folder as unreadable. Replace
            // that entry; it has no files to take off the count.
            let replacingUnreadable = dirs[rel]?.unreadable == true
            if replacingUnreadable { fileCount -= dirs[rel]?.files.count ?? 0 }
            fileCount += d.files.count
            if replacingUnreadable {
                replaceListed(rel, d)
            } else {
                insertListed(rel, d)
            }
            if fileCount >= limit {
                if !queue.isEmpty || !d.subdirs.isEmpty { truncated = true }
                // Folders not reached aren't in `dirs`: a refresh can add them.
                return true
            }
            for s in d.subdirs { queue.append(Self.child(rel, s)) }
        }
        return true
    }

    private static func child(_ rel: String, _ name: String) -> String {
        rel.isEmpty ? name : rel + "/" + name
    }

    /// `rel`'s parent path and its own name. Nil for the root.
    private static func parentAndName(_ rel: String) -> (parent: String, name: String)? {
        guard !rel.isEmpty else { return nil }
        let u = rel.utf8
        guard let slash = u.lastIndex(of: 0x2f) else { return ("", rel) }
        return (String(decoding: u[..<slash], as: UTF8.self), String(decoding: u[u.index(after: slash)...], as: UTF8.self))
    }

    /// Gaps in one stored listing: a cut file list, and each subfolder not stored yet.
    private func gapCount(_ rel: String, _ d: Dir) -> Int {
        var n = d.clipped ? 1 : 0
        for name in d.subdirs where dirs[Self.child(rel, name)] == nil { n += 1 }
        return n
    }

    /// Stores a folder the index did not hold. Closes the parent's gap and
    /// opens one for each of its subfolders.
    private mutating func insertListed(_ rel: String, _ d: Dir) {
        if !rel.isEmpty { unindexed -= 1 }
        unindexed += (d.clipped ? 1 : 0) + d.subdirs.count
        dirs[rel] = d
    }

    /// Replaces the stored listing of `rel` (or stores it, when the root
    /// was never listed). Children already stored stay stored.
    private mutating func replaceListed(_ rel: String, _ new: Dir) {
        if let old = dirs[rel] {
            unindexed -= gapCount(rel, old)
        } else if !rel.isEmpty {
            unindexed -= 1
        }
        var added = new.clipped ? 1 : 0
        for name in new.subdirs where dirs[Self.child(rel, name)] == nil { added += 1 }
        unindexed += added
        dirs[rel] = new
    }

    /// Forgets `rel` and every folder below it: by the path bytes, `rel`
    /// itself or `rel` then a "/" byte (a text prefix test fused "rel/"
    /// with a child whose name starts with a combining mark, and kept it).
    private mutating func dropSubtree(_ rel: String) {
        let r = Array(rel.utf8)
        func inside(_ k: String) -> Bool {
            if r.isEmpty { return true }
            let b = Array(k.utf8)
            return b == r || (b.count > r.count && b.starts(with: r) && b[r.count] == 0x2f)
        }
        let removing = dirs.keys.filter(inside)
        let hadSelf = dirs[rel] != nil
        var droppedGaps = 0
        for k in removing {
            guard let d = dirs[k] else { continue }
            droppedGaps += d.clipped ? 1 : 0
            for name in d.subdirs where dirs[Self.child(k, name)] == nil { droppedGaps += 1 }
        }
        unindexed -= droppedGaps
        for k in removing {
            fileCount -= dirs[k]?.files.count ?? 0
            dirs[k] = nil
        }
        // The parent still names `rel`: that name is a gap again.
        if hadSelf, let split = Self.parentAndName(rel),
           dirs[split.parent]?.subdirs.contains(where: { FolderTree.PathKey($0) == FolderTree.PathKey(split.name) }) == true {
            unindexed += 1
        }
    }

    /// The folder `rel` changed on disk (the folder watcher): list it
    /// again. Its files are replaced; folders that went are forgotten with
    /// everything below them. New subfolders are walked, and so is any
    /// subfolder this listing already named that the index never reached,
    /// while `fileCount` is still under `limit`. `recursive`: the whole
    /// subtree is listed again (events were coalesced, or a .gitignore
    /// there changed). Refresh parents before children (one batch of
    /// events: shallowest first).
    ///
    /// `rel` is the event's spelling (FSEvents'), `base` the event-spelled
    /// root path (default: `root`'s). The index keeps the listing's own
    /// spelling: an exact key is that folder; on a miss the folder is
    /// matched to a listed one by identity, walking down from the root
    /// (`FolderTree.listedFolder`), and a folder gone under another
    /// spelling relists its nearest listed ancestor. A miss alone never
    /// skips a folder the index lists.
    public mutating func refresh(_ rel: String, base: String? = nil, recursive: Bool, cancelled: () -> Bool = { false }) {
        let ignore = FolderIgnore(root: root)
        var rel = rel
        // A folder the index doesn't hold, and that its (indexed) parent
        // doesn't list either, is ignored, hidden or past the cap: skipped
        // (a build folder's churn costs nothing).
        if !rel.isEmpty, dirs[rel] == nil {
            switch FolderTree.listedFolder(rel, base: base ?? root.path, root: root, subfolders: { dirs[$0]?.subdirs }) {
            case .listed(let k): rel = k
            case .ancestor(let k): rel = k
            case .unlisted: return
            }
        }
        if recursive {
            dropSubtree(rel)
            if rel.isEmpty { truncated = false }
            let finished = walk(from: [rel], ignore: ignore, cancelled: cancelled)
            // Unreadable folders are stored empty, so they do not keep the
            // note. A cancelled walk keeps it.
            if finished, unindexed == 0 { truncated = false }
            return
        }
        guard var d = list(rel, ignore: ignore) else {
            // Still unreadable: keep the empty entry. Dropping it would
            // open a gap and the note could stick after the readable files
            // fit. A folder that was readable is forgotten below.
            if dirs[rel]?.unreadable == true { return }
            dropSubtree(rel)
            return
        }
        // Its .gitignore was deleted: what it hid below is listed again (astra-43).
        if dirs[rel]?.gitignore == true, !d.gitignore {
            refresh(rel, base: base, recursive: true, cancelled: cancelled)
            return
        }
        let old = dirs[rel]
        fileCount -= old?.files.count ?? 0
        let room = limit - fileCount
        if d.files.count > room {
            d.files.removeLast(d.files.count - room)
            d.clipped = true
            truncated = true
        }
        fileCount += d.files.count
        // The listing's names by their bytes (a `Set<String>` folds canonical twins).
        let oldSubs = Set((old?.subdirs ?? []).map { FolderTree.PathKey($0) }), newSubs = Set(d.subdirs.map { FolderTree.PathKey($0) })
        replaceListed(rel, d)
        for s in oldSubs.subtracting(newSubs) { dropSubtree(Self.child(rel, s.string)) }
        // A subfolder the first walk named but never entered is not new.
        // Walk every subfolder `dirs` does not hold, and every one stored
        // only as unreadable (new ones included, each once), while there
        // is room.
        let pending = d.subdirs.filter { name in
            let child = Self.child(rel, name)
            return dirs[child] == nil || dirs[child]?.unreadable == true
        }.map { Self.child(rel, $0) }
        var finished = true
        if !pending.isEmpty, fileCount < limit {
            finished = walk(from: pending, ignore: ignore, cancelled: cancelled)
        }
        // Also when this folder has no pending subfolder: a root of only
        // files that was clipped now fits, and `pending` is empty. An
        // unreadable child is stored empty, so the note follows only
        // readable files the cap left out. A cancelled walk keeps the note.
        if finished, unindexed == 0 { truncated = false }
    }
}

/// File paths prepared once (off the main thread, after each index
/// change) and ranked on each keystroke.
public struct FileMatchIndex: Sendable {
    /// Relative paths, shallowest first, then by path.
    public let paths: [String]
    /// Where each path's file name starts.
    let nameStart: [Int]
    let names: [CommandMatcher.Prepared]
    let full: [CommandMatcher.Prepared]

    public init(paths: [String]) {
        var keyed: [(path: String, depth: Int)] = []
        keyed.reserveCapacity(paths.count)
        for p in paths {
            var depth = 0
            for c in p.utf8 where c == UInt8(ascii: "/") { depth += 1 }
            keyed.append((p, depth))
        }
        keyed.sort { a, b in
            if a.depth != b.depth { return a.depth < b.depth }
            return a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
        let sorted = keyed.map(\.path)
        self.paths = sorted
        var starts: [Int] = [], ns: [CommandMatcher.Prepared] = [], fs: [CommandMatcher.Prepared] = []
        starts.reserveCapacity(sorted.count); ns.reserveCapacity(sorted.count); fs.reserveCapacity(sorted.count)
        for p in sorted {
            let name = p.split(separator: "/").last.map(String.init) ?? p
            starts.append(p.count - name.count)
            ns.append(CommandMatcher.Prepared(name))
            fs.append(CommandMatcher.Prepared(p))
        }
        nameStart = starts
        names = ns
        full = fs
    }

    public var count: Int { paths.count }

    /// The file name of path `i`.
    public func name(_ i: Int) -> String { String(paths[i].dropFirst(nameStart[i])) }

    /// The score of `query` against path `i`, or nil (no match).
    public func score(_ query: String, _ i: Int) -> Int? {
        let q = CommandMatcher.fold(query)
        return score(q, slash: CommandMatcher.hasSlash(query), i)
    }

    func score(_ q: [UInt32], slash: Bool, _ i: Int) -> Int? {
        if q.isEmpty { return 0 }
        if !slash, let s = CommandMatcher.score(q, in: names[i]) {
            return s + CommandMatcher.titleBonus + (Self.isAcronym(q, names[i]) ? Self.acronymBonus : 0)
        }
        return CommandMatcher.score(q, in: full[i])
    }

    /// The query is the name's word starts ("fs" for FolderSidebar.swift,
    /// "ad" for app_delegate.py), as Xcode and VS Code rank them: above a
    /// name that merely contains it ("offsets.txt").
    static let acronymBonus = 40

    static func isAcronym(_ q: [UInt32], _ p: CommandMatcher.Prepared) -> Bool {
        var k = 0
        for j in p.folded.indices where k < q.count && p.bonus[j] > CommandMatcher.matchPoint && p.folded[j] == q[k] { k += 1 }
        return k == q.count
    }

    /// The paths to show for `query`, as indices into `paths`, best first,
    /// at most `limit`. An empty query: the first `limit`, shallowest first.
    public func rank(_ query: String, limit: Int = QuickOpen.shownLimit) -> [Int] {
        rank(query, limit: limit, earlyExit: true)
    }

    /// The same, without the paths `keep` refuses (files moved away since
    /// the folder was read): later matches take their places, so the list is
    /// empty only when nothing matches. `keep` may read the disk, so it is
    /// asked about at most `asking` paths.
    public func rank(_ query: String, limit: Int = QuickOpen.shownLimit, asking: Int = 2000, keep: (Int) -> Bool) -> [Int] {
        let first = rank(query, limit: limit)
        let kept = first.filter(keep)
        if kept.count == first.count || first.count < limit { return kept }
        var out = kept
        for i in rank(query, limit: asking, earlyExit: true).dropFirst(limit) {
            if out.count == limit { break }
            if keep(i) { out.append(i) }
        }
        return out
    }

    func rank(_ query: String, limit: Int, earlyExit: Bool) -> [Int] {
        let q = CommandMatcher.fold(query)
        if q.isEmpty { return Array(paths.indices.prefix(limit)) }
        let slash = CommandMatcher.hasSlash(query)
        var topScores: [Int] = []
        var cutoff = Int.min
        var hits: [(index: Int, score: Int, nameLength: Int)] = []
        for i in paths.indices {
            if earlyExit && cutoff > Int.min {
                var bound = CommandMatcher.upperBound(queryLength: q.count, full[i])
                if !slash {
                    let nameBound = CommandMatcher.upperBound(queryLength: q.count, names[i])
                    bound = max(bound, nameBound + CommandMatcher.titleBonus + Self.acronymBonus)
                }
                if bound < cutoff { continue }
            }
            guard let s = score(q, slash: slash, i) else { continue }
            hits.append((i, s, paths[i].count - nameStart[i]))
            if earlyExit && limit > 0 && s > cutoff {
                if topScores.count == limit { topScores.removeLast() }
                let position = topScores.firstIndex { $0 < s } ?? topScores.count
                topScores.insert(s, at: position)
                if topScores.count == limit { cutoff = topScores[limit - 1] }
            }
        }
        hits.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.nameLength != b.nameLength { return a.nameLength < b.nameLength }
            return a.index < b.index
        }
        return hits.prefix(limit).map(\.index)
    }
}
