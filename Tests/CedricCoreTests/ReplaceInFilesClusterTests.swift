import Foundation
import Testing
@testable import CedricCore

/// Replace in Files cluster (Astra r25 CU-1, CU-3, CU-4, CU-5, CU-7, CT-2):
/// astra-516 multiline preview, astra-517 / sonnet-08 UTF-32LE, astra-172
/// binary magics, astra-437 undo of skipped files, astra-515 line-start
/// regex in the single in-editor Replace.
@Suite struct ReplaceInFilesClusterTests {
    func dir() throws -> URL {
        let d = tempDir()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.resolvingSymlinksInPath()
    }

    func put(_ root: URL, _ rel: String, _ data: Data) throws -> URL {
        let u = root.appendingPathComponent(rel)
        try data.write(to: u)
        return u
    }

    func candidates(_ root: URL, _ urls: [URL]) -> [FileReplace.Candidate] {
        urls.map { .init(url: $0, relativePath: String($0.path.dropFirst(root.path.count + 1)), searchStamp: DiskStamp.of($0)) }
    }

    // MARK: astra-516

    func multilineEdit() throws -> ReplaceEdit {
        let re = try FindEngine.regex("(?s)BEGIN.*?END", FindOptions(regex: true, caseSensitive: true))
        let text = "x BEGIN\nkeep this paragraph\nEND tail\nnext line\n"
        return try #require(FileReplace.edits(in: text, regex: re, query: ReplaceQuery(query: "", template: "SUMMARY", regex: true)).first)
    }

    @Test func rifMultilinePreviewNamesEveryDeletedLine() throws {
        let e = try multilineEdit()
        #expect(e.removedLineBreaks == 2)
        #expect(e.struckDisplay == "BEGIN⏎keep this paragraph⏎END", "the whole match is what Replace All deletes")
    }

    @Test func rifMultilinePreviewContinuesAfterTheLastDeletedLine() throws {
        let e = try multilineEdit()
        #expect(e.tailText == " tail", "what is kept after the match, on the line it ends on")
    }

    @Test func rifSingleLinePreviewIsUnchanged() throws {
        let re = try FindEngine.regex("owl", FindOptions(regex: false, caseSensitive: true))
        let e = try #require(FileReplace.edits(in: "a owl b\n", regex: re, query: ReplaceQuery(query: "owl", template: "cat")).first)
        #expect(e.removedLineBreaks == 0 && e.struckDisplay == "owl" && e.tailText.isEmpty)
        #expect(e.lineText == "a owl b" && e.lineRange == NSRange(location: 2, length: 3))
    }

    @Test func rifAVeryLongMatchIsCutWithAMarker() throws {
        let body = String(repeating: "x\n", count: 1000)
        let re = try FindEngine.regex("(?s)BEGIN.*END", FindOptions(regex: true, caseSensitive: true))
        let e = try #require(FileReplace.edits(in: "BEGIN\n" + body + "END\n", regex: re, query: ReplaceQuery(query: "", template: "", regex: true)).first)
        #expect(e.removedCut && e.removedText.utf16.count == ReplaceEdit.removedPreviewLimit)
        #expect(e.struckDisplay.contains("…"), "a cut preview says so")
        #expect(e.range.length > ReplaceEdit.removedPreviewLimit && e.removedLineBreaks == 1001)
    }

    // MARK: astra-517 / sonnet-08 / CT-2

    var utf32LE: Data { Data([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00]) }

    @Test func rifUTF32LEFileIsNotDecodedAsUTF16() {
        #expect(TextCodec.decode(utf32LE) == nil, "no NUL-per-character UTF-16 reading that a save would write back as UTF-16")
        #expect(TextCodec.looksBinary(utf32LE) && FileSearch.looksBinary(utf32LE))
        let be = Data([0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x41])
        #expect(TextCodec.decode(be) == nil && TextCodec.looksBinary(be))
    }

    @Test func rifReplaceInFilesLeavesAUTF32LEFileAlone() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let f = try put(root, "u32.txt", utf32LE)
        let q = ReplaceQuery(query: "A", template: "BC", caseSensitive: true)
        let plan = try FileReplace.plan(q, root: root, candidates: candidates(root, [f]))
        #expect(plan.files.isEmpty && plan.skipped.map(\.reason) == [.binary])
        let report = FileReplace.apply(plan.files, query: q, root: root, store: store)
        #expect(report.written.isEmpty)
        #expect(try Data(contentsOf: f) == utf32LE)
    }

    @Test func rifUTF16LEWithABOMStillDecodes() throws {
        let le = Data([0xFF, 0xFE]) + Data("hi\n".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        #expect(TextCodec.decode(le)?.text == "hi\n" && TextCodec.decode(le)?.encoding == .utf16LE)
        #expect(!TextCodec.looksBinary(le))
        // A BOM and a NUL that is not whole UTF-32 units (5 bytes) is still UTF-16.
        #expect(!TextCodec.hasUTF32BOM(Data([0xFF, 0xFE, 0x00, 0x00, 0x41])))
    }

    // MARK: astra-532 (a remembered encoding must not unlock UTF-32)

    @Test func rifUTF32LEWithARememberedUTF16LEIsRefused() {
        #expect(TextCodec.decode(utf32LE, as: .utf16LE) == nil)
        #expect(TextCodec.decode(utf32LE, as: .utf16LENoBOM) == nil)
    }

    /// astra-533: a UTF-32 file cut off part way through a character was read, and could be saved, as UTF-16.
    @Test func rifACutOffUTF32FileIsRefusedToo() throws {
        let whole = Data([0xFF, 0xFE, 0, 0]) + Data("Hi 😀\n".unicodeScalars.flatMap { c in (0..<4).map { UInt8(c.value >> (8 * $0) & 0xFF) } })
        for cut in 1...3 {
            let bytes = Data(whole.dropLast(cut))
            #expect(TextCodec.hasUTF32BOM(bytes) && TextCodec.looksBinary(bytes) && FileSearch.looksBinary(bytes), "\(cut) bytes short")
            #expect(TextCodec.decode(bytes, as: .utf16LE) == nil)
        }
        // GUARD: UTF-16 LE text that starts with a NUL, and one with a character outside the BMP.
        for text in ["\0ab", "\0Hello", "\0a😀b"] {
            let le = Data([0xFF, 0xFE]) + Data(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
            if le.count % 4 != 0 { #expect(TextCodec.decode(le, as: .utf16LE)?.text == text) }
        }
    }

    @Test func rifUTF32BEWithARememberedUTF16BEIsRefused() {
        let be = Data([0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x41])
        #expect(TextCodec.decode(be, as: .utf16BE) == nil)
    }

    /// The entry Reload, Revert, session restore and an encoding reopen all
    /// use (EditorDocument.read -> DocumentRead.read): it throws, so no
    /// text reaches an editable tab, and the file is not touched.
    @Test func rifReadingAUTF32FileWithARememberedEncodingThrowsAndTouchesNothing() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let f = try put(root, "u32.txt", utf32LE)
        #expect(throws: (any Error).self) { try DocumentRead.read(f, encoding: .utf16LE) }
        #expect(throws: (any Error).self) { try DocumentRead.read(f, encoding: .utf16LE, shareBytes: true) }
        #expect(try Data(contentsOf: f) == utf32LE)
    }

    @Test func rifARememberedUTF16LEStillReadsAUTF16File() {
        let le = Data([0xFF, 0xFE]) + Data("hi\n".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        #expect(TextCodec.decode(le, as: .utf16LE)?.text == "hi\n")
    }

    // MARK: astra-172

    @Test func rifReplaceInFilesRefusesAPDF() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = Data("%PDF-1.4\n1 0 obj\n<< /Title (Owlink) >>\nendobj\nstartxref\n823\n%%EOF\n".utf8)
        let f = try put(root, "doc.txt", pdf)
        let plan = try FileReplace.plan(ReplaceQuery(query: "Owlink", template: "Owlink Pro"), root: root, candidates: candidates(root, [f]))
        #expect(plan.files.isEmpty && plan.skipped.map(\.reason) == [.binary])
    }

    @Test func rifReplaceInFilesRefusesImageAndZipMagics() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let tail = Data(" owl metadata owl\n".utf8)
        let magics: [(String, [UInt8])] = [
            ("png", [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), ("gif", Array("GIF89a".utf8)),
            ("jpg", [0xFF, 0xD8, 0xFF, 0xE0]), ("zip", [0x50, 0x4B, 0x03, 0x04]),
        ]
        var urls: [URL] = []
        for (n, m) in magics { urls.append(try put(root, "\(n).txt", Data(m) + tail)) }
        let plan = try FileReplace.plan(ReplaceQuery(query: "owl", template: "hoot"), root: root, candidates: candidates(root, urls))
        #expect(plan.files.isEmpty, "none of them is written")
        #expect(plan.skippedCount(.binary) == magics.count)
    }

    @Test func rifPlainTextThatMerelyStartsLikeAMagicIsStillReplaced() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let a = try put(root, "a.txt", Data("%PDF notes: owl\n".utf8))
        let b = try put(root, "b.txt", Data("GIF8 and PK and owl\n".utf8))
        let q = ReplaceQuery(query: "owl", template: "hoot")
        let plan = try FileReplace.plan(q, root: root, candidates: candidates(root, [a, b]))
        #expect(plan.files.count == 2)
        let report = FileReplace.apply(plan.files, query: q, root: root, store: store)
        #expect(report.written.count == 2)
        #expect(try Data(contentsOf: a) == Data("%PDF notes: hoot\n".utf8))
    }

    // MARK: astra-437

    @Test func rifUndoLeavesASkippedFileAloneEvenWhenItNowHoldsTheOutput() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let a = try put(root, "a.txt", Data("owl\n".utf8))
        let b = try put(root, "b.txt", Data("owl\n".utf8))
        let q = ReplaceQuery(query: "owl", template: "hoot")
        let plan = try FileReplace.plan(q, root: root, candidates: candidates(root, [a, b]))
        let planned = Data("hoot\n".utf8)
        // The user saves exactly the planned output over `a` between the temp write and the rename.
        let report = FileReplace.apply(plan.files, query: q, root: root, store: store, betweenWriteAndRename: { url in
            if url == a { try? planned.write(to: url) }
        })
        #expect(report.skipped.map(\.url) == [a] && report.written == [b])
        let op = try #require(report.operation)
        let undone = store.undo(op)
        #expect(try Data(contentsOf: a) == planned, "the skipped file was never replaced, so undo must not touch it")
        #expect(undone.restored == [b])
        #expect(try Data(contentsOf: b) == Data("owl\n".utf8))
        #expect(undone.skipped.isEmpty)
    }

    @Test func rifUndoStillRestoresWhatWasWritten() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let a = try put(root, "a.txt", Data("owl\n".utf8))
        let q = ReplaceQuery(query: "owl", template: "hoot")
        let plan = try FileReplace.plan(q, root: root, candidates: candidates(root, [a]))
        let report = FileReplace.apply(plan.files, query: q, root: root, store: store)
        #expect(try Data(contentsOf: a) == Data("hoot\n".utf8))
        let undone = store.undo(try #require(report.operation))
        #expect(undone.restored == [a] && !undone.remaining)
        #expect(try Data(contentsOf: a) == Data("owl\n".utf8))
    }

    // MARK: astra-515

    func lineStart() throws -> NSRegularExpression {
        try FindEngine.regex("^cat", FindOptions(regex: true, caseSensitive: true))
    }

    @Test func rifACaretInsideALineIsNotALineStartForFindNext() throws {
        let re = try lineStart()
        #expect(FindEngine.next(re, in: "catcat" as NSString, from: 3, wrap: false) == nil)
        #expect(FindEngine.next(re, in: "catcat" as NSString, from: 3)?.location == 0, "wraps to the real line start")
    }

    @Test func rifReplaceRevalidationRefusesAMidLineSelection() throws {
        let re = try lineStart()
        let text = "Xcat" as NSString
        #expect(FindEngine.match(re, in: "catcat" as NSString, exactly: NSRange(location: 3, length: 3)) == nil)
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 1, length: 3)) == nil)
    }

    @Test func rifDollarAtTheCaretIsNotALineEndGoingBackwards() throws {
        let re = try FindEngine.regex("cat$", FindOptions(regex: true, caseSensitive: true))
        #expect(FindEngine.next(re, in: "catcat" as NSString, from: 3, backwards: true, wrap: false) == nil)
    }

    @Test func rifALineStartMatchIsStillFoundAndReplaceable() throws {
        let re = try lineStart()
        let text = "cat\ncat\n" as NSString
        #expect(FindEngine.next(re, in: text, from: 1, wrap: false)?.location == 4)
        #expect(FindEngine.next(re, in: text, from: 0, wrap: false)?.location == 0)
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 4, length: 3))?.range == NSRange(location: 4, length: 3))
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 4, length: 2)) == nil, "a different span is not the match")
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 4, length: 0)) == nil)
    }
}
