import Foundation
#if canImport(AppKit)
import AppKit
#endif
import Testing
@testable import CedricAI
import CedricCore

/// Speed is a pillar: the grounding check and C029's one search on a 10 MB
/// file. Prints the numbers (`grounding-latency:`). The bounds are on this
/// thread's CPU time, scaled by how slow the machine is right now (`Timing`),
/// not on the wall clock: with the other suites running beside it, a CI
/// runner with 3 cores took 3.1 s of wall time for work it usually does in
/// 0.3 s (run 51172137797), with no change in the code.
@Suite(.offPool) struct OwlGroundingLatencyTests {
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
        let hit = Timing.best(of: 3) { found = OwlGrounding.check("It says `a quote at the very end of the file` and \"the quick brown fox jumps\".", source: src, facts: false) }
        let miss = Timing.best(of: 3) { missing = OwlGrounding.check("It says `a quote that is nowhere in the file` and \"the  quick   brown fox\".", source: src, facts: false) }
        let all = Timing.best(of: 3) { facts = OwlGrounding.check("Acme sold 976 units near Oslo; Zed Quux wrote the end; Globex sold 87654321 in Bergen.", source: src, facts: true) }
        let search = Self.ms {
            let box = OwlToolbox(snapshot: snap, allowed: [.searchDocument], onEvent: { _ in })
            _ = box.lookAgain(pattern: OwlAbsence.pattern(for: ["Quux"])!)
        }
        print(String(format: "grounding-latency: doc=%.1f MB", Double(text.utf8.count) / 1e6),
              "check(quote hit at end)=\(hit.description) check(quote missing, loose scan)=\(miss.description)",
              "check(summary facts, 2 names + 1 number missing)=\(all.description)", String(format: "absence-search=%.1f ms", search))
        #expect(found?.changed == false)
        #expect(missing?.missing.count == 1)
        #expect(facts?.missing == ["87654321", "Globex", "Bergen"], "\(String(describing: facts?.missing))")
        // About 6, 50 and 250 ms on an M4 Pro (debug build), busy or idle.
        #expect(hit.scaled < 0.1, "quote at the end: \(hit.description)")
        #expect(miss.scaled < 0.5, "missing quote: \(miss.description)")
        #expect(all.scaled < 1, "summary facts: \(all.description)")
        // The wall clock only guards against a blow-up.
        #expect(max(hit.wall, miss.wall, all.wall) < 60, "wall: \(hit.wall) s, \(miss.wall) s, \(all.wall) s")
    }

    /// The document the panel hands over is `tv.string`: an NSTextStorage's string, bridged to String and not
    /// contiguous UTF-8. `withUTF8` on a copy of it transcodes the whole text (about 17 ms per MB), so each
    /// search must not pay for that again (review95-03). A plain NSString copy is NOT enough to reproduce this.
    static func bridged(_ native: String) -> String {
        #if canImport(AppKit)
        return NSTextStorage(string: native).string
        #else
        return NSMutableString(string: native) as String
        #endif
    }

    /// `n` summary-style checks whose numbers and names all miss, so every form is searched: the worst case.
    static func worstCase(_ text: String, n: Int) -> Double {
        var best = Double.infinity
        for _ in 0..<3 {
            best = min(best, ms {
                let src = OwlGrounding.Source([text, "Summarize this file"])
                for k in 0..<n {
                    _ = OwlGrounding.check("Acme sold 8765\(k) and 9\(k)4321 units; `a quote that is nowhere in the file \(k)` said Globex.", source: src, facts: true)
                }
            })
        }
        return best
    }

    @Test(arguments: [1_000_000, 10_000_000]) func aBridgedDocumentCostsAboutTheSameAsANativeOne(bytes: Int) {
        var s = ""
        s.reserveCapacity(bytes + 200)
        var i = 0
        while s.utf8.count < bytes { s += "Line \(i): the quick brown fox jumps over the lazy dog near Oslo while Acme sold \(i % 977) units.\n"; i += 1 }
        let native = String(decoding: Array(s.utf8), as: UTF8.self)
        let bridged = Self.bridged(s)
        let n = bytes > 5_000_000 ? 4 : 20
        let nat = Self.worstCase(native, n: n), bri = Self.worstCase(bridged, n: n)
        print(String(format: "bridged-grounding-latency: doc=%.1f MB searches=%d native=%.1f ms (%.2f ms each) bridged=%.1f ms (%.2f ms each)",
                     Double(bytes) / 1e6, n, nat, nat / Double(n), bri, bri / Double(n)))
        // A ratio, not a wall clock (shared runners are noisy): the bridged text may cost a few times
        // the native one (one copy), never one copy per search. 1 ms floor.
        #expect(bri <= max(nat, 1) * 4 + 20, "bridged \(bri) ms vs native \(nat) ms for \(n) searches")
    }
}
