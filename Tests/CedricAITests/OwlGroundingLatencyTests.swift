import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Speed is a pillar: the grounding check and C029's one search on a 10 MB
/// file. Prints the numbers (`grounding-latency:`); the bounds are loose
/// guards, not the measurement.
@Suite struct OwlGroundingLatencyTests {
    static let big: String = {
        var s = ""
        s.reserveCapacity(11_000_000)
        var i = 0
        while s.utf8.count < 10_000_000 {
            s += "Line \(i): the quick brown fox jumps over the lazy dog near Oslo while Acme sold \(i % 977) units.\n"
            i += 1
        }
        s += "The end said \"a quote at the very end of the file\" by Zed Quux.\n"
        return s
    }()

    static func ms(_ f: () -> Void) -> Double {
        let t = DispatchTime.now().uptimeNanoseconds
        f()
        return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
    }

    @Test func tenMegabytes() {
        let text = Self.big
        let snap = OwlDocumentSnapshot(text: text, generation: 1, fileName: "big.txt", language: "plain")
        let src = OwlGrounding.Source([snap.text, "Summarize this file"])
        var found: OwlGrounding.Checked?, missing: OwlGrounding.Checked?, facts: OwlGrounding.Checked?
        let hit = Self.ms { found = OwlGrounding.check("It says `a quote at the very end of the file` and \"the quick brown fox jumps\".", source: src, facts: false) }
        let miss = Self.ms { missing = OwlGrounding.check("It says `a quote that is nowhere in the file` and \"the  quick   brown fox\".", source: src, facts: false) }
        let all = Self.ms { facts = OwlGrounding.check("Acme sold 976 units near Oslo; Zed Quux wrote the end; Globex sold 87654321 in Bergen.", source: src, facts: true) }
        let search = Self.ms {
            let box = OwlToolbox(snapshot: snap, allowed: [.searchDocument], onEvent: { _ in })
            _ = box.lookAgain(pattern: OwlAbsence.pattern(for: ["Quux", "nowhere"])!)
        }
        print(String(format: "grounding-latency: doc=%.1f MB check(quote hit at end)=%.1f ms check(quote missing, loose scan)=%.1f ms check(summary facts, 2 names + 1 number missing)=%.1f ms absence-search=%.1f ms",
                     Double(text.utf8.count) / 1e6, hit, miss, all, search))
        #expect(found?.changed == false)
        #expect(missing?.missing.count == 1)
        #expect(facts?.missing == ["87654321", "Globex", "Bergen"], "\(String(describing: facts?.missing))")
        #expect(hit < 500 && miss < 2000 && all < 2000)
    }
}
