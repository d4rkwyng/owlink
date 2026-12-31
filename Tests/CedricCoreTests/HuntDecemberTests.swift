import Foundation
import Testing
@testable import CedricCore

/// Found in the 0.8.0 review of 2026-12-30 (hunt30-17 to hunt30-29).
@Suite struct HuntDecemberTests {
    // MARK: Email

    @Test func anEmailsOwnTextShowsWhenItHasAName() {
        let head = "From: a@b.c\nTo: c@d.e\nSubject: Hi\nMIME-Version: 1.0\n"
        #expect(EmailPreviewTests.page(head + "Content-Type: text/plain; charset=utf-8; name=\"message.txt\"\n\nHello there").contains("Hello there"))
        // GUARD: one marked as an attachment is only listed.
        let listed = EmailPreviewTests.page(EmailPreviewTests.mail("Content-Type: multipart/mixed; boundary=b",
            "--b\nContent-Type: text/plain\n\nHello\n--b\nContent-Type: text/plain; name=\"notes.txt\"\nContent-Disposition: attachment\n\nSecret words\n--b--"))
        #expect(listed.contains("Hello") && listed.contains("notes.txt") && !listed.contains("Secret words"))
    }

    @Test func anEncodedAttachedEmailOpensInPlace() {
        let inner = "From: c@d.e\r\nSubject: Inner\r\n\r\nInner words"
        func page(_ transfer: String, _ body: String) -> String {
            EmailPreviewTests.page(EmailPreviewTests.mail("Content-Type: multipart/mixed; boundary=b",
                "--b\nContent-Type: message/rfc822\nContent-Transfer-Encoding: \(transfer)\n\n\(body)\n--b--"))
        }
        #expect(page("base64", Data(inner.utf8).base64EncodedString()).contains("Inner words"))
        #expect(page("quoted-printable", inner.replacingOccurrences(of: "words", with: "w=6Frds")).contains("Inner words"))
        // Encoded over and over: it stops at the depth limit.
        var m = inner
        for _ in 0..<20 { m = "Subject: x\r\nContent-Type: message/rfc822\r\nContent-Transfer-Encoding: base64\r\n\r\n" + Data(m.utf8).base64EncodedString() }
        #expect(!EmailPreviewTests.page("From: a@b.c\r\n" + m).contains("Inner words"))
    }

    // MARK: Calendar

    @Test func anEndAtMidnightIsOnItsOwnDay() {
        let p = CardPreviewTests.page(CardPreviewTests.event("DTSTART:20270105T210000\nDTEND:20270107T000000"))
        #expect(p.contains("Jan 7, 12:00") && !p.contains("Jan 6, 12:00"))
        let year = CardPreviewTests.page(CardPreviewTests.event("DTSTART:20261230T210000\nDTEND:20270101T000000"))
        #expect(year.contains("2026") && year.contains("Jan 1, 2027"), "over a new year both ends say their year")
        let one = CardPreviewTests.page(CardPreviewTests.event("DTSTART:20270105T210000\nDTEND:20270106T000000"))
        #expect(!one.contains("Jan 6"), "GUARD: one evening is one day")
    }

    @Test func aRepeatEndsBeforeALaterTimeOnItsLastDay() {
        #expect(CardPreviewTests.rule("FREQ=DAILY;UNTIL=20270107T080000") == ["2027-01-05", "2027-01-06"])
        #expect(CardPreviewTests.rule("FREQ=DAILY;UNTIL=20270107T090000") == ["2027-01-05", "2027-01-06", "2027-01-07"])
        #expect(CardPreviewTests.rule("FREQ=DAILY;UNTIL=20270107") == ["2027-01-05", "2027-01-06", "2027-01-07"])
    }

    // MARK: Check Script for Risks

    @Test func aCommentThatEndsInAContinuationHidesNothing() {
        func lines(_ s: String, _ l: Language = .shell) -> [Int] { ScriptSafety.scan(s, language: l).filter { $0.category == .broadDelete }.map(\.line) }
        #expect(lines("# note \\\nrm -rf /\n") == [2])
        #expect(lines("echo a \\\n# note \\\nrm -rf /\n") == [3], "a comment inside a continued command")
        #expect(!lines("ls # note \\\nrm -rf /\n").isEmpty, "a comment after a command")
        #expect(lines("rm \\\n-rf \\\n/\n") == [1], "GUARD: a continued command is one")
        #expect(lines("# rm -rf /\n").isEmpty && lines("# a\n# rm -rf / \\\n# b\n").isEmpty, "GUARD: comments aren't commands")
        #expect(!ScriptSafety.scan("# note `\nRemove-Item -Recurse -Force C:\\\n", language: .powershell).isEmpty)
    }

    // MARK: Zip

    @Test func anEndRecordInsideACommentIsNotTheZips() throws {
        var c = MiniZip.build([MiniZip.part("a.txt", "hello")])
        #expect(try ZipArchive(data: c + Data(repeating: 0, count: 9)).entries.map(\.name) == ["a.txt"], "GUARD: bytes after the zip")
        c[c.count - 2] = 40
        c.append(contentsOf: [0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 36))
        #expect(try ZipArchive(data: c).entries.map(\.name) == ["a.txt"])
    }

    // MARK: The edit card

    private func edit(_ find: String, _ replace: String, _ text: String) throws -> OwlEditProposal {
        try OwlEditProposal.anchored(find: find, replace: replace, in: OwlDocumentSnapshot(text: text, generation: 1)).get()
    }

    @Test func theCardShowsAnAddedLineBreak() throws {
        let p = try edit("# Notes", "# Notes\n", "# Notes\nSeeds\n")
        #expect(p.unifiedText == "  # Notes\n+ ")
        let q = try edit("two\nthree\n", "two\nTHREE\n", "one\ntwo\nthree\n")
        #expect(q.unifiedText == "  two\n- three\n+ THREE", "GUARD: no row for a break both have")
    }

    @Test func theCardShowsALetterStoredAnotherWay() throws {
        let p = try edit("caf\u{E9}\nhello", "cafe\u{301}\nHELLO", "caf\u{E9}\nhello\n")
        #expect(p.diffLines.filter { $0.kind == .removed }.count == 2 && p.diffLines.filter { $0.kind == .added }.count == 2)
    }

    // MARK: Limits

    @Test func aModelsPointsAreLimitedTogether() throws {
        let points = (0..<200).map { "<vertex x=\"\($0 % 7)\" y=\"\($0 % 5)\" z=\"\($0 % 3)\"/>" }.joined()
        let object = "<object id=\"1\" type=\"model\"><mesh><vertices>\(points)</vertices><triangles><triangle v1=\"0\" v2=\"1\" v3=\"2\"/></triangles></mesh></object>"
        func load(_ copies: Int) throws -> ModelMesh {
            try ModelViewTests.read(ModelViewTests.threeMF(object, build: String(repeating: "<item objectid=\"1\"/>", count: copies)))
        }
        _ = try load(10)
        #expect(throws: ModelError.self) { _ = try load(100) }
    }

    @Test func aPreviewFileIsJudgedByWhatWasOpened() throws {
        let fm = FileManager.default
        let top = fm.temporaryDirectory.appendingPathComponent("cedric-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: top) }
        let root = top.appendingPathComponent("doc", isDirectory: true), beside = top.appendingPathComponent("doc2", isDirectory: true)
        for d in [root, beside] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let inside = root.appendingPathComponent("a.png"), outside = beside.appendingPathComponent("b.png")
        try Data("in".utf8).write(to: inside)
        try Data("out".utf8).write(to: outside)
        let link = root.appendingPathComponent("c.png"), good = root.appendingPathComponent("d.png"), text = root.appendingPathComponent("e.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        try fm.createSymbolicLink(at: good, withDestinationURL: inside)
        try Data("t".utf8).write(to: text)
        for script in [false, true] {
            #expect(PreviewRead.data(opening: inside, inside: root, scriptOn: script) == Data("in".utf8))
            #expect(PreviewRead.data(opening: good, inside: root, scriptOn: script) == Data("in".utf8))
            #expect(PreviewRead.data(opening: link, inside: root, scriptOn: script) == nil)
            #expect(PreviewRead.data(opening: outside, inside: root, scriptOn: script) == nil)
            #expect(PreviewRead.data(opening: root, inside: top, scriptOn: script) == nil, "a folder")
        }
        #expect(PreviewRead.data(opening: text, inside: root, scriptOn: false) == Data("t".utf8))
        #expect(PreviewRead.data(opening: text, inside: root, scriptOn: true) == nil)
    }
}
