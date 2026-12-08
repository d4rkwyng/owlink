import Foundation
import Testing
@testable import CedricCore

/// A tab whose encoding the user picked reads its file again as that
/// encoding, but a file that is now another kind (binary, or another
/// encoding family) still gets the Changed on disk bar, not a silent reload.
@Suite struct DocumentRereadChosenTests {
    func temp(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reread-chosen-\(UUID().uuidString).txt")
        try Data(bytes).write(to: url)
        return url
    }

    func utf16LE(_ s: String) -> [UInt8] {
        [0xFF, 0xFE] + s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    /// FIX: a picked UTF-16 tab; the file is rewritten as binary (NUL bytes).
    @Test func chosenTabAsksWhenFileBecomesBinary() throws {
        let url = try temp(utf16LE("hi\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(Array("ab".utf8) + [0x00, 0x00, 0x01, 0x02, 0x00, 0x00] + Array("cd".utf8)).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf16LE, chosen: true, wasBinary: false)
        #expect(r.formatChanged, "picked encoding, file now binary: the bar, not a silent reload")
    }

    /// FIX: the reverse. A binary file the user let through is now plain text.
    @Test func chosenBinaryTabAsksWhenFileBecomesText() throws {
        let url = try temp(Array("plain text\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .utf8, chosen: true, wasBinary: true)
        #expect(r.formatChanged, "picked encoding, binary before, text now: the bar")
    }

    /// FIX: a picked UTF-16 tab; the file is rewritten as UTF-8 text.
    @Test func chosenTabAsksWhenFamilyChanges() throws {
        let url = try temp(utf16LE("hi\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("hello world\n".utf8).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf16LE, chosen: true)
        #expect(r.formatChanged, "picked UTF-16, file now UTF-8: the bar")
    }

    /// GUARD: picked encoding, a rewrite of the same kind: no bar, and the
    /// text is decoded in the picked encoding.
    @Test func chosenTabStaysSilentOnSameKindRewrite() throws {
        let url = try temp(utf16LE("hi\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(utf16LE("hello world\n")).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf16LE, chosen: true)
        #expect(!r.formatChanged)
        #expect(r.decoded.text == "hello world\n")
        #expect(r.decoded.encoding == .utf16LE)
    }

    /// GUARD: a picked 8-bit encoding over bytes that are also valid UTF-8
    /// (the user reopened it that way on purpose) is not a rewrite.
    @Test func chosenEightBitOverUTF8BytesStaysSilent() throws {
        let url = try temp(Array("café\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .latin1, chosen: true)
        #expect(!r.formatChanged)
        #expect(r.decoded.encoding == .latin1)
    }

    /// The utf8 / utf8BOM question (opus-01 (2)): a session tab picked as
    /// UTF-8; the file now starts with a BOM. The restore reads it as it is
    /// now (UTF-8 with a BOM): the pick must survive.
    @Test func restoreKeepsAPickAcrossAUTF8BOM() throws {
        let url = try temp([0xEF, 0xBB, 0xBF] + Array("x\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        var st = SessionTab(path: url.path)
        st.encoding = .utf8
        st.encodingChosen = true
        let r = try DocumentRead.reread(url, encoding: st.encoding, chosen: st.encodingChosen == true)
        #expect(r.decoded.encoding == .utf8BOM)
        #expect(DocumentRead.keepsPick(stored: st.encoding, now: r.decoded.encoding),
                "the pick is kept: UTF-8 with or without a BOM is the same pick")
        #expect(!DocumentRead.keepsPick(stored: .utf8, now: .utf16LE), "GUARD: another family drops the pick")
        #expect(!DocumentRead.keepsPick(stored: .macRoman, now: .latin1), "GUARD: another 8-bit encoding drops the pick")
        #expect(DocumentRead.keepsPick(stored: .macRoman, now: .macRoman))
    }

    /// The bar's text: no unsaved edits to promise on a clean tab.
    @Test func barTextForACleanTabWhoseFileChangedKind() {
        let t = DiskChangeNotice.text(name: "a.txt", dirty: false, formatChanged: true)
        #expect(t.contains("a.txt"))
        #expect(t.contains("is now a different kind of file"))
        #expect(!t.contains("unsaved edits"))
    }

    /// GUARD: a dirty tab keeps the existing text, whatever changed.
    @Test func barTextForADirtyTabKeepsTheEditsPromise() {
        for fc in [false, true] {
            let t = DiskChangeNotice.text(name: "a.txt", dirty: true, formatChanged: fc)
            #expect(t == "“a.txt” changed on disk. Your unsaved edits are still here.")
        }
    }

    /// FIX: a clean tab whose file changed and could not be read again (not
    /// another kind of file): no unsaved edits to promise.
    @Test func barTextForACleanTabWhoseRereadFailedHasNoEditsPromise() {
        let t = DiskChangeNotice.text(name: "a.txt", dirty: false, formatChanged: false)
        #expect(t.contains("a.txt"))
        #expect(t.contains("changed on disk"))
        #expect(!t.contains("unsaved edits"))
    }
}
