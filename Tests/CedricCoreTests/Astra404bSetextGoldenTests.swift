import Foundation
import Testing
@testable import CedricCore

/// Differential test for Markdown Setext headings. Fixture: Tests/Fixtures/setext-golden/setext-golden.json,
/// made by gen.py in the same folder (fixed seed, header names the CommonMark oracle and its version).
/// 1. The scanner's Setext heading starts and levels must equal the oracle's exactly.
/// 2. Where the oracle finds no Setext heading, fold regions must equal the golden taken from origin/main
///    (85f042dd), which has no Setext handling.
@Suite struct Astra404bSetextGoldenTests {
    struct Doc: Decodable {
        let text: String
        let setext: [[Int]]
        let main: Main?
        struct Main: Decodable { let regions: [[Int]?]; let all: [[Int]] }
    }
    struct Fixture: Decodable { let docs: [Doc] }

    static var fixtureURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/setext-golden/setext-golden.json")
    }

    func scanner(_ text: String) -> FoldScanner {
        let ns = text as NSString
        let index = LineIndex(ns)
        let fences = FenceIndex()
        return FoldScanner(language: .markdown, text: ns, index: index,
                           inFence: { fences.isInFence(ns, index: index, line: $0) })
    }

    @Test func astra404bSetextStartsMatchTheCommonMarkOracle() throws {
        let fx = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: Self.fixtureURL))
        #expect(fx.docs.count >= 3000)
        var startMismatches: [[String: Any]] = []
        var regionMismatches: [[String: Any]] = []
        for (n, d) in fx.docs.enumerated() {
            let s = scanner(d.text)
            var actual: [[Int]] = []
            for (l, level) in s.setextStartLevels.enumerated() { if let level { actual.append([l, level]) } }
            if actual != d.setext {
                startMismatches.append(["doc": n, "text": d.text, "expected": d.setext, "actual": actual])
            }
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
        if let path = ProcessInfo.processInfo.environment["SETEXT_GOLDEN_DUMP"] {
            let o = try JSONSerialization.data(withJSONObject: ["starts": startMismatches, "regions": regionMismatches,
                                                                "docs": fx.docs.count])
            try o.write(to: URL(fileURLWithPath: path))
        }
        for m in startMismatches.prefix(5) {
            Issue.record("Setext starts differ: doc \(m["doc"] ?? "?") \(String(describing: m["text"]).debugDescription) expected \(m["expected"] ?? "?") actual \(m["actual"] ?? "?")")
        }
        for m in regionMismatches.prefix(5) {
            Issue.record("fold regions differ from main: doc \(m["doc"] ?? "?") \(String(describing: m["text"]).debugDescription) expected all \(m["expectedAll"] ?? "?") actual \(m["actualAll"] ?? "?")")
        }
        #expect(startMismatches.count == 0, "\(startMismatches.count) Setext start mismatches")
        #expect(regionMismatches.count == 0, "\(regionMismatches.count) fold-region mismatches vs main")
    }
}
