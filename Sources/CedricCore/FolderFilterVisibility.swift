import Foundation

/// Whether the explorer's filter box is on screen (0.6.4). Hidden until
/// asked for (⌘F with the sidebar focused, or the header's magnifier
/// button); Esc clears the text and hides it; text keeps it visible.
public struct FolderFilterVisibility: Equatable, Sendable {
    /// The user asked for the box (⌘F, the header button).
    public private(set) var requested = false

    public init() {}

    /// Whether the box shows, given the text it holds.
    public func isVisible(hasText: Bool) -> Bool { requested || hasText }

    /// ⌘F: the box shows (and is focused by the caller).
    public mutating func show() { requested = true }

    /// The header button. Returns true if the box shows afterwards. With
    /// text in it, the box stays: the button cannot hide a live filter.
    @discardableResult
    public mutating func toggle(hasText: Bool) -> Bool {
        if hasText { requested = true; return true }
        requested.toggle()
        return requested
    }

    /// Esc in the box: the caller clears the text; the box hides.
    public mutating func escape() { requested = false }
}
