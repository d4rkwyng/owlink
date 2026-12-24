import Foundation
import Testing
@testable import CedricCore

/// astra-129: Format › Line Endings on a held-binary tab dirtied it, quit saved
/// its empty text as a buffer, and restore opened an empty editable tab whose
/// ⌘S wrote 0 bytes over the binary. One test per layer.
@Suite struct BinaryHeldPolicyTests {
    /// astra-580: a binary file's tab said its text was still there, unsaved.
    @Test func aMissingBinaryFileIsNotPromisedBack() {
        let held = BinaryHeldPolicy.missingMessage(name: "a.bin", binaryBlocksSave: true)
        #expect(held.contains("a.bin") && held.contains("can’t save it again") && !held.contains("still here"))
        #expect(BinaryHeldPolicy.missingMessage(name: "a.txt", binaryBlocksSave: false).contains("Its text is still here, unsaved."))
    }

    /// Layer 1: the decision `convertLineEndings(to:)` and the menu, status bar
    /// and mixed bar all go through.
    @Test func lineEndingConversionIsRefusedOnATabHoldingABinaryFile() {
        #expect(!BinaryHeldPolicy.allowsLineEndingConversion(binaryBlocksSave: true))
        #expect(BinaryHeldPolicy.allowsLineEndingConversion(binaryBlocksSave: false))
    }

    /// Layer 2: the quit snapshot and a tab close keep no buffer for it, so
    /// restore reopens the file and holds it as binary again.
    @Test func aHeldBinaryTabIsReferenceOnlyInTheSession() throws {
        // The tab was made "unsaved" by the conversion; its editor text is "".
        #expect(!SessionBufferPolicy.needsBuffer(isDirty: true, hasFile: true, isEmpty: true, fileMissing: false, binaryBlocksSave: true))
        #expect(!SessionBufferPolicy.needsBuffer(isDirty: true, hasFile: true, isEmpty: false, fileMissing: true, binaryBlocksSave: true))
        #expect(!SessionBufferPolicy.keepsTextWhenClosing(isDirty: true, hasFile: true, isEmpty: true, fileMissing: false, binaryBlocksSave: true))
        // Ordinary tabs are unchanged.
        #expect(SessionBufferPolicy.needsBuffer(isDirty: true, hasFile: true, isEmpty: true, fileMissing: false, binaryBlocksSave: false))

        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tab = SessionTab(path: "/some/file.bin", hasBuffer: SessionBufferPolicy.needsBuffer(
            isDirty: true, hasFile: true, isEmpty: true, fileMissing: false, binaryBlocksSave: true))
        let store = SessionStore(directory: dir)
        try store.save(Session(windows: [SessionWindow(tabs: [tab])]))
        let restored = try #require(SessionStore(directory: dir).load())
        #expect(restored.allTabs.count == 1 && !restored.allTabs[0].hasBuffer, "no buffer: restore reads the file and holds it as binary")
        #expect(restored.bufferIDs.isEmpty)
    }

    /// Layer 3: the writer's last check refuses, and the file is left as it was.
    @Test func theSaveBackstopRefusesToWriteTheTextOfABinaryTab() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("blob.bin")
        let binary = Data([0x00, 0xFF, 0x10, 0x80, 0x00, 0x7F])
        try binary.write(to: url)
        // What EditorDocument.write does: the shared checks, then the bytes.
        func save(_ text: String, blocked: Bool) throws {
            try BinaryHeldPolicy.checkBeforeWrite(to: url, tabFile: url, binaryBlocksSave: blocked, confirmedReplace: false,
                                                  editingAllowed: false, tabIsBinaryPlist: false)
            try DocumentWrite.write(Data(text.utf8), to: url)
        }
        #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save("", blocked: true) }
        #expect(try Data(contentsOf: url) == binary, "0 bytes must not be written over the binary")
        // These bytes once passed for UTF-16 text (astra-631): refused by what they are, too.
        #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save("text", blocked: false) }
        #expect(try Data(contentsOf: url) == binary)
        try Data("old text\n".utf8).write(to: url)
        try save("text", blocked: false)
        #expect(try Data(contentsOf: url) == Data("text".utf8))
    }

    // MARK: Content-based backstop: the tab doesn't know its file is binary
    // (restored from a session buffer, so `binary == nil`).

    private func makeFile(_ name: String, _ data: Data) throws -> (URL, URL) {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return (dir, url)
    }

    /// What EditorDocument.write does for a plain Save: the shared checks, then the bytes.
    /// (astra-475: this used to be a test-local copy of write, so deleting the production
    /// guard changed nothing here. The checks now come from `checkBeforeWrite`, which
    /// EditorDocument.write calls, and `editorDocumentWriteGoesThroughTheSharedChecks` pins that.)
    private func save(_ text: String, over url: URL, tabFile: URL?, confirmedReplace: Bool = false,
                      editingAllowed: Bool = false, tabIsBinaryPlist: Bool = false) throws {
        try BinaryHeldPolicy.checkBeforeWrite(to: url, tabFile: tabFile, binaryBlocksSave: false, confirmedReplace: confirmedReplace,
                                              editingAllowed: editingAllowed, tabIsBinaryPlist: tabIsBinaryPlist)
        try DocumentWrite.write(Data(text.utf8), to: url)
    }

    /// The file was replaced by a pipe with no writer: opening it to look at
    /// its first bytes waited forever, and the app with it.
    @Test func lookingAtAPipeBeforeASaveDoesNotWait() throws {
        let (dir, url) = try makeFile("notes.txt", Data("a\n".utf8))
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(BinaryHeldPolicy.head(of: url) == Data("a\n".utf8))
        try FileManager.default.removeItem(at: url)
        try #require(mkfifo(url.path, 0o600) == 0)
        for look in [{ @Sendable in _ = BinaryHeldPolicy.head(of: url) }, { @Sendable in _ = PlistFile.hasMagic(url) }] {
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread { look(); done.signal() }
            guard done.wait(timeout: .now() + 3) == .timedOut else { continue }
            Issue.record("still waiting for a writer")
            // A writer lets the stuck thread go.
            let writer = open(url.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
            done.wait()
        }
    }

    @Test func anUnflaggedTabSavingOverAnExistingBinaryIsRefusedAndTheBytesStay() throws {
        let binary = Data([0x7F, 0x45, 0x4C, 0x46, 0x00, 0x01, 0x02, 0x00, 0xFF, 0xFE, 0x00, 0x10])
        let (dir, url) = try makeFile("blob.dat", binary)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save("", over: url, tabFile: url) }
        #expect(try Data(contentsOf: url) == binary, "the binary must be left as it was")
    }

    /// astra-631: small two-byte numbers passed for UTF-16 text, at open and at save.
    @Test func aBinaryThatOnlyLooksLikeUTF16IsRefused() throws {
        for bytes: [UInt8] in [[1, 0, 2, 0, 3, 0, 4, 0], [0, 1, 0, 2, 0, 3, 0, 4]] {
            let binary = Data(bytes)
            #expect(TextCodec.looksBinary(binary))
            let (dir, url) = try makeFile("blob.dat", binary)
            defer { try? FileManager.default.removeItem(at: dir) }
            #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save("", over: url, tabFile: url) }
            #expect(try Data(contentsOf: url) == binary, "the binary must be left as it was")
        }
    }

    @Test func realUTF16WithoutABOMStillSaves_GUARD() throws {
        let text = "Name\tValue\r\n\u{1B}[1mbold\u{1B}[0m\u{0C}ok\n"
        for big in [false, true] {
            let bytes = Data(text.utf16.flatMap { big ? [UInt8($0 >> 8), UInt8($0 & 0xFF)] : [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
            #expect(!TextCodec.looksBinary(bytes))
            #expect(TextCodec.decode(bytes)?.text.contains("bold") == true)
            let (dir, url) = try makeFile("notes.txt", bytes)
            defer { try? FileManager.default.removeItem(at: dir) }
            try save("more", over: url, tabFile: url)
            #expect(try Data(contentsOf: url) == Data("more".utf8))
        }
    }

    @Test func aBplistWithATextLookingBodyIsRefusedByItsMagic() throws {
        // The text heuristic passes this one: only the magic says it is a binary plist.
        let bplist = Data("bplist00".utf8) + Data(String(repeating: "just some plain looking text ", count: 40).utf8)
        #expect(!TextCodec.looksBinary(bplist), "premise: the text heuristic does not catch it")
        let (dir, url) = try makeFile("settings.plist", bplist)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save("text", over: url, tabFile: url) }
        #expect(try Data(contentsOf: url) == bplist)
        // A binary-plist tab saves its own format (PlistFile.guardSave decides there).
        try BinaryHeldPolicy.guardOverwrite(of: url, tabFile: url, confirmedReplace: false, editingAllowed: false, tabIsBinaryPlist: true)
    }

    @Test func aConfirmedSaveAsReplaceOverABinaryGoesThrough() throws {
        let (dir, url) = try makeFile("blob.dat", Data([0x00, 0x01, 0x02, 0x00, 0xFF]))
        defer { try? FileManager.default.removeItem(at: dir) }
        try save("replaced on purpose", over: url, tabFile: url, confirmedReplace: true)
        #expect(try Data(contentsOf: url) == Data("replaced on purpose".utf8))
    }

    @Test func anAllowEditingTabSavesAndOrdinaryFilesAreNotAffected() throws {
        let (dir, url) = try makeFile("blob.dat", Data([0x00, 0x01, 0x02, 0x00, 0xFF]))
        defer { try? FileManager.default.removeItem(at: dir) }
        try save("edited as text", over: url, tabFile: url, editingAllowed: true)
        #expect(try Data(contentsOf: url) == Data("edited as text".utf8))
        // A text file, an empty file, a different file (a copy) and an untitled tab: all fine.
        let (d2, text) = try makeFile("notes.txt", Data("plain text\n".utf8))
        defer { try? FileManager.default.removeItem(at: d2) }
        try save("more text", over: text, tabFile: text)
        let (d3, bin) = try makeFile("other.bin", Data([0x00, 0x00, 0x01]))
        defer { try? FileManager.default.removeItem(at: d3) }
        try BinaryHeldPolicy.guardOverwrite(of: bin, tabFile: text, confirmedReplace: false, editingAllowed: false, tabIsBinaryPlist: false)
        try BinaryHeldPolicy.guardOverwrite(of: bin, tabFile: nil, confirmedReplace: false, editingAllowed: false, tabIsBinaryPlist: false)
        let (d4, empty) = try makeFile("empty.txt", Data())
        defer { try? FileManager.default.removeItem(at: d4) }
        try save("first text", over: empty, tabFile: empty)
    }
    /// The production call site: `EditorDocument.write` (CedricApp, which these tests can't
    /// import) must make its checks through `BinaryHeldPolicy.checkBeforeWrite`, the function
    /// the tests above exercise, and must not call the pieces on its own.
    @Test func editorDocumentWriteGoesThroughTheSharedChecks() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/EditorDocument.swift"), encoding: .utf8)
        #expect(text.contains("BinaryHeldPolicy.checkBeforeWrite("), "EditorDocument.write must call BinaryHeldPolicy.checkBeforeWrite")
        #expect(!text.contains("BinaryHeldPolicy.guardOverwrite("), "a direct guardOverwrite call would bypass what the tests exercise")
        #expect(!text.contains("BinaryHeldPolicy.guardSave("), "a direct guardSave call would bypass what the tests exercise")
    }

    // MARK: astra-173: reloading a binary replacement re-holds the tab

    @Test func reloadActionReholdsTextAndReadOnlyTabsWhenDiskBecomesBinary() {
        // Text tab or held/read-only binary tab whose file on disk now looks binary: hold as binary.
        #expect(BinaryHeldPolicy.reloadAction(diskLooksBinary: true, wasEditableBinary: false) == .holdBinary)
        // User explicitly chose Allow Editing: reloading another binary version keeps text editing.
        #expect(BinaryHeldPolicy.reloadAction(diskLooksBinary: true, wasEditableBinary: true) == .loadText)
        // File on disk is plain text: normal text reload.
        #expect(BinaryHeldPolicy.reloadAction(diskLooksBinary: false, wasEditableBinary: false) == .loadText)
        #expect(BinaryHeldPolicy.reloadAction(diskLooksBinary: false, wasEditableBinary: true) == .loadText)
    }

    @Test func editorReloadPathsUseBinaryHeldPolicy() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/EditorWindowController.swift"), encoding: .utf8)
        let occurrences = text.components(separatedBy: "BinaryHeldPolicy.reloadAction(").count - 1
        #expect(occurrences >= 2, "both reloadClean and reloadFromDisk must check BinaryHeldPolicy.reloadAction")
    }
}
