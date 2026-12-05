import Foundation

/// Tabs that hold a binary file (Mac: `binaryBlocksSave`, the hex view or the
/// read-only text view of a file that looks binary). Their editor text is not
/// the file's content (`""` for a held one), so it must never be written over
/// the file, saved as a session buffer, or "converted" into an unsaved change
/// (astra-129: Format › Line Endings dirtied the tab, quit saved the empty
/// text as a buffer, restore then opened an empty editable tab and ⌘S wrote 0
/// bytes over the binary).
public enum BinaryHeldPolicy {
    /// Whether Format › Line Endings (menu, status bar, the mixed bar's
    /// Convert) may change the tab: not while it holds a binary file.
    public static func allowsLineEndingConversion(binaryBlocksSave: Bool) -> Bool {
        !binaryBlocksSave
    }

    /// Thrown by `guardSave` for a tab that holds a binary file.
    public struct SaveRefused: LocalizedError, Equatable {
        public init() {}
        public var errorDescription: String? {
            "This file looks binary, so Owlink won\u{2019}t write the text shown over it. Use Allow Editing first if you mean to save it as text."
        }
    }

    /// The last check before a document writes its text: a held binary tab never does.
    public static func guardSave(binaryBlocksSave: Bool) throws {
        if binaryBlocksSave { throw SaveRefused() }
    }
}
