import Foundation
import Testing
@testable import CedricCore

/// astra-129: Format › Line Endings on a held-binary tab dirtied it, quit saved
/// its empty text as a buffer, and restore opened an empty editable tab whose
/// ⌘S wrote 0 bytes over the binary. One test per layer.
@Suite struct BinaryHeldPolicyTests {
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
        // What EditorDocument.write does: the guard first, then the bytes.
        func save(_ text: String, blocked: Bool) throws {
            try BinaryHeldPolicy.guardSave(binaryBlocksSave: blocked)
            try DocumentWrite.write(Data(text.utf8), to: url)
        }
        #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save("", blocked: true) }
        #expect(try Data(contentsOf: url) == binary, "0 bytes must not be written over the binary")
        try save("text", blocked: false)
        #expect(try Data(contentsOf: url) == Data("text".utf8))
    }
}
