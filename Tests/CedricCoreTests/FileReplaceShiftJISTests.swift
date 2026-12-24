import Foundation
import Testing
@testable import CedricCore

@Suite struct FileReplaceShiftJISTests {
    private func makePlan(_ data: Data, _ query: ReplaceQuery) throws -> ReplacePlan {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.resolvingSymlinksInPath()
        let file = root.appendingPathComponent("sample.txt")
        try data.write(to: file)
        let candidate = FileReplace.Candidate(url: file, relativePath: file.lastPathComponent, searchStamp: DiskStamp.of(file))
        let plan = try FileReplace.plan(query, root: root, candidates: [candidate])
        #expect(try Data(contentsOf: file) == data)
        return plan
    }

    @Test("FIX - Skip a backslash that could be a Shift-JIS trail byte")
    func fixBackslashTrailByte() throws {
        let data = Data([0x82, 0xA0, 0x82, 0xA2, 0x95, 0x5C, 0x0A])
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }

    @Test("FIX - Skip a possible Shift-JIS trail byte within a longer line")
    func fixBackslashWithinLine() throws {
        let data = Data([0x82, 0xA0, 0x82, 0xA2, 0x95, 0x5C, 0x20, 0x66, 0x6F, 0x6F, 0x0A])
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }

    @Test("GUARD - Allow an ASCII word after a space in Latin-1")
    func guardLatin1Word() throws {
        let data = try #require("naïve foo\n".data(using: .isoLatin1))
        let plan = try makePlan(data, ReplaceQuery(query: "foo", template: "bar"))
        #expect(plan.files.count == 1)
    }

    @Test("GUARD - Allow backslashes in an ASCII path")
    func guardASCIIPath() throws {
        let plan = try makePlan(Data("path\\to\\file\n".utf8), ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.count == 1)
    }

    @Test("GUARD - Allow a backslash after Japanese text in UTF-8")
    func guardUTF8Backslash() throws {
        let plan = try makePlan(Data("日本\\語\n".utf8), ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.count == 1)
    }

    @Test("FIX - Skip a regex match that starts on the lead byte")
    func fixRegexMatchStartingOnTheLeadByte() throws {
        let data = Data([0x82, 0xA0, 0x82, 0xA2, 0x95, 0x5C, 0x0A])
        let plan = try makePlan(data, ReplaceQuery(query: ".\\\\", template: "/", regex: true))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }

    @Test("GUARD - Allow an edit that leaves the trail byte as it is")
    func guardUnchangedTrailByte() throws {
        let data = Data([0x82, 0xA0, 0x82, 0xA2, 0x95, 0x5C, 0x70, 0x0A])
        let plan = try makePlan(data, ReplaceQuery(query: "\\p", template: "\\q"))
        #expect(plan.files.count == 1)
    }

    @Test("FIX - Allow an edit right after a Western accented letter")
    func fixAccentedLetterNoEvidence() throws {
        let data = try #require("Café crème, Müller wohnt in Zürich\n".data(using: .windowsCP1252))
        #expect(try makePlan(data, ReplaceQuery(query: "ller", template: "ndchen")).files.count == 1)
        #expect(try makePlan(data, ReplaceQuery(query: "me,", template: "mes,")).files.count == 1)
    }

    @Test("GUARD - Refuse a real Shift-JIS file with kana and kanji guessed as Western")
    func guardRealShiftJISRefused() throws {
        let data = try #require("ひらがなと漢字、表\n".data(using: .shiftJIS))
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }

    @Test("FIX - Allow a letter right after a cp1252 smart quote")
    func fixSmartQuoteAllowed() throws {
        let data = try #require("He said \u{201C}hello\u{201D} to Bob\n".data(using: .windowsCP1252))
        #expect(try makePlan(data, ReplaceQuery(query: "hello", template: "yo")).files.count == 1)
    }

    /// astra-686-l1 is gone with the new rule: "Cafés\n" still decodes as Shift-JIS with a kanji (E9 73), but a kanji
    /// is no evidence, so the edit is allowed and the bytes stay cp1252.
    @Test("GUARD - A short cp1252 file that is also valid Shift-JIS with a kanji is not refused")
    func guardShortAmbiguousFileNotRefused() throws {
        let data = try #require("Cafés\n".data(using: .windowsCP1252))
        let sjis = try #require(String(data: data, encoding: .shiftJIS))
        #expect(sjis.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })
        try expectLatin1Edit("Cafés\n", find: "s", replace: "z", encoding: .windowsCP1252)
    }

    /// KNOWN LIMIT (astra-686 rework): half-width katakana (U+FF61-FF9F) is no Shift-JIS evidence any more. Latin-1
    /// capitals Ä Ö Ü ß (0xC4 0xD6 0xDC 0xDF) are half-width katakana bytes, so counting them over-refuses German text.
    /// A file whose only kana is half-width therefore gets no refusal, and its trail byte (0x5C after 0x81) is rewritten.
    @Test("GUARD - KNOWN LIMIT: a Shift-JIS file whose only kana is half-width katakana is not refused")
    func KNOWN_LIMIT_halfWidthKatakanaOnlyNotRefused_GUARD() throws {
        let data = Data([0x81, 0x5C, 0xB1, 0x0A])
        let sjis = try #require(String(data: data, encoding: .shiftJIS))
        #expect(sjis.unicodeScalars.contains { (0xFF61...0xFF9F).contains($0.value) })
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.count == 1)
        #expect(plan.skipped.isEmpty)
    }

    /// KNOWN LIMIT (astra-686 rework): kanji alone is no evidence either (Latin-1 ä ö ü plus a letter form kanji pairs).
    /// 表 is 0x95 0x5C; with no kana in the file the backslash is rewritten.
    @Test("GUARD - KNOWN LIMIT: a Shift-JIS file with kanji and no kana is not refused")
    func KNOWN_LIMIT_kanjiOnlyNotRefused_GUARD() throws {
        let data = try #require("漢字表現\n".data(using: .shiftJIS))
        let sjis = try #require(String(data: data, encoding: .shiftJIS))
        #expect(!sjis.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) })
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.count == 1)
        #expect(plan.skipped.isEmpty)
    }

    /// KNOWN LIMIT (astra-686 rework): the bar is two full-width kana scalars, so one is not enough.
    @Test("GUARD - KNOWN LIMIT: a Shift-JIS file with a single kana is not refused")
    func KNOWN_LIMIT_singleKanaNotRefused_GUARD() throws {
        let data = try #require("漢字あ表\n".data(using: .shiftJIS))
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.count == 1)
        #expect(plan.skipped.isEmpty)
    }

    @Test("GUARD - Refuse real Shift-JIS prose with hiragana and kanji guessed as Western")
    func guardShiftJISProseRefused() throws {
        let data = try #require("これは日本語のテキストです。漢字とひらがな。\n".data(using: .shiftJIS))
        let plan = try makePlan(data, ReplaceQuery(query: "X", template: "Y"))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }

    /// Plan, apply and return the bytes now on disk (nil when the plan is empty).
    private func edited(_ data: Data, _ query: ReplaceQuery) throws -> Data? {
        let root = tempDir().resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample.txt")
        try data.write(to: file)
        let candidate = FileReplace.Candidate(url: file, relativePath: "sample.txt", searchStamp: DiskStamp.of(file))
        let plan = try FileReplace.plan(query, root: root, candidates: [candidate])
        guard !plan.files.isEmpty else { return nil }
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let report = FileReplace.apply(plan.files, query: query, root: root, store: store)
        #expect(report.written.count == 1)
        return try Data(contentsOf: file)
    }

    private func expectLatin1Edit(_ text: String, find: String, replace: String, encoding: String.Encoding = .isoLatin1) throws {
        let data = try #require(text.data(using: encoding))
        let result = try edited(data, ReplaceQuery(query: find, template: replace))
        let expected = try #require(text.replacingOccurrences(of: find, with: replace).data(using: encoding))
        #expect(result == expected, "refused or written wrongly: \(text)")
    }

    // astra-686 rework: ordinary Latin-1 European prose must stay editable. Each paragraph is 2+ sentences.
    @Test("GUARD - German mixed-case Latin-1 paragraph is not refused")
    func guardGermanMixedCaseLatin1() throws {
        try expectLatin1Edit("\u{DC}ber die Br\u{FC}cke gehen wir sch\u{F6}n zusammen, Stra\u{DF}e f\u{FC}r Stra\u{DF}e. Die M\u{E4}dchen h\u{F6}ren m\u{FC}de zu.\n",
                             find: "Br\u{FC}cke", replace: "Bruecke")
        try expectLatin1Edit("\u{DC}ber die Br\u{FC}cke gehen wir sch\u{F6}n zusammen, Stra\u{DF}e f\u{FC}r Stra\u{DF}e. Die M\u{E4}dchen h\u{F6}ren m\u{FC}de zu.\n",
                             find: "M\u{E4}dchen", replace: "Maedchen")
    }

    /// RED on the pre-rework rule: every high byte here is a Shift-JIS lead byte (0xE4 0xE9 0xE8 0xEA) followed by a
    /// letter, or a half-width katakana capital (0xC4), so the WHOLE paragraph decodes as Shift-JIS with kanji.
    /// (The German, Spanish and Portuguese paragraphs above fail to decode: 0xF1 0xF3 0xF5 0xF6 0xFA 0xFC pairs are invalid.)
    @Test("FIX - German paragraph with only ä and Ä, and a French paragraph, are not refused")
    func fixWholeFileDecodingLatin1NotRefused() throws {
        let german = "Die M\u{E4}dchen tr\u{E4}umen von K\u{E4}se und \u{C4}pfeln. Sp\u{E4}ter w\u{E4}ren B\u{E4}ume und M\u{E4}rchen schon da.\n"
        try expectLatin1Edit(german, find: "M\u{E4}dchen", replace: "Maedchen")
        try expectLatin1Edit(german, find: "K\u{E4}se", replace: "Kaese")
        let french = "Les \u{E9}l\u{E8}ves \u{E9}tudient pr\u{E8}s de l'\u{E9}cole, apr\u{E8}s \u{EA}tre arriv\u{E9}s.\n"
        try expectLatin1Edit(french, find: "\u{E9}l\u{E8}ves", replace: "eleves")
        try expectLatin1Edit(french, find: "\u{E9}cole", replace: "ecole")
    }

    @Test("GUARD - German uppercase Latin-1 paragraph is not refused")
    func guardGermanUppercaseLatin1() throws {
        let text = "GR\u{DC}\u{DF}E AUS K\u{D6}LN, \u{C4}RGER \u{DC}BER STRA\u{DF}E. NOCH \u{C4}RGER IN K\u{D6}LN.\n"
        try expectLatin1Edit(text, find: "K\u{D6}LN", replace: "KOELN")
        try expectLatin1Edit(text, find: "NOCH", replace: "SEHR")
    }

    @Test("GUARD - Spanish Latin-1 paragraph is not refused")
    func guardSpanishLatin1() throws {
        let text = "\u{BF}Qu\u{E9} pas\u{F3} ayer? \u{A1}Ma\u{F1}ana vendr\u{E1} Jos\u{E9}, tambi\u{E9}n \u{E9}l y Mar\u{ED}a! El ni\u{F1}o dijo que \u{FA}nicamente ten\u{ED}a sue\u{F1}o.\n"
        try expectLatin1Edit(text, find: "Ma\u{F1}ana", replace: "Manana")
        try expectLatin1Edit(text, find: "\u{FA}nicamente", replace: "solamente")
    }

    @Test("GUARD - Portuguese Latin-1 paragraph is not refused")
    func guardPortugueseLatin1() throws {
        let text = "A informa\u{E7}\u{E3}o n\u{E3}o \u{E9} uma quest\u{E3}o de opini\u{E3}o. Cora\u{E7}\u{E3}o, a\u{E7}\u{F5}es e esta\u{E7}\u{F5}es; voc\u{EA} j\u{E1} viu?\n"
        try expectLatin1Edit(text, find: "a\u{E7}\u{F5}es", replace: "acoes")
        try expectLatin1Edit(text, find: "voc\u{EA}", replace: "tu")
    }

    /// Row astra-686-l2: a real Shift-JIS file (kana and kanji) with ONE invalid byte (0xFF) used to have no
    /// whole-file evidence, so its trail byte (表 = 95 5C) was rewritten (95 2F). hasShiftJISEvidence now also
    /// accepts a file that decodes as Shift-JIS except for few invalid sequences (see its doc comment).
    @Test("FIX - Refuse a real Shift-JIS file with one invalid byte guessed as Western (astra-686-l2)")
    func fixSjisFileWithOneInvalidByteRefused() throws {
        let data = try #require("あい漢表".data(using: .shiftJIS)) + Data([0xFF, 0x0A])
        #expect(String(data: data, encoding: .shiftJIS) == nil)
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }

    /// GUARD (astra-686-l2): a Western file with a high byte and no kana/CJK in any reading is NOT refused, and the
    /// edit touches the accent's neighbour (0xEF 'v'), the exact shape the pair check looks at.
    @Test("GUARD - A Latin-1 file with a few high bytes and no kana or CJK is not refused (astra-686-l2)")
    func guardLatin1FewHighBytesNotRefused() throws {
        let data = try #require("na\u{EF}ve\nsecond na\u{EF}ve line\n".data(using: .isoLatin1))
        #expect(String(data: data, encoding: .shiftJIS) == nil)
        let plan = try makePlan(data, ReplaceQuery(query: "ve", template: "f"))
        #expect(plan.files.count == 1)
        #expect(plan.skipped.isEmpty)
    }

    /// GUARD (astra-686-l2): a Latin-1 line where one accent does pair into a Shift-JIS character and another
    /// does not (2 invalid sequences, 1 valid) is not Shift-JIS evidence: invalid must stay a small minority.
    @Test("GUARD - A Latin-1 file whose accents mostly fail to pair is not refused (astra-686-l2)")
    func guardLatin1MixedAccentsNotRefused() throws {
        let data = try #require("na\u{EF}ve r\u{E9}sum\u{E9}\n".data(using: .isoLatin1))
        #expect(String(data: data, encoding: .shiftJIS) == nil)
        let plan = try makePlan(data, ReplaceQuery(query: "ve", template: "f"))
        #expect(plan.files.count == 1)
        #expect(plan.skipped.isEmpty)
    }

    /// GUARD (astra-686-l2): the tolerance is bounded (invalid sequences <= max(1, 1% of the bytes)): a Shift-JIS
    /// file with three invalid bytes in under 100 bytes is past it and gets no evidence, as before.
    @Test("GUARD - KNOWN LIMIT: a Shift-JIS file with more invalid bytes than the bound is not refused (astra-686-l2)")
    func KNOWN_LIMIT_sjisFileWithManyInvalidBytesNotRefused_GUARD() throws {
        let data = try #require("あい漢表".data(using: .shiftJIS)) + Data([0xFF, 0xFF, 0xFF, 0x0A])
        #expect(String(data: data, encoding: .shiftJIS) == nil)
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.count == 1)
        #expect(plan.skipped.isEmpty)
    }

    // Grok review findings (r3): evidence checked directly, so a test cannot pass through another refusal path
    // (a Shift-JIS file with well-formed UTF-8 pairs inside it is refused by the UTF-8 check regardless of evidence).
    @Test("GUARD - hasShiftJISEvidence needs two full-width kana")
    func guardEvidenceFunctionDirect() throws {
        func sjis(_ s: String) throws -> Data { try #require(s.data(using: .shiftJIS)) }
        #expect(FileReplace.hasShiftJISEvidence(try sjis("これは日本語のテキストです。漢字とひらがな。\n")))
        #expect(FileReplace.hasShiftJISEvidence(try sjis("あい\n")))
        #expect(!FileReplace.hasShiftJISEvidence(try sjis("あ\n")))
        #expect(!FileReplace.hasShiftJISEvidence(try sjis("漢字表現\n")))
        #expect(!FileReplace.hasShiftJISEvidence(Data([0x81, 0x5C, 0xB1, 0x0A])))
        // Capital umlauts and sharp s decode as half-width katakana, a whole-file Shift-JIS decode with no full-width kana.
        let upper = try #require("GR\u{DC}\u{DF}E AUS K\u{D6}LN, \u{C4}RGER \u{DC}BER STRA\u{DF}E.\n".data(using: .isoLatin1))
        #expect(String(data: upper, encoding: .shiftJIS) != nil)
        #expect(!FileReplace.hasShiftJISEvidence(upper))
        let german = try #require("Die M\u{E4}dchen tr\u{E4}umen von K\u{E4}se. Sp\u{E4}ter w\u{E4}ren B\u{E4}ume da.\n".data(using: .isoLatin1))
        #expect(String(data: german, encoding: .shiftJIS) != nil)
        #expect(!FileReplace.hasShiftJISEvidence(german))
    }

    /// A damaged lead byte followed by a byte that can never be a trail (0xFF) is ONE invalid sequence, not two:
    /// the scan used to charge the lead and then the 0xFF, which blew the bound of 1 on a short file.
    @Test("FIX - A Shift-JIS file whose damaged pair is a lead plus 0xFF still counts as one invalid sequence")
    func fixDamagedPairIsOneInvalidSequence() throws {
        let data = try #require("あい漢".data(using: .shiftJIS)) + Data([0x88, 0xFF]) + (try #require("表\n".data(using: .shiftJIS)))
        #expect(String(data: data, encoding: .shiftJIS) == nil)
        #expect(FileReplace.hasShiftJISEvidence(data))
        let plan = try makePlan(data, ReplaceQuery(query: "\\", template: "/"))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }

    /// cp1252 florin (0x83) plus a letter reads as katakana (0x8378 = ム). Two of them and a stray euro sign (0x80,
    /// invalid in Shift-JIS) are 2 valid units against 1 invalid: below the 3:1 ratio, so no evidence. This is why
    /// the ratio stays (Grok review r3, finding 1).
    @Test("GUARD - A cp1252 file with two florin-letter pairs and a euro sign is not refused")
    func guardFlorinPairsWithInvalidByteNotRefused() throws {
        let text = "f\u{192}x and g\u{192}y cost \u{20AC}5\n"
        let data = try #require(text.data(using: .windowsCP1252))
        #expect(String(data: data, encoding: .shiftJIS) == nil)
        #expect(!FileReplace.hasShiftJISEvidence(data))
        try expectLatin1Edit(text, find: "\u{192}x", replace: "F", encoding: .windowsCP1252)
    }

    /// KNOWN LIMIT: with no invalid byte at all, the same florin pairs decode as Shift-JIS katakana, two of them are
    /// evidence, and the edit is refused (Grok review r3, finding 1). Rare in practice: florin is almost never typed.
    @Test("GUARD - KNOWN LIMIT: a cp1252 file of two florin-letter pairs and nothing else invalid is refused")
    func KNOWN_LIMIT_florinPairsRefused_GUARD() throws {
        let data = try #require("f\u{192}x and g\u{192}y\n".data(using: .windowsCP1252))
        #expect(FileReplace.hasShiftJISEvidence(data))
        let plan = try makePlan(data, ReplaceQuery(query: "x", template: "z"))
        #expect(plan.files.isEmpty)
        #expect(plan.skipped.map(\.reason.rawValue) == ["encodingUncertain"])
    }
}
