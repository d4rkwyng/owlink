import Foundation
import Testing
@testable import CedricCore

/// Differential test for Markdown Setext headings against a CommonMark oracle. Fixtures in
/// Tests/Fixtures/setext-golden/ (v1 and v2), made by gen.py in the same folder; each header names its seed,
/// the oracle and its version. The gate is asymmetric because the scanner deliberately does not model
/// containers, link reference definitions or HTML blocks and falls back to "no Setext" there:
/// 1. FALSE POSITIVES must be 0: a Setext start (or level) the scanner records that the oracle lacks.
/// 2. MISSES are allowed (the oracle has a Setext start the scanner does not record); they are counted and
///    printed, and `gen.py classify` groups them by category from the SETEXT_GOLDEN_DUMP file.
/// 3. Where the oracle finds no Setext heading, fold regions must equal the golden taken from origin/main
///    (85f042dd), which has no Setext handling: 0 mismatches.
@Suite struct Astra404bSetextGoldenTests {
    struct Doc: Decodable {
        let text: String
        let setext: [[Int]]
        let main: Main?
        struct Main: Decodable { let regions: [[Int]?]; let all: [[Int]] }
    }
    struct Fixture: Decodable { let docs: [Doc] }

    static func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/setext-golden/\(name)")
    }

    func scanner(_ text: String) -> FoldScanner {
        let ns = text as NSString
        let index = LineIndex(ns)
        let fences = FenceIndex()
        return FoldScanner(language: .markdown, text: ns, index: index,
                           inFence: { fences.isInFence(ns, index: index, line: $0) })
    }

    /// Runs one fixture; returns (docs, false positives, misses, region mismatches) and prints the counts.
    func run(_ file: String, _ tag: String) throws -> (Int, Int, Int, Int) {
        let fx = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: Self.fixtureURL(file)))
        var falsePositives: [[String: Any]] = []
        var misses: [[String: Any]] = []
        var regionMismatches: [[String: Any]] = []
        for (n, d) in fx.docs.enumerated() {
            let s = scanner(d.text)
            var actual: [[Int]] = []
            for (l, level) in s.setextStartLevels.enumerated() { if let level { actual.append([l, level]) } }
            let expected = Set(d.setext), got = Set(actual)
            let record: [String: Any] = ["doc": n, "text": d.text, "expected": d.setext, "actual": actual]
            if !got.isSubset(of: expected) { falsePositives.append(record) }
            if !expected.isSubset(of: got) { misses.append(record) }
            if d.setext.isEmpty, let m = d.main {
                let s2 = scanner(d.text)
                let lines = LineIndex(d.text as NSString).lineCount
                let per: [[Int]?] = (0..<lines).map { l in s2.region(at: l).map { [$0.header, $0.last] } }
                let all = s2.allRegions().map { [$0.header, $0.last] }
                if per != m.regions || all != m.all {
                    regionMismatches.append(["doc": n, "text": d.text, "expectedAll": m.all, "actualAll": all])
                }
            }
        }
        print("setext-golden[\(tag)]: docs=\(fx.docs.count) falsePositives=\(falsePositives.count) misses=\(misses.count) regionMismatches=\(regionMismatches.count)")
        if let dir = ProcessInfo.processInfo.environment["SETEXT_GOLDEN_DUMP_DIR"] {
            let o = try JSONSerialization.data(withJSONObject: ["fp": falsePositives, "misses": misses, "regions": regionMismatches,
                                                                "docs": fx.docs.count])
            try o.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dump-\(tag).json"))
        }
        for m in falsePositives.prefix(5) {
            Issue.record("false positive [\(tag)]: doc \(m["doc"] ?? "?") \(String(describing: m["text"]).debugDescription) expected \(m["expected"] ?? "?") actual \(m["actual"] ?? "?")")
        }
        for m in regionMismatches.prefix(5) {
            Issue.record("fold regions differ from main [\(tag)]: doc \(m["doc"] ?? "?") \(String(describing: m["text"]).debugDescription) expected all \(m["expectedAll"] ?? "?") actual \(m["actualAll"] ?? "?")")
        }
        return (fx.docs.count, falsePositives.count, misses.count, regionMismatches.count)
    }

    @Test func astra404bSetextStartsMatchTheCommonMarkOracle() throws {
        let (docs, fp, _, regions) = try run("setext-golden.json", "v1")
        #expect(docs >= 3000)
        #expect(fp == 0, "\(fp) Setext false positives (v1)")
        #expect(regions == 0, "\(regions) fold-region mismatches vs main (v1)")
    }

    @Test func astra404bSetextGoldenV2HasNoFalsePositives() throws {
        let (docs, fp, _, regions) = try run("setext-golden-v2.json", "v2")
        #expect(docs >= 3000)
        #expect(fp == 0, "\(fp) Setext false positives (v2)")
        #expect(regions == 0, "\(regions) fold-region mismatches vs main (v2)")
    }
}
