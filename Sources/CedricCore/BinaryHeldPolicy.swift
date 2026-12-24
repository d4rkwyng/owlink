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

    /// The bar over a tab whose file is gone. A held binary file's bytes
    /// were never in the tab, so nothing there can bring it back.
    public static func missingMessage(name: String, binaryBlocksSave: Bool) -> String {
        binaryBlocksSave
            ? String(localized: "“\(name)” was deleted or moved. It is a binary file, so this tab can’t save it again.")
            : String(localized: "“\(name)” was deleted or moved. Its text is still here, unsaved.")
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

    /// Every check a document save makes before it writes: the held-binary
    /// backstop, then the check against a binary already at `url`.
    /// `EditorDocument.write` calls exactly this (astra-475), so a test of it is
    /// a test of what ships.
    public static func checkBeforeWrite(to url: URL, tabFile: URL?, binaryBlocksSave: Bool, confirmedReplace: Bool,
                                        editingAllowed: Bool, tabIsBinaryPlist: Bool) throws {
        try guardSave(binaryBlocksSave: binaryBlocksSave)
        try guardOverwrite(of: url, tabFile: tabFile, confirmedReplace: confirmedReplace,
                           editingAllowed: editingAllowed, tabIsBinaryPlist: tabIsBinaryPlist)
    }

    // MARK: A file that is binary on disk

    /// The first bytes of the file at `url`, as many as `looksBinary` looks at
    /// when opening (`TextCodec.binarySample`); empty if it can't be read.
    public static func head(of url: URL) -> Data {
        SpecialFile.head(of: url, count: TextCodec.binarySample)
    }

    /// Whether a save of text over a file starting `existingHead` is refused:
    /// the file on disk is binary (the open rule, `TextCodec.looksBinary`, or the
    /// `bplist00` magic: a binary plist can pass the text heuristic) and the save
    /// is a plain Save or autosave to the tab's own file. Not refused: a Save As
    /// the user confirmed in the panel (`confirmedReplace`), a tab the user put
    /// into Allow Editing (`editingAllowed`), a binary-plist tab (it saves its own
    /// format, `PlistFile.guardSave`), and any other file. This catches a tab
    /// that doesn't know its file is binary (one restored from a session buffer).
    public static func refusesOverwrite(existingHead: Data, ownFile: Bool, confirmedReplace: Bool,
                                        editingAllowed: Bool, tabIsBinaryPlist: Bool) -> Bool {
        guard ownFile, !confirmedReplace, !editingAllowed, !tabIsBinaryPlist, !existingHead.isEmpty else { return false }
        return TextCodec.looksBinary(existingHead) || PlistFile.isBinaryPlist(existingHead.prefix(PlistFile.magic.count))
    }

    /// `refusesOverwrite` for the file at `url`, thrown as `SaveRefused`.
    /// `tabFile`: the file the tab is for (nil for an untitled tab).
    public static func guardOverwrite(of url: URL, tabFile: URL?, confirmedReplace: Bool,
                                      editingAllowed: Bool, tabIsBinaryPlist: Bool) throws {
        let own = tabFile.map { $0.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path } ?? false
        if refusesOverwrite(existingHead: own ? head(of: url) : Data(), ownFile: own, confirmedReplace: confirmedReplace,
                            editingAllowed: editingAllowed, tabIsBinaryPlist: tabIsBinaryPlist) {
            throw SaveRefused()
        }
    }

    // MARK: Reloading when the file on disk became binary (astra-173)

    /// What a reload (auto-reload or explicit Reload / Revert) should do with a
    /// tab's binary-file state when the reread file has diskLooksBinary.
    public enum ReloadBinaryAction: Equatable, Sendable {
        /// Hold the tab as binary (hex view, read-only, save blocked).
        case holdBinary
        /// Load the decoded text into the editor as normal.
        case loadText
    }

    /// A text tab (or a held / read-only binary tab) whose file on disk now
    /// looks binary must be held as binary on reload so it cannot edit or write
    /// text over the binary replacement (astra-173). A tab where the user
    /// explicitly chose Allow Editing (wasEditableBinary) keeps text editing.
    public static func reloadAction(diskLooksBinary: Bool, wasEditableBinary: Bool) -> ReloadBinaryAction {
        (diskLooksBinary && !wasEditableBinary) ? .holdBinary : .loadText
    }
}
