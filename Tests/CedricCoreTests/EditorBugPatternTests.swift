import Foundation
import Testing
@testable import CedricCore

/// Bug patterns seen in other editors, run against Owlink's core (the Mac tab and the iOS
/// document both go through these types). Real files in temp folders, no mocks of the disk.
///
/// A test that fails on main is a finding: it is kept and disabled with "finding: <id>" (or
/// "known: <existing id>") so the suite stays green. Run them anyway with
/// `OWLINK_FINDINGS=1 Scripts/test.sh --filter EditorBugPattern`.
enum Findings {
    static var run: Bool { ProcessInfo.processInfo.environment["OWLINK_FINDINGS"] == "1" }
}

private func scratch<T>(_ body: (URL) throws -> T) throws -> T {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bugpattern-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    return try body(dir)
}

// MARK: 1. Silent overwrite of a file changed outside while the buffer is dirty

@Suite struct EditorBugPattern1ExternalWriteTests {
    /// A tab that read `original`; its stamp is what ⌘S compares with.
    private func open(_ dir: URL, _ original: String = "line one\nline two\n") throws -> (url: URL, known: DiskStamp) {
        let url = dir.appendingPathComponent("note.txt")
        try Data(original.utf8).write(to: url)
        let (_, stamp) = try DocumentRead.read(url)
        return (url, try #require(stamp))
    }

    /// ⌘S: the tab's check first (the sheet), then the writer's own (expecting).
    private func save(_ text: String, to url: URL, known: DiskStamp) -> (sheet: Bool, wrote: Bool) {
        let sheet = DiskCheck.run(known: known, at: url, for: .save).status == .changed
        if sheet { return (true, false) }
        let wrote = (try? DocumentWrite.write(Data(text.utf8), to: url, expecting: known)) != nil
        return (false, wrote)
    }

    @Test func anAppendFromTheTerminalGetsTheSheetAndNoWrite() throws {
        try scratch { dir in
            let (url, known) = try open(dir)
            let h = try FileHandle(forWritingTo: url)       // echo x >> file
            try h.seekToEnd(); try h.write(contentsOf: Data("x\n".utf8)); try h.close()
            let r = save("my edit\n", to: url, known: known)
            #expect(r.sheet && !r.wrote)
            #expect(try String(contentsOf: url, encoding: .utf8) == "line one\nline two\nx\n")
            // And the writer alone refuses too, were the sheet skipped.
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data("my edit\n".utf8), to: url, expecting: known) }
            #expect(try String(contentsOf: url, encoding: .utf8) == "line one\nline two\nx\n")
        }
    }

    /// Write a temp file next to it and rename over it, as agents and `sed -i` do. `sameSizeAndDate`: the
    /// replacement has the same size and its date is set equal to the tab's, so only the inode differs.
    @Test(arguments: [false, true])
    func anAgentStyleAtomicReplaceGetsTheSheet(sameSizeAndDate: Bool) throws {
        try scratch { dir in
            let (url, known) = try open(dir)
            let replacement = sameSizeAndDate ? "line ONE\nline TWO\n" : "different size, so much longer\n"
            let tmp = dir.appendingPathComponent(".note.txt.tmp")
            try Data(replacement.utf8).write(to: tmp)
            try FileManager.default.setAttributes([.modificationDate: sameSizeAndDate ? known.modified! : Date()], ofItemAtPath: tmp.path)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            let r = save("my edit\n", to: url, known: known)
            #expect(r.sheet && !r.wrote)
            #expect(try String(contentsOf: url, encoding: .utf8) == replacement)
        }
    }

    /// `touch file`: content identical, date newer. Owlink asks (the conservative side: nothing is
    /// written without the person choosing). Pinned so a change to "ignore the touch" is deliberate.
    @Test func aTouchWithIdenticalContentStillGetsTheSheetAndNoWrite() throws {
        try scratch { dir in
            let (url, known) = try open(dir)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
            let r = save("my edit\n", to: url, known: known)
            #expect(r.sheet && !r.wrote)
            #expect(try String(contentsOf: url, encoding: .utf8) == "line one\nline two\n")
        }
    }

    @Test func aDeletedFileIsMissingNotChanged() throws {
        try scratch { dir in
            let (url, known) = try open(dir)
            try FileManager.default.removeItem(at: url)
            #expect(DiskStamp.status(known: known, at: url) == .missing)
        }
    }

    /// A tool that rewrites the bytes in place, same length, and puts the old date back (`touch -r`,
    /// `rsync -t --inplace`, a backup restore). Size, date and inode all match the tab's stamp: the change
    /// time (ctime) differs, so the bytes are compared (DiskCheck). Was finding stamp-ctime (pat-01).
    @Test func aSameSizeInPlaceRewriteWithTheDateRestoredGetsTheSheet() throws {
        try scratch { dir in
            let (url, known) = try open(dir)
            let h = try FileHandle(forWritingTo: url)
            try h.write(contentsOf: Data("LINE ONE\nLINE TWO\n".utf8)); try h.close()      // same 18 bytes
            try FileManager.default.setAttributes([.modificationDate: known.modified!], ofItemAtPath: url.path)
            let r = save("my edit\n", to: url, known: known)
            #expect(r.sheet && !r.wrote, "sheet=\(r.sheet) wrote=\(r.wrote); disk now: \(String(describing: try? String(contentsOf: url, encoding: .utf8)))")
        }
    }
}

// MARK: 2. Save writes lossy bytes when the encoding can't represent the text

@Suite struct EditorBugPattern2LossySaveTests {
    static let eightBit: [TextEncoding] = [.latin1, .windows1252, .macRoman]
    static let texts = ["plain", "café", "emoji 😀", "smart “quotes” – dash", "€", "Ω", "日本語", "\u{81}", "\u{2022}", "ÿ", "Ÿ"]

    @Test func anUnrepresentableCharacterMakesTheEncoderRefuseSoNothingIsWritten() throws {
        try scratch { dir in
            for enc in Self.eightBit {
                let url = dir.appendingPathComponent("\(enc.rawValue).txt")
                let original = Data("caf".utf8) + Data([0xE9]) + Data("\n".utf8)
                try original.write(to: url)
                let (d, stamp) = try DocumentRead.read(url, encoding: enc)
                let edited = d.text + "😀\n"                  // pasted an emoji
                let data = TextCodec.encodeDocument(edited, encoding: enc, lineEnding: d.lineEnding, lineBreaks: nil)
                #expect(data == nil, "\(enc): an emoji must not encode (it would be lossy)")
                #expect(!TextCodec.canEncode(edited, as: enc), "\(enc)")
                // The save path writes only non-nil data (EditorDocument.save throws on nil).
                if let data { try DocumentWrite.write(data, to: url, expecting: stamp) }
                #expect(try Data(contentsOf: url) == original, "\(enc): file bytes must be unchanged")
            }
        }
    }

    /// `canEncode` (used by the encoding menu, Replace in Files) and `encode` (used by every save) must
    /// agree, or one of them lets a lossy write through or refuses a good one.
    @Test func canEncodeAgreesWithEncodeForEveryEightBitEncoding() {
        for enc in Self.eightBit {
            for t in Self.texts {
                let encodes = TextCodec.encode(t, encoding: enc, lineEnding: .lf) != nil
                #expect(TextCodec.canEncode(t, as: enc) == encodes, "\(enc) \(t.unicodeScalars.map(\.value))")
            }
        }
    }

    /// A decomposed é (e + U+0301) in a Latin-1 tab: `canEncode` says no (a scalar above 255), but `encode`
    /// accepts it because Foundation normalizes to U+00E9. Save then writes different scalars than the
    /// buffer holds (the combining mark is gone), with no notice; Swift's `==` hides it (canonical equality).
    @Test(.disabled(if: !Findings.run, "finding: latin1-nfd-normalize (Low): save normalizes decomposed text in 8-bit encodings"))
    func aDecomposedLetterIsNotSilentlyRewrittenByASaveInLatin1() {
        let t = "e\u{301}"
        for enc in Self.eightBit {
            guard let data = TextCodec.encode(t, encoding: enc, lineEnding: .lf) else { continue }   // refusing is fine
            let back = TextCodec.decode(data, as: enc)?.text
            #expect(back?.unicodeScalars.map(\.value) == t.unicodeScalars.map(\.value),
                    "\(enc): saved \(Array(data)) which reads back as scalars \(back?.unicodeScalars.map(\.value) ?? [])")
        }
    }

    /// Whatever encode accepts must decode back to the same text (no silent substitution, e.g. "?").
    @Test func whatEncodeAcceptsDecodesBackToTheSameText() {
        for enc in Self.eightBit + [.utf8, .utf8BOM, .utf16LE, .utf16BE] {
            for t in Self.texts {
                guard let data = TextCodec.encode(t, encoding: enc, lineEnding: .lf),
                      let back = TextCodec.decode(data, as: enc) else { continue }
                #expect(back.text.unicodeScalars.map(\.value) == t.unicodeScalars.map(\.value), "\(enc) \(t.unicodeScalars.map(\.value)): came back \(back.text.unicodeScalars.map(\.value))")
            }
        }
    }
}

// MARK: 3. Wrong encoding guess, saved back after open

@Suite struct EditorBugPattern3WrongGuessTests {
    struct Sample: CustomStringConvertible, Sendable {
        var name: String
        var bytes: [UInt8]
        var description: String { name }
    }

    static func cf(_ e: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
    }

    static let samples: [Sample] = {
        func s(_ name: String, _ text: String, _ enc: String.Encoding) -> Sample {
            Sample(name: name, bytes: [UInt8](text.data(using: enc, allowLossyConversion: false)!))
        }
        return [
            s("MacRoman", "Hello café – naïve “quotes” Ω ≠ π\n", .macOSRoman),
            s("GB2312 (EUC-CN)", "Hello 你好，世界。简体中文测试\n", cf(.EUC_CN)),
            s("Shift-JIS", "Hello こんにちは 日本語のテキスト\n", .shiftJIS),
            s("EUC-JP", "Hello こんにちは 日本語\n", .japaneseEUC),
            s("Big5", "Hello 你好，世界。繁體中文\n", cf(.big5)),
            s("Windows-1251", "Hello Привет мир\n", .windowsCP1251),
            s("Windows-1252", "Hello “smart” – €5 …\n", .windowsCP1252),
            s("Latin-1", "Hello café señor\n", .isoLatin1),
            Sample(name: "UTF-8 with a stray 0xFF", bytes: Array("Hello ".utf8) + [0xFF] + Array(" world\n".utf8)),
            Sample(name: "UTF-8 cut mid character", bytes: Array("Hello ".utf8) + [0xE6, 0x97]),
        ]
    }()

    /// What one open-and-save did. Nil from `openAndSave` means Owlink refused to open the bytes as text.
    /// `bytes` nil: encode refused, so nothing was written. An empty `bytes` is a file the save left empty, not a refusal.
    private struct OpenedSave {
        var decoded: DecodedText
        /// The text encode was given: the opened text, or that text after `edit`.
        var text: String
        var bytes: [UInt8]?
    }

    /// Open (detected), save as a tab does.
    private func openAndSave(_ bytes: [UInt8], edit: ((String) -> String)?) throws -> OpenedSave? {
        try scratch { dir in
            let url = dir.appendingPathComponent("f.txt")
            try Data(bytes).write(to: url)
            let d: DecodedText, stamp: DiskStamp?
            do { (d, stamp) = try DocumentRead.read(url) } catch DocumentRead.LoadError.notText { return nil }
            var text = d.text
            if let edit { text = edit(text) }
            let breaks = d.mixedLineEndings ? d.lineBreaks : nil
            guard let data = TextCodec.encodeDocument(text, encoding: d.encoding, lineEnding: d.lineEnding, lineBreaks: breaks) else {
                return OpenedSave(decoded: d, text: text, bytes: nil)
            }
            try DocumentWrite.write(data, to: url, expecting: stamp)
            return OpenedSave(decoded: d, text: text, bytes: [UInt8](try Data(contentsOf: url)))
        }
    }

    private func firstDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(a.count, b.count)
    }

    /// The bytes a save wrote, decoded with the encoding the tab opened, are the text it saved.
    /// An empty file is a failure. A nil byte list never reaches here: that is a refusal, handled
    /// by the caller, not an empty write.
    private func expectSavedDecodes(_ saved: [UInt8], opened: OpenedSave, _ sample: Sample, note: String) {
        let d = opened.decoded
        #expect(!saved.isEmpty, "\(sample.name): a save wrote an empty file")
        let back = TextCodec.decode(Data(saved), as: d.encoding)
        #expect(back?.text.unicodeScalars.map(\.value) == opened.text.unicodeScalars.map(\.value),
                "\(sample.name) opened as \(d.encoding) (guessed: \(d.encodingGuessed)): saved \(saved.count) bytes do not decode back to the \(note)")
    }

    /// Nil from encode left the file untouched. That refusal fails the test when the encoding can
    /// represent the text (the issue names the encoding). A character it cannot represent may refuse.
    private func noteRepresentableRefusal(_ opened: OpenedSave, _ sample: Sample) {
        let enc = opened.decoded.encoding
        if TextCodec.canEncode(opened.text, as: enc) {
            Issue.record("\(enc): encode returned nil for text the encoding can represent (\(sample.name))")
        }
    }

    /// GUARD (astra-106): a no-edit save writes the original bytes, and those bytes decode back to the opened text.
    @Test(arguments: samples) func aSaveWithNoEditLeavesTheBytes(_ sample: Sample) throws {
        guard let opened = try openAndSave(sample.bytes, edit: nil) else { return }   // refused to open: safe
        guard let saved = opened.bytes else {
            noteRepresentableRefusal(opened, sample)   // representable nil fails; otherwise untouched
            return
        }
        let d = opened.decoded
        #expect(saved == sample.bytes,
                "\(sample.name) opened as \(d.encoding) (guessed: \(d.encodingGuessed)); saved \(saved.count) bytes vs \(sample.bytes.count); first diff at \(firstDiff(saved, sample.bytes))")
        expectSavedDecodes(saved, opened: opened, sample, note: "original text")
    }

    /// GUARD (astra-106): one ASCII edit changes that byte, and the saved bytes decode back to the edited text.
    @Test(arguments: samples) func editingOneAsciiCharChangesOnlyThatByte(_ sample: Sample) throws {
        guard let opened = try openAndSave(sample.bytes, edit: { "J" + $0.dropFirst() }) else { return }   // "Hello" -> "Jello"
        guard let saved = opened.bytes else {
            noteRepresentableRefusal(opened, sample)   // representable nil fails; otherwise untouched
            return
        }
        let d = opened.decoded
        var expected = sample.bytes
        expected[0] = UInt8(ascii: "J")
        #expect(saved == expected,
                "\(sample.name) opened as \(d.encoding) (guessed: \(d.encodingGuessed)); first diff at \(firstDiff(saved, expected))")
        expectSavedDecodes(saved, opened: opened, sample, note: "edited text")
    }

    @Test(arguments: samples) func aNonUTF8OpenIsFlaggedAsAGuessSoTheTabCanSay(_ sample: Sample) throws {
        guard let opened = try openAndSave(sample.bytes, edit: nil) else { return }
        let d = opened.decoded
        let utf = [TextEncoding.utf8, .utf8BOM, .utf16LE, .utf16BE, .utf16LENoBOM, .utf16BENoBOM]
        if !utf.contains(d.encoding) {
            #expect(d.encodingGuessed, "\(sample.name) was opened as \(d.encoding) without saying it is a guess")
        }
    }

    /// All byte values, opened as each 8-bit encoding by hand, come back byte for byte (or refuse to save).
    @Test(arguments: [TextEncoding.latin1, .windows1252, .macRoman])
    func everyByteValueRoundTripsInTheEightBitEncodings(_ enc: TextEncoding) throws {
        let bytes = [UInt8](0x20...0x7E) + [UInt8](0x80...0xFF) + [0x0A]
        try scratch { dir in
            let url = dir.appendingPathComponent("all.txt")
            try Data(bytes).write(to: url)
            let d: DecodedText
            do { (d, _) = try DocumentRead.read(url, encoding: enc) } catch DocumentRead.LoadError.notText { return }
            let out = TextCodec.encodeDocument(d.text, encoding: enc, lineEnding: d.lineEnding, lineBreaks: nil)
            #expect(out == nil || [UInt8](out!) == bytes,
                    "\(enc): bytes changed on a no-edit round trip, first diff at \(out.map { firstDiff([UInt8]($0), bytes) } ?? -1)")
        }
    }
}

// MARK: 5. Empty or placeholder content replacing a populated file

@Suite struct EditorBugPattern5PlaceholderTests {
    /// A file that isn't there (an evicted iCloud file, a path gone) is an error, never an empty document
    /// that a later save would write.
    @Test func readingAMissingFileThrowsInsteadOfGivingAnEmptyDocument() throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("evicted.txt")
            #expect(throws: DocumentRead.LoadError.self) { try DocumentRead.read(url) }
        }
    }

    /// The tab read an empty file (a sync mid-download) and the populated content arrives afterwards,
    /// by an in-place write or an atomic replace. The person typed nothing; a save, if one were issued,
    /// must not replace the populated file.
    @Test(arguments: [false, true])
    func anEmptyTabNeverOverwritesContentThatArrivedLater(atomic: Bool) throws {
        try scratch { dir in
            let url = dir.appendingPathComponent("note.txt")
            try Data().write(to: url)
            let (d, known) = try DocumentRead.read(url)
            #expect(d.text.isEmpty)
            let populated = Data("the real note, synced late\n".utf8)
            if atomic {
                let tmp = dir.appendingPathComponent(".tmp")
                try populated.write(to: tmp)
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                let h = try FileHandle(forWritingTo: url); try h.write(contentsOf: populated); try h.close()
            }
            #expect(DiskStamp.changed(known: known, current: DiskStamp.of(url)), "the arrival is a change")
            #expect(throws: (any Error).self) { try DocumentWrite.write(Data(), to: url, expecting: known) }
            #expect(try Data(contentsOf: url) == populated)
        }
    }

    /// Background then foreground with nothing typed: no save is due.
    @Test func anUntouchedTabHasNothingToWrite() {
        let format = FormatChange.Format(encoding: .utf8, lineEnding: .lf)
        let disk = DiskState(text: "hello\n", format: format, hasBOM: false)
        #expect(!DiskState.needsWrite(disk, onDisk: disk))
        // An empty buffer against a populated disk is a write: it is a deletion the person must have typed.
        let empty = DiskState(text: "", format: format, hasBOM: false)
        #expect(DiskState.needsWrite(empty, onDisk: disk))
    }
}

// MARK: 7. Duplicate document for the same file

@Suite struct EditorBugPattern7DuplicateOpenTests {
    @Test func theSameFileSpelledSeveralWaysIsOneDocument() throws {
        try scratch { dir in
            let real = dir.appendingPathComponent("a.txt")
            try Data("x".utf8).write(to: real)
            let link = dir.appendingPathComponent("link.txt")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let sub = dir.appendingPathComponent("sub")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            var reg = OpenDocumentRegistry()
            #expect(reg.register(path: real.path, window: "w1") == .registered)
            #expect(reg.register(path: link.path, window: "w2") == .openElsewhere(window: "w1"), "through a symlink")
            #expect(reg.register(path: sub.path + "/../a.txt", window: "w2") == .openElsewhere(window: "w1"), "with ..")
            #expect(reg.register(path: real.path + "/", window: "w2") == .openElsewhere(window: "w1"), "trailing slash")
            let viaPrivate = real.path.hasPrefix("/var/") ? "/private" + real.path : real.path
            #expect(reg.register(path: viaPrivate, window: "w2") == .openElsewhere(window: "w1"), "/var vs /private/var")
            // The same window opening it again is not a second document.
            #expect(reg.register(path: link.path, window: "w1") == .alreadyHere)
        }
    }

    /// Open in w1, rename it in Files, open it again from the new name: the registry still holds the old
    /// path, so the new name registers as a second document of the same file (two UIDocuments, two recovery
    /// keys, the last save wins). The registry has no way to see the file's identity.
    @Test(.disabled(if: !Findings.run, "known: opus-13 (renamed or moved while open is opened a second time)"))
    func aRenamedOpenFileOpenedAgainGoesToTheFirstWindow() throws {
        try scratch { dir in
            let old = dir.appendingPathComponent("old.txt"), new = dir.appendingPathComponent("new.txt")
            try Data("x".utf8).write(to: old)
            var reg = OpenDocumentRegistry()
            #expect(reg.register(path: old.path, window: "w1") == .registered)
            try FileManager.default.moveItem(at: old, to: new)
            #expect(reg.register(path: new.path, window: "w2") == .openElsewhere(window: "w1"),
                    "the renamed file is the same file; the registry says it is a new one")
        }
    }
}

// MARK: 8. Large file or long line

/// Ratio bounds (see Timing): the same work at one size and at 8 times it, best of 3 on this thread's CPU,
/// a 1 ms floor. Linear work gives about 8 and quadratic about 64; the bound is 3 times linear.
@Suite(.offPool) struct EditorBugPattern8LargeFileTests {
    static let scale = 8, bound = 24.0

    static func sql(bytes: Int) -> String {
        let pad = String(repeating: "abcdefghij", count: 110)
        var s = ""; s.reserveCapacity(bytes + 1400)
        var i = 0
        while s.utf8.count < bytes {
            s += "INSERT INTO events (id, user_id, payload, created_at) VALUES (\(i), \(i % 977), '\(pad)', '2026-12-05 00:00:00');\n"
            i += 1
        }
        return s
    }

    static func oneLineJSON(bytes: Int) -> String {
        var s = "[", i = 0
        s.reserveCapacity(bytes + 100)
        while s.utf8.count < bytes { s += (i == 0 ? "" : ",") + "{\"id\":\(i),\"name\":\"item \(i)\",\"tags\":[\"a\",\"b\"],\"ok\":true}"; i += 1 }
        return s + "]"
    }

    /// CPU seconds of the best of 3 runs of `work` (floor 1 ms).
    static func cpu(_ work: () -> Void) -> Double { max(0.001, Timing.best(of: 3, work).cpu) }

    static func ratio(small: () -> Void, large: () -> Void) -> Double { cpu(large) / cpu(small) }

    static func write(_ text: String, in dir: URL, name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A deliberately quadratic loop must trip the bound, or the bound proves nothing.
    @Test func theRatioBoundCatchesQuadraticWork() {
        func quad(_ n: Int) -> () -> Void {
            { var s = 0; for i in 0..<n { for j in 0..<n where (i ^ j) & 1 == 0 { s &+= j } }; if s == -1 { print(s) } }
        }
        let r = Self.ratio(small: quad(1_000), large: quad(1_000 * Self.scale))
        #expect(r > Self.bound, "quadratic work measured \(r)x; the bound \(Self.bound) would not catch it")
    }

    @Test func openingLongSQLLinesScalesLinearly() throws {
        try scratch { dir in
            let small = try Self.write(Self.sql(bytes: 1_000_000), in: dir, name: "s.sql")
            let large = try Self.write(Self.sql(bytes: 1_000_000 * Self.scale), in: dir, name: "l.sql")
            func open(_ u: URL) -> () -> Void {
                { let (d, _) = try! DocumentRead.read(u, shareBytes: true, forOpen: true)
                  let idx = LineIndex(d.text as NSString); _ = LargeDocument.setupDecision(for: idx) }
            }
            let r = Self.ratio(small: open(small), large: open(large))
            #expect(r <= Self.bound, "open+index of 8x the SQL took \(r)x")
        }
    }

    @Test func aFiftyMegabyteSQLFileOpensIntoLargeModeWithinAWideGuard() throws {
        try scratch { dir in
            let url = try Self.write(Self.sql(bytes: 50_000_000), in: dir, name: "big.sql")
            let t0 = Timing.now()
            let (d, _) = try DocumentRead.read(url, shareBytes: true, forOpen: true)
            let idx = LineIndex(d.text as NSString)
            let decision = LargeDocument.setupDecision(for: idx)
            #expect(Timing.now() - t0 < 60, "50 MB open blew the 60 s guard")
            #expect(decision.reason == .size)
            #expect(idx.longestLine > 1000)
        }
    }

    @Test func aLongSingleLineOpensChunksAndColoursInLinearOrFlatTime() throws {
        try scratch { dir in
            let small = Self.oneLineJSON(bytes: 600_000), large = Self.oneLineJSON(bytes: 600_000 * Self.scale)
            let su = try Self.write(small, in: dir, name: "s.json"), lu = try Self.write(large, in: dir, name: "l.json")
            func open(_ u: URL) -> () -> Void {
                { let (d, _) = try! DocumentRead.read(u, shareBytes: true, forOpen: true)
                  let ns = d.text as NSString
                  let idx = LineIndex(ns); _ = LargeDocument.setupDecision(for: idx)
                  _ = LargeDocument.chunks(of: NSRange(location: 0, length: ns.length), in: ns, limit: LargeDocument.chunkLength) }
            }
            #expect(Self.ratio(small: open(su), large: open(lu)) <= Self.bound, "open+chunks of the 8x longer JSON line")
            // Colouring a viewport of the long line looks at most 20,000 characters: flat in the line length.
            func colour(_ text: String) -> () -> Void {
                let ns = text as NSString; let idx = LineIndex(ns)
                return { let e = HighlightEngine(language: .json); _ = e.tokens(forLines: 0..<1, in: ns, index: idx) }
            }
            let r = Self.ratio(small: colour(small), large: colour(large))
            #expect(r < 6, "colouring the first line of an 8x longer JSON line took \(r)x (should be flat)")
        }
    }

    /// Typing in a long line must scan only the typed text, not the document. This was a timing ratio
    /// (8x line vs 1x, bound 8) until it was found blind: typing measured 3.87-4.66 and a deliberate
    /// full rescan per keystroke 7.57-7.83, both under 8, and it flaked at 8.02 on CI. It now reads the
    /// index's own per-instance count of characters handed to its newline scanners (debug builds), which
    /// is deterministic. It covers scanning only: shifting the later line starts (`shift`, O(lines)) is
    /// separate work this counter does not see.
    @Test func typingOneCharacterInALongLineDoesNotRescanTheDocument() {
        #if DEBUG
        let normal = String(repeating: "let value = compute(index) + offset;\n", count: 20_000)   // 20,000 lines of 37
        let longLine = String(repeating: "0123456789", count: 20_000)                                // 200,000 characters
        let ns = NSMutableString(string: normal + longLine + "\n" + normal)
        var idx = LineIndex(ns)
        let docLength = ns.length
        let before = idx.scannedCharacters
        #expect(before == docLength, "the initial index scans the whole text once")
        let at = normal.utf16.count + 100
        ns.insert("x", at: at)
        _ = idx.replace(NSRange(location: at, length: 0), newLength: 1, in: ns)
        let scanned = idx.scannedCharacters - before
        let bound = longLine.utf16.count + 1 + 64            // the edited line plus a small constant
        #expect(scanned <= bound, "typing one character scanned \(scanned) characters; bound \(bound), document \(docLength)")
        #expect(docLength > 3 * bound, "the document must dwarf the bound or the test proves nothing")
        #endif
    }

    @Test func findOverALongLineScalesLinearly() throws {
        let small = Self.oneLineJSON(bytes: 600_000), large = Self.oneLineJSON(bytes: 600_000 * Self.scale)
        func find(_ t: String, _ pattern: String, regex: Bool) -> () -> Void {
            let re = try! FindEngine.regex(pattern, FindOptions(regex: regex))
            return { _ = try! FindEngine.boundedMatches(re, in: t, timeLimit: 60, maxMatches: .max) }
        }
        for (pattern, regex) in [("\"name\"", false), ("item \\d+\"", true)] {
            let r = Self.ratio(small: find(small, pattern, regex: regex), large: find(large, pattern, regex: regex))
            #expect(r <= Self.bound, "find \(pattern) over 8x the text took \(r)x")
        }
    }

    /// Replace All with many matches: the count scales 8x, the time should too (72-76x while each replacement was
    /// spliced into the whole span).
    @Test func replaceAllWithManyMatchesScalesLinearly() {
        func replace(_ n: Int) -> () -> Void {
            let t = String(repeating: "{\"id\":1,\"ok\":true},", count: n)
            return {
                let (out, count) = try! FindEngine.replaceAll(in: t, pattern: "ok", with: "done", options: FindOptions())
                precondition(count == n && out.utf8.count > t.utf8.count)
            }
        }
        let r = Self.ratio(small: replace(5_000), large: replace(5_000 * Self.scale))
        #expect(r <= Self.bound, "Replace All of 8x the matches took \(r)x (quadratic?)")
    }

    /// The edit the find bar applies, and `replaceAll`, against the old way: each match replaced in place, last first.
    @Test func replaceAllGivesTheTextThatReplacingInPlaceGives() throws {
        let bits = ["ok", "a", "\n", "\u{1F469}\u{200D}\u{1F680}", "e\u{301}", "\u{5E9}", "okok", " ", "\u{1F1FA}\u{1F1F8}"]
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        for round in 0..<300 {
            let text = (0..<(1 + next(40))).map { _ in bits[next(bits.count)] }.joined()
            let ns = text as NSString
            let pattern = ["ok", "(o)(k)", "^", "$", "k?", "\u{1F680}", "o|\\n"][round % 7], template = ["", "done", "$0$0", "\u{1F989}\n", "x"][round % 5]
            let options = FindOptions(regex: true)
            let re = try FindEngine.regex(pattern, options)
            let found = FindEngine.matches(re, in: ns)
            let reps = found.map { FindEngine.replacement(for: $0, in: ns, template: template, regex: re, options: options) }
            let old = NSMutableString(string: text)
            for (m, r) in zip(found, reps).reversed() { old.replaceCharacters(in: m.range, with: r) }
            #expect(try FindEngine.replaceAll(in: text, pattern: pattern, with: template, options: options).0.utf16.elementsEqual((old as String).utf16), "\(pattern) \(template) \(text)")
            guard !found.isEmpty else { continue }
            let edit = LineBreaks.replaceAllEdit(in: ns, matches: found.map(\.range), replacements: reps, breaks: nil)
            #expect(ns.replacingCharacters(in: edit.span, with: edit.text).utf16.elementsEqual((old as String).utf16), "\(pattern) \(template) \(text)")
        }
    }

    @Test func replaceAllOfOneHundredThousandMatchesInALargeFileFinishesInAWideGuard() {
        let n = 100_000
        let text = String(repeating: "x", count: 20_000_000) + String(repeating: "{\"id\":1,\"ok\":true},", count: n)
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            box.count = (try? FindEngine.replaceAll(in: text, pattern: "ok", with: "done", options: FindOptions()))?.1
            done.signal()
        }
        let t0 = Timing.now()
        let finished = done.wait(timeout: .now() + 60) == .success
        #expect(finished, "100,000 replacements in a 20 MB line did not finish in 60 s")
        if finished { print("replaceAll 100k matches / 20 MB took \(Timing.now() - t0) s") }
        if finished { #expect(box.count == n) }
    }

    @Test func cancelStopsASearchOverAHugeLinePromptly() throws {
        let text = Self.oneLineJSON(bytes: 16_000_000)
        let re = try FindEngine.regex("(\\w+\\s*)+zzz", FindOptions(regex: true))       // no match anywhere, slow
        let flag = ManagedFlag()
        Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.2); flag.set() }
        let t0 = Timing.now()
        #expect(throws: FindEngine.FindError.cancelled) {
            try FindEngine.boundedMatches(re, in: text, timeLimit: 60, isCancelled: { flag.value })
        }
        #expect(Timing.now() - t0 < 5, "cancel took \(Timing.now() - t0) s")
    }
}

final class ResultBox: @unchecked Sendable { var count: Int? }

final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    func set() { lock.lock(); v = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
}
