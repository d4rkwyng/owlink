#if os(macOS)
import AppKit

/// A pasteboard's items, every type of each, to put back after a developer
/// check used it. Text alone lost the rest, and a password manager's
/// "concealed" mark with it (astra-504).
public struct SavedPasteboard {
    private let items: [NSPasteboardItem]

    public init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
    }

    /// Once: an item belongs to one pasteboard.
    public func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
#endif
