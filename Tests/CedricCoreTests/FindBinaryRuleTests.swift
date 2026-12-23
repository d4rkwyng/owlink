import Foundation
import Testing
@testable import CedricCore

@Suite struct FindBinaryRuleTests {
    private var controls: Data {
        Data("record \u{1}\u{2}\u{3}\u{4}\u{5}\u{6} needle\n".utf8)
    }

    private func folder() throws -> URL {
        let root = tempDir()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    private func search(_ root: URL) throws -> ([FileSearchResult], FileSearchSummary) {
        var hits: [FileSearchResult] = []
        let summary = try FileSearch(.init(root: root, query: "needle")).run { hits.append($0) }
        return (hits, summary)
    }

    private func compare(_ data: Data) throws -> ([FileSearchResult], FileSearchSummary, ReplacePlan) {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("sample.txt")
        try data.write(to: url)
        let (hits, summary) = try search(root)
        // Give Replace the candidate even when Find skipped it.
        let candidate = FileReplace.Candidate(url: url, relativePath: url.lastPathComponent, searchStamp: nil)
        let plan = try FileReplace.plan(.init(query: "needle", template: "thread"), root: root, candidates: [candidate])
        return (hits, summary, plan)
    }

    @Test("FIX - Find skips a control-byte file with no NUL")
    func fixControlBytes() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(TextCodec.looksBinary(controls))
        #expect(FileSearch.looksBinary(controls) == false)
        try controls.write(to: root.appendingPathComponent("records.txt"))

        let (hits, summary) = try search(root)
        #expect(hits.isEmpty)
        #expect(summary.skippedBinary == 1)
        #expect(summary.filesSearched == 0)
        #expect(summary.skippedFiles.map(\.relativePath) == ["records.txt"])
        #expect(summary.skippedFiles.map(\.reason) == [.binary])

        try Data("needle\n".utf8).write(to: root.appendingPathComponent("text.txt"))
        let (mixedHits, mixedSummary) = try search(root)
        #expect(mixedHits.map(\.relativePath) == ["text.txt"])
        #expect(mixedSummary.skippedBinary == 1)
        #expect(mixedSummary.filesSearched == 1)
    }

    @Test("FIX - Find and Replace agree on the skip decision")
    func fixBinaryAgreement() throws {
        let le = try #require(TextCodec.encode("needle", encoding: .utf16LE, lineEnding: .lf))
        let be = try #require(TextCodec.encode("needle", encoding: .utf16BE, lineEnding: .lf))
        let samples: [(String, Data)] = [
            ("NUL", Data("a\0needle".utf8)),
            ("controls", controls),
            ("UTF-8", Data("café\tneedle\r\n\u{C}".utf8)),
            ("Latin-1", Data("caf".utf8) + Data([0xE9]) + Data(" needle".utf8)),
            ("UTF-16LE BOM", le),
            ("UTF-16BE BOM", be),
            ("PDF", Data("%PDF-1.4\nneedle".utf8)),
            // Two control bytes in a long text body: under the 10% control rule, so only the magic skips it.
            ("ZIP", Data("PK\u{3}\u{4}".utf8) + Data(String(repeating: "needle text ", count: 8).utf8)),
        ]
        // The magic arm alone decides these two (text-like bytes otherwise), so dropping it fails here.
        for name in ["PDF", "ZIP"] {
            let data = try #require(samples.first { $0.0 == name }?.1)
            #expect(!TextCodec.looksBinary(data) && !FileSearch.looksBinary(data), "\(name): premise, only the magic says binary")
        }
        var decisions = Set<Bool>()
        for (name, data) in samples {
            let (_, summary, plan) = try compare(data)
            let findSkipped = summary.skippedBinary == 1
            let replaceSkipped = plan.skipped.contains { $0.reason == .binary }
            #expect(findSkipped == replaceSkipped, "\(name)")
            decisions.insert(findSkipped)
            if name == "PDF" || name == "ZIP" { #expect(findSkipped, "\(name): skipped by magic") }
        }
        #expect(decisions == Set([true, false]))
    }

    @Test("GUARD - Ordinary UTF-8 with tabs and CRLF is still searched")
    func guardUTF8Matches() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let lines = "\tneedle\r\nneedle\tneedle\r\ncafé\tneedle\r\n"
        try Data(lines.utf8).write(to: root.appendingPathComponent("a.txt"))
        try Data("first\r\nlast needle".utf8).write(to: root.appendingPathComponent("b.txt"))

        let (hits, summary) = try search(root)
        #expect(summary.skippedBinary == 0)
        #expect(hits.map(\.relativePath) == ["a.txt", "a.txt", "a.txt", "b.txt"])
        #expect(hits.map(\.line) == [1, 2, 3, 2])
        #expect(hits.map(\.column) == [2, 1, 6, 6])
        let columns = hits.map { hit in hit.ranges.map { $0.location + 1 } }
        #expect(columns == [[2], [1, 8], [6], [6]])
    }

    @Test("GUARD - A UTF-16 BOM file is searched when Replace would not skip it")
    func guardUTF16BOM() throws {
        let data = try #require(TextCodec.encode("needle", encoding: .utf16LE, lineEnding: .lf))
        let (hits, summary, plan) = try compare(data)
        let found = hits.count == 1
        #expect(found == (plan.skippedCount(.binary) == 0))
        #expect(plan.replacementCount == 1)
        #expect(summary.skippedBinary == 0)
        #expect(hits.map(\.text) == ["needle"])
    }

    @Test("GUARD - A file over the size limit is still skippedLarge")
    func guardSizeLimit() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try controls.write(to: root.appendingPathComponent("large.txt"))
        let options = FileSearchOptions(root: root, query: "needle", maxFileSize: 4)
        let summary = try FileSearch(options).run { _ in }
        #expect(summary.skippedLarge == 1)
        #expect(summary.skippedBinary == 0)
    }
}
