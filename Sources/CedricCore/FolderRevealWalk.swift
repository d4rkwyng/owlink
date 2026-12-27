import Foundation

/// Walks a folder tree down to a target row (expanding and listing each
/// folder on the way). Every exit either selects the target row or calls
/// the fallback (the Finder reveal) exactly once: an unlisted ancestor
/// (hidden items off), a listing that failed or timed out, or a row that
/// is missing at the end can never end as a silent no-op. Only `cancel()`
/// (the user moved on to something else) ends without either.
public final class FolderRevealWalk {
    public struct Hooks {
        /// Expands a folder's row.
        public var expand: (FolderNode) -> Void
        /// Starts a listing of the folder; `listingArrived()` follows when it lands.
        public var load: (FolderNode) -> Void
        /// Selects the node's row; true if that row is selected afterwards.
        public var select: (FolderNode) -> Bool
        /// The Finder reveal, for a target the tree cannot show.
        public var fallback: () -> Void

        public init(expand: @escaping (FolderNode) -> Void, load: @escaping (FolderNode) -> Void,
                    select: @escaping (FolderNode) -> Bool, fallback: @escaping () -> Void) {
            self.expand = expand
            self.load = load
            self.select = select
            self.fallback = fallback
        }
    }

    public enum Result: Equatable, Sendable { case pending, selected, fellBack, cancelled }

    public private(set) var result: Result = .pending
    private let root: FolderNode
    private let path: String
    private let hooks: Hooks

    public init(root: FolderNode, path: String, hooks: Hooks) {
        self.root = root
        self.path = path
        self.hooks = hooks
    }

    public var isFinished: Bool { result != .pending }

    public func start() { advance() }

    /// A listing the walk may be waiting for has landed.
    public func listingArrived() { advance() }

    /// The wait for a listing ran out.
    public func timeout() { finish(.fellBack) }

    /// Superseded by another action: neither selects nor falls back.
    public func cancel() { if result == .pending { result = .cancelled } }

    private func finish(_ outcome: Result) {
        guard result == .pending else { return }
        result = outcome
        if outcome == .fellBack { hooks.fallback() }
    }

    private func advance() {
        guard result == .pending else { return }
        var node = root
        for part in FolderTree.components(path) {
            if !node.isLoaded {
                if node.loadError != nil { return finish(.fellBack) }
                if !node.isLoading { hooks.load(node) }
                return
            }
            guard let child = node.child(named: part) else { return finish(.fellBack) }
            node = child
            if child.isDirectory {
                hooks.expand(child.compactHead)
                if !child.isLoaded {
                    if !child.isLoading { hooks.load(child) }
                    return
                }
            }
        }
        finish(hooks.select(node) ? .selected : .fellBack)
    }
}
