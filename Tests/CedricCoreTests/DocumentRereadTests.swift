import Foundation
import Testing
@testable import CedricCore

/// A tab that reads its file again (Reload, Revert to Saved, the file-watch
/// reload of a clean tab, a clean session restore) must not decode bytes
/// another program rewrote in another encoding with the tab's old one:
/// that showed mojibake as a clean tab, and the next save mixed encodings.
@Suite struct DocumentRereadTests {
    func temp(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reread-\(UUID().uuidString).txt")
        try Data(bytes).write(to: url)
        return url
    }

    func utf16LE(_ s: String) -> [UInt8] {
        [0xFF, 0xFE] + s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    /// A UTF-16 LE tab; the file is rewritten as UTF-8 ("hello world\n", 12 bytes).
    @Test func autoReloadOfCleanTabAsksWhenFamilyChanges() throws {
        let url = try temp(utf16LE("hi\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        let (first, _) = try DocumentRead.read(url)
        #expect(first.encoding == .utf16LE)
        try Data("hello world\n".utf8).write(to: url)
        let r = try DocumentRead.reread(url, encoding: first.encoding, chosen: false)
        #expect(r.decoded.text == "hello world\n")
        #expect(r.decoded.encoding == .utf8)
        #expect(r.formatChanged, "another family: an automatic reload asks first")
    }

    /// A guessed 8-bit tab; the file is fixed to UTF-8 elsewhere. A save of
    /// an edit afterwards must be valid UTF-8.
    @Test func reloadAndRevertTakeTheRewrittenEncoding() throws {
        let url = try temp(Array("caf".utf8) + [0xE9, 0x0A, 0x93, 0x0A])
        defer { try? FileManager.default.removeItem(at: url) }
        let (first, _) = try DocumentRead.read(url)
        #expect(first.encodingGuessed)
        try Data("café\n".utf8).write(to: url)
        let r = try DocumentRead.reread(url, encoding: first.encoding, chosen: false)
        #expect(r.decoded.text == "café\n")
        #expect(r.decoded.encoding == .utf8)
        #expect(r.formatChanged)
        let saved = try #require(TextCodec.encode(r.decoded.text + "é", encoding: r.decoded.encoding, lineEnding: .lf))
        #expect(String(data: saved, encoding: .utf8) == "café\né")
    }

    /// An encoding the user picked is read as that, whatever the bytes look like.
    @Test func chosenEncodingIsKept() throws {
        let bytes: [UInt8] = Array("caf".utf8) + [0x8E, 0x0A]   // valid in no UTF-8; é in Mac Roman
        let url = try temp(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .macRoman, chosen: true)
        #expect(r.decoded.encoding == .macRoman)
        #expect(r.decoded.text == "café\n")
        #expect(!r.formatChanged)
        // Even where the bytes are valid UTF-8, a picked 8-bit encoding stands.
        try Data("café\n".utf8).write(to: url)
        let again = try DocumentRead.reread(url, encoding: .latin1, chosen: true)
        #expect(again.decoded.encoding == .latin1)
        #expect(again.decoded.text == "cafÃ©\n")
        #expect(!again.formatChanged)
    }

    /// Nothing rewritten: same text, same encoding, no question.
    @Test func unchangedFileReadsSilently() throws {
        let url = try temp(Array("plain\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .utf8, chosen: false)
        #expect(r.decoded.text == "plain\n")
        #expect(r.decoded.encoding == .utf8)
        #expect(!r.formatChanged)
    }

    /// A guessed 8-bit tab whose file is still not UTF-8 keeps the tab's guess.
    @Test func eightBitGuessStaysWhileFileIsEightBit() throws {
        let url = try temp(Array("caf".utf8) + [0xE9, 0x0A])
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .macRoman, chosen: false)
        #expect(r.decoded.encoding == .macRoman)
        #expect(!r.formatChanged)
    }

    /// A BOM appearing in UTF-8 stays inside the family: read as it is now.
    @Test func bomChangeStaysInFamily() throws {
        let url = try temp([0xEF, 0xBB, 0xBF] + Array("x\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .utf8, chosen: false)
        #expect(r.decoded.encoding == .utf8BOM)
        #expect(r.decoded.text == "x\n")
        #expect(!r.formatChanged)
    }

    /// Text that is now a binary file (NUL bytes) is not taken silently, and
    /// a binary file the user let through is not asked about again.
    @Test func looksBinaryFlipAsks() throws {
        let url = try temp(Array("ab".utf8) + [0x00, 0x00] + Array("cd".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let toBinary = try DocumentRead.reread(url, encoding: .utf8, chosen: false, wasBinary: false)
        #expect(toBinary.decoded.looksBinary)
        #expect(toBinary.formatChanged)
        let stillBinary = try DocumentRead.reread(url, encoding: .utf8, chosen: false, wasBinary: true)
        #expect(!stillBinary.formatChanged)
    }

    /// The session keeps whether the user picked the encoding.
    @Test func sessionTabKeepsChosenFlag() throws {
        var st = SessionTab(path: "/x.txt")
        st.encodingChosen = true
        let back = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(st))
        #expect(back.encodingChosen == true)
        let old = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(SessionTab(path: "/y.txt")))
        #expect(old.encodingChosen == nil)
    }

    /// Clean session restore: the tab was saved as UTF-16 LE (not picked) and
    /// the file was rewritten as UTF-8 while Owlink was closed. The restore
    /// reads it as the file is now, with no bar to ask first.
    @Test func cleanSessionRestoreDetectsAgain() throws {
        let url = try temp(utf16LE("hi\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        let (first, _) = try DocumentRead.read(url)
        var st = SessionTab(path: url.path)
        st.encoding = first.encoding
        let back = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(st))
        try Data("hello world\n".utf8).write(to: url)
        let r = try DocumentRead.reread(url, encoding: back.encoding, chosen: back.encodingChosen == true)
        #expect(r.decoded.text == "hello world\n")
        #expect(r.decoded.encoding == .utf8)
    }

    /// The session keeps a picked encoding through a restore too.
    @Test func cleanSessionRestoreKeepsAPickedEncoding() throws {
        let url = try temp(Array("caf".utf8) + [0x8E, 0x0A])
        defer { try? FileManager.default.removeItem(at: url) }
        var st = SessionTab(path: url.path)
        st.encoding = .macRoman
        st.encodingChosen = true
        let back = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(st))
        let r = try DocumentRead.reread(url, encoding: back.encoding, chosen: back.encodingChosen == true)
        #expect(r.decoded.encoding == .macRoman)
        #expect(r.decoded.text == "café\n")
    }

    /// The save is the harm (HK-47): a tab reloads a file another program
    /// rewrote in another encoding, and is saved with no edit. The bytes on
    /// disk must be the new file's bytes, in the new encoding. (GUARD: the
    /// no-edit round trip is lossless even on the old code; the harm shows
    /// once the text is edited, see the next test.)
    @Test func saveAfterReloadWritesTheNewFilesBytes() throws {
        let url = try temp(utf16LE("hi\n"))
        defer { try? FileManager.default.removeItem(at: url) }
        let (first, _) = try DocumentRead.read(url)
        let newBytes = Data("hello world\n".utf8)
        try newBytes.write(to: url)
        let r = try DocumentRead.reread(url, encoding: first.encoding, chosen: false)
        let d = r.decoded
        let saved = TextCodec.encodeDocument(d.text, encoding: d.encoding, lineEnding: d.lineEnding,
                                             lineBreaks: d.mixedLineEndings ? d.lineBreaks : nil)
        #expect(saved == newBytes)
    }

    /// From a guessed 8-bit tab and a file fixed to UTF-8 with a non-ASCII
    /// letter, then one more edit: valid UTF-8 end to end (not Latin-1 mixed in).
    @Test func saveAfterReloadAndEditStaysOneEncoding() throws {
        let url = try temp(Array("caf".utf8) + [0xE9, 0x0A, 0x93, 0x0A])
        defer { try? FileManager.default.removeItem(at: url) }
        let (first, _) = try DocumentRead.read(url)
        try Data("café\n".utf8).write(to: url)
        let d = try DocumentRead.reread(url, encoding: first.encoding, chosen: false).decoded
        let saved = try #require(TextCodec.encodeDocument(d.text + "é", encoding: d.encoding, lineEnding: d.lineEnding,
                                                          lineBreaks: d.mixedLineEndings ? d.lineBreaks : nil))
        #expect(saved == Data("café\né".utf8))
    }

    /// GUARD: a file that was not rewritten saves back byte for byte.
    @Test func saveWithoutRewriteIsByteExact() throws {
        let bytes = Data(utf16LE("hi\n"))
        let url = try temp(Array(bytes))
        defer { try? FileManager.default.removeItem(at: url) }
        let (first, _) = try DocumentRead.read(url)
        let d = try DocumentRead.reread(url, encoding: first.encoding, chosen: false).decoded
        #expect(TextCodec.encodeDocument(d.text, encoding: d.encoding, lineEnding: d.lineEnding,
                                         lineBreaks: d.mixedLineEndings ? d.lineBreaks : nil) == bytes)
    }
}
