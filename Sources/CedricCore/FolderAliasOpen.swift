import Foundation

public enum FolderAliasOpen {
    public enum Outcome: Equatable, Sendable {
        case open(URL)
        case revealFolder(URL)
        case dead(URL)
        /// The disk the alias or its original is on didn't answer in time: the original may well be there.
        case noAnswer(URL)
    }

    public struct RevealRequest: Equatable, Sendable {
        /// The nonempty path from the sidebar root to the target.
        public var path: String
        /// Cumulative paths to expand in order, including the target folder.
        public var ancestors: [String]
        public var clearsFilter: Bool
    }

    public static func revealRequest(target: URL, root: URL, filterActive: Bool) -> RevealRequest? {
        // As the alias names it first: `docs`, a link to `topics/2024`, is its own row, and the next Rename or Move
        // to Trash acts on the row selected here. Then with only the folders above it resolved (the root may be a
        // link, or /tmp for /private/tmp), and last the folder it really is.
        let named = target.standardizedFileURL
        let realRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let inRealParent = named.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(named.lastPathComponent)
        guard let path = FolderTree.relativePath(of: named, in: root)
                ?? FolderTree.relativePath(of: inRealParent, in: realRoot)
                ?? FolderTree.relativePath(of: named.resolvingSymlinksInPath(), in: realRoot),
              !path.isEmpty else { return nil }

        var ancestors: [String] = []
        var prefix = ""
        for part in FolderTree.components(path) {
            prefix = prefix.isEmpty ? part : prefix + "/" + part
            ancestors.append(prefix)
        }
        return RevealRequest(path: path, ancestors: ancestors, clearsFilter: filterActive)
    }

    /// Blocking. Call off the main thread or use `resolve`. Non-aliases open as given.
    /// Reveal an alias's target folder, open a file or package, or report a dead alias.
    public static func classify(_ url: URL) -> Outcome {
        guard let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey]) else {
            return .dead(url)
        }
        guard values.isAliasFile == true, values.isSymbolicLink != true else { return .open(url) }
        guard let target = FolderTree.resolveAlias(url) else { return .dead(url) }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) else { return .dead(url) }
        if isDirectory.boolValue {
            let resolved = target.resolvingSymlinksInPath()
            let metadata = try? resolved.resourceValues(forKeys: [.isPackageKey])
            if metadata?.isPackage != true { return .revealFolder(target) }
        }
        return .open(target)
    }

    /// Classifies off the main thread and delivers one outcome on `completionQueue`.
    @discardableResult
    /// `classify`: tests only.
    public static func resolve(_ url: URL, timeout: TimeInterval = 3, completionQueue: DispatchQueue = .main,
                               classify: @escaping @Sendable (URL) -> Outcome = { FolderAliasOpen.classify($0) },
                               completion: @escaping @Sendable (Outcome) -> Void) -> BoundedRead<Outcome> {
        let read = BoundedRead<Outcome>(timeout: timeout, completionQueue: completionQueue,
                                        work: { classify(url) }) { result in
            switch result {
            case .value(let outcome): completion(outcome)
            case .timedOut: completion(.noAnswer(url))
            case .failed, .cancelled: completion(.dead(url))
            }
        }
        read.start()
        return read
    }
}
