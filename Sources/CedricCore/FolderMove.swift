import Foundation
import Darwin

/// Moving and copying items in the folder sidebar (0.6.4: drag and drop,
/// rename and their undo), and the bookkeeping that keeps open tabs on
/// the files they show. Foundation only.
public enum FolderMove {
    /// One item to move or copy, and where it goes.
    public struct Step: Equatable, Sendable {
        public var source: URL
        public var destination: URL
        public var isDirectory: Bool
        public init(source: URL, destination: URL, isDirectory: Bool) {
            self.source = source; self.destination = destination; self.isDirectory = isDirectory
        }
    }

    /// Why an item can't go where it was dropped.
    public enum Refusal: Equatable, Sendable {
        /// A folder dropped into itself or a folder inside it.
        case intoItself(String)
        /// The destination already has an item of that name (never overwritten).
        case nameInUse(String)
        /// Two of the dragged items have the same name.
        case duplicateName(String)
    }

    public struct Plan: Equatable, Sendable {
        /// What will be moved or copied.
        public var steps: [Step]
        /// Items already in the destination folder (a move there does nothing).
        public var unchanged: [URL]
        public var refused: [Refusal]
        public init(steps: [Step], unchanged: [URL], refused: [Refusal]) {
            self.steps = steps; self.unchanged = unchanged; self.refused = refused
        }
    }

    /// Plans dropping `sources` (with whether each is a folder) into the
    /// folder `destination`. Nothing on disk is changed. `exists` is a
    /// seam for tests (a path in use, a final link not followed).
    public static func plan(_ sources: [(url: URL, isDirectory: Bool)], into destination: URL, copy: Bool,
                            exists: (String) -> Bool = FolderMove.exists) -> Plan {
        var plan = Plan(steps: [], unchanged: [], refused: [])
        var names = Set<FolderTree.PathKey>()
        let dest = destination.standardizedFileURL
        for s in sources {
            let src = s.url.standardizedFileURL
            let name = src.lastPathComponent
            if !copy, FolderTree.relativePath(of: src.deletingLastPathComponent(), in: dest) == "" {
                plan.unchanged.append(src)
                continue
            }
            if s.isDirectory, FolderTree.relativePath(of: dest.resolvingSymlinksInPath(),
                                                      in: src.resolvingSymlinksInPath()) != nil {
                plan.refused.append(.intoItself(name))
                continue
            }
            guard names.insert(FolderTree.PathKey(name)).inserted else {
                plan.refused.append(.duplicateName(name))
                continue
            }
            let to = dest.appendingPathComponent(name, isDirectory: s.isDirectory)
            if exists(to.path) {
                plan.refused.append(.nameInUse(name))
                continue
            }
            plan.steps.append(Step(source: src, destination: to, isDirectory: s.isDirectory))
        }
        return plan
    }

    /// Whether something is at `path` (a dangling link counts).
    public static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// Moves `source` to `destination` in one step, never replacing
    /// anything there (`RENAME_EXCL`). Throws the POSIX error (EXDEV for
    /// another volume: the caller copies instead).
    public static func move(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    /// Copies `source` to `destination` (a folder with everything in it);
    /// fails rather than replace an item there.
    public static func copy(_ source: URL, to destination: URL) throws {
        try FileManager.default.copyItem(at: source, to: destination)
    }

    /// Where a file open at `url` is after `steps` moved items: the first
    /// step that holds it (the item itself, or a folder above it), or nil
    /// if none moved it.
    public static func followed(_ url: URL, through steps: [Step]) -> URL? {
        for s in steps {
            if let moved = FolderActions.movedURL(url, from: s.source, to: s.destination, directory: s.isDirectory) {
                return moved
            }
        }
        return nil
    }

    /// The new URL of each of `open` (the files of open tabs) that `steps`
    /// moved, keyed by its index in `open`. A tab's text, its unsaved
    /// edits and its undo stay with the tab: only its URL changes.
    public static func follow(_ open: [URL?], through steps: [Step]) -> [Int: URL] {
        var out: [Int: URL] = [:]
        for (i, u) in open.enumerated() {
            guard let u, let moved = followed(u, through: steps) else { continue }
            out[i] = moved
        }
        return out
    }

    /// The steps that put `steps` back (undo): each destination to its
    /// source, last first.
    public static func reversed(_ steps: [Step]) -> [Step] {
        steps.reversed().map { Step(source: $0.destination, destination: $0.source, isDirectory: $0.isDirectory) }
    }
}
