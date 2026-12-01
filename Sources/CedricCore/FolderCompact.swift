import Foundation

/// Auto-folded folder chains (0.6.4): a folder whose only entry is
/// another folder is shown as one row with its child, `src/main/java`,
/// as Zed and VS Code's compact folders do. Lazy like the rest of the
/// tree: a chain grows only as its folders are listed, so a row reads
/// `src` until it is expanded and `src/main/java` once the folders below
/// it are known to hold nothing else.
///
/// The model keeps every folder as its own `FolderNode`; only the outline
/// shows a chain as one row. The row's item is the chain's `compactHead`
/// (the folder nearest the root), and its children are those of the
/// chain's `compactTail` (the deepest folder). A node inside a chain
/// (`isCompactedAway`) has no row of its own.
extension FolderNode {
    /// True if this folder is shown as part of its parent's row: the
    /// parent is not the tree's root (top-level rows are never merged
    /// into the root, which has no row), the parent's listing is exactly
    /// this one folder, and neither is a symbolic link or unreadable (a
    /// link stays its own row so the loop guard keeps its message).
    public var isCompactedAway: Bool {
        guard let p = parent, p.parent != nil, isDirectory, !entry.isSymlink, loadError == nil,
              !p.entry.isSymlink, p.loadError == nil,
              let siblings = p.children, siblings.count == 1, siblings[0] === self else { return false }
        return true
    }

    /// The row this node is shown in: itself, or the top of the chain it
    /// was folded into.
    public var compactHead: FolderNode {
        var n = self
        while n.isCompactedAway, let p = n.parent { n = p }
        return n
    }

    /// The deepest folder of the chain that starts at this row (itself
    /// when nothing is folded into it). Its children are the row's
    /// children.
    public var compactTail: FolderNode {
        var n = self
        while let c = n.children, c.count == 1, c[0].isCompactedAway { n = c[0] }
        return n
    }

    /// The folders of the chain from this row down, this one first.
    public var compactChain: [FolderNode] {
        var out = [self]
        var n = self
        while let c = n.children, c.count == 1, c[0].isCompactedAway { n = c[0]; out.append(n) }
        return out
    }

    /// The row's label: the chain's names joined by `/`.
    public var compactName: String {
        compactChain.map(\.name).joined(separator: "/")
    }

    /// True if this folder's listing makes it the middle of a chain (one
    /// child, a folder that folds into it). A change in this between two
    /// listings changes which rows exist, not only the rows below it.
    public var foldsChild: Bool {
        guard let c = children, c.count == 1 else { return false }
        return c[0].isCompactedAway
    }
}
