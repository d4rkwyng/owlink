import Foundation

/// A file-system change the folder sidebar's watcher reports (FSEvents,
/// directory level). Foundation only.
public enum FolderEvent: Equatable, Hashable, Sendable {
    /// The contents of this folder (a real path) changed.
    case folder(String)
    /// Events were dropped or coalesced under this folder: everything
    /// loaded below it is listed again.
    case subtree(String)
    /// The root itself was moved or deleted.
    case rootChanged
}

public enum FolderEvents {
    /// The fewest events that cover `events` (0.6.4): a burst (a `git
    /// checkout`, an unzip, a build) arrives as many FSEvents batches; the
    /// watcher gathers what came while the main thread was busy and hands
    /// it over once, coalesced so each folder is listed once:
    /// - a root change covers everything (the root is checked or closed);
    /// - a folder named twice is one event (by its bytes);
    /// - a subtree covers the folder itself and every folder and subtree
    ///   below it.
    /// Order is kept (first appearance).
    public static func coalesce(_ events: [FolderEvent]) -> [FolderEvent] {
        if events.contains(.rootChanged) { return [.rootChanged] }
        var subtrees: [String] = []
        for case .subtree(let p) in events { subtrees.append(p) }
        func covered(_ p: String, strictly: Bool) -> Bool {
            subtrees.contains { s in
                guard let rel = FolderTree.relativePath(of: URL(fileURLWithPath: p), in: URL(fileURLWithPath: s)) else { return false }
                return !strictly || !rel.isEmpty
            }
        }
        var seen = Set<FolderTree.PathKey>()
        var out: [FolderEvent] = []
        for e in events {
            switch e {
            case .rootChanged: break
            case .folder(let p):
                guard !covered(p, strictly: false), seen.insert(FolderTree.PathKey("f:" + p)).inserted else { continue }
                out.append(e)
            case .subtree(let p):
                guard !covered(p, strictly: true), seen.insert(FolderTree.PathKey("s:" + p)).inserted else { continue }
                out.append(e)
            }
        }
        return out
    }
}
