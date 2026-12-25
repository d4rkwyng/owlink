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

    /// FIX (astra-735): the file is looked at, then read in the tab's encoding. Written in between, its new bytes were
    /// shown in the old encoding as a clean tab, which the next save would have written.
    @Test(arguments: [true, false]) func aFileWrittenBetweenTheTwoReadsIsLookedAtAgain(_ chosen: Bool) throws {
        let old = Array("caf".utf8) + [0xE9, 0x0A]
        let url = try temp(old)
        defer { try? FileManager.default.removeItem(at: url) }
        let now = "caf\u{E9} \u{65E5}\u{672C}\n"
        var writes = 0
        let r = try DocumentRead.reread(url, encoding: .latin1, chosen: chosen, betweenReads: {
            writes += 1
            if writes == 1 { try? Data(utf16LE(now)).write(to: url) }
        })
        #expect(r.decoded.text == now)
        #expect(r.formatChanged, "another kind of file: the person is asked")
        // Still 8-bit: the new text, in the tab's encoding, with the stamp of the file it came from.
        try Data(old).write(to: url)
        writes = 0
        let same = try DocumentRead.reread(url, encoding: .latin1, chosen: chosen, betweenReads: {
            writes += 1
            if writes == 1 { try? Data([0xE8, 0x0A]).write(to: url) }
        })
        #expect(same.decoded.text == "\u{E8}\n")
        #expect(!same.formatChanged)
        #expect(same.stamp == (try DocumentRead.read(url).1))
        // Never still: the person is asked, and it ends.
        writes = 0
        let busy = try DocumentRead.reread(url, encoding: .latin1, chosen: chosen, betweenReads: {
            writes += 1
            try? Data([0xE8, UInt8(0x30 + writes), 0x0A]).write(to: url)
        })
        #expect(busy.formatChanged)
        #expect(writes == 3)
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

    func utf16BE(_ s: String) -> [UInt8] {
        [0xFE, 0xFF] + s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    /// FIX (astra-742): a tab reopened as UTF-16 LE; another program
    /// rewrites the file as UTF-16 BE with its BOM (FE FF), same text. The
    /// picked byte order read the bytes swapped and a clean reload took
    /// the mojibake silently: the reread must ask (the bar), and what it
    /// read must be the file's text.
    @Test func chosenLEPickRewrittenAsBEWithBOM() throws {
        let url = try temp(utf16LE("héllo\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(utf16BE("héllo\n")).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf16LE, chosen: true)
        #expect(r.formatChanged, "picked UTF-16 LE, file now UTF-16 BE with a BOM: the bar, not a silent reload")
        #expect(r.decoded.text == "héllo\n", "the file's text, not its bytes swapped")
    }

    /// FIX (astra-742, mirror): picked UTF-16 BE, rewritten as LE (FF FE).
    @Test func chosenBEPickRewrittenAsLEWithBOM() throws {
        let url = try temp(utf16BE("héllo\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(utf16LE("héllo\n")).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf16BE, chosen: true)
        #expect(r.formatChanged, "picked UTF-16 BE, file now UTF-16 LE with a BOM: the bar, not a silent reload")
        #expect(r.decoded.text == "héllo\n", "the file's text, not its bytes swapped")
    }

    /// GUARD: picked BE, rewritten in the same byte order: silent, as LE.
    @Test func chosenBEStaysSilentOnSameOrderRewrite() throws {
        let url = try temp(utf16BE("hi\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(utf16BE("hello wörld\n")).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf16BE, chosen: true)
        #expect(!r.formatChanged)
        #expect(r.decoded.text == "hello wörld\n")
        #expect(r.decoded.encoding == .utf16BE)
    }

    /// GUARD (#158): a picked UTF-8 tab whose file gains a BOM reloads
    /// silently as UTF-8 (with the BOM), no bar.
    @Test func chosenUTF8PickKeptWhenBOMAdded() throws {
        let url = try temp(Array("café\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0xEF, 0xBB, 0xBF] + Array("café\n".utf8)).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf8, chosen: true)
        #expect(!r.formatChanged)
        #expect(r.decoded.text == "café\n")
        #expect(r.decoded.encoding == .utf8BOM)
    }

    /// GUARD: a UTF-16 BE tab the user did not pick re-detects: the file
    /// rewritten as LE with a BOM reads as LE, silently.
    @Test func unchosenUTF16TabRedetectsByteOrder() throws {
        let url = try temp(utf16BE("héllo\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(utf16LE("héllo\n")).write(to: url)
        let r = try DocumentRead.reread(url, encoding: .utf16BE, chosen: false)
        #expect(!r.formatChanged)
        #expect(r.decoded.text == "héllo\n")
        #expect(r.decoded.encoding == .utf16LE)
    }

    /// GUARD: picked BE over a BOM-less file the heuristic calls LE (the
    /// user overrode a guess): no BOM says otherwise, so no bar.
    @Test func chosenBEOverBOMlessLEGuessStaysSilent() throws {
        let bytes = Array(utf16LE("hello\n").dropFirst(2))
        let url = try temp(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TextCodec.detectEncoding(Data(bytes)) == .utf16LENoBOM, "precondition: the heuristic says LE")
        let r = try DocumentRead.reread(url, encoding: .utf16BE, chosen: true)
        #expect(!r.formatChanged)
        #expect(r.decoded.encoding == .utf16BENoBOM)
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
