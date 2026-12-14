import Darwin
import Foundation
import Testing
@testable import CedricCore

private func threadCPU() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}

@Suite struct QuickOpenLongQueryTests {
    @Test("FIX - A long query costs as much as its first 128 characters")
    func fixLongQueryCostsAsMuchAsCappedQuery() async {
        let query500 = String(repeating: "abcde", count: 100)
        let query128 = String(query500.prefix(128))
        let name = query500.map { "\($0)x" }.joined()
        let idx = FileMatchIndex(paths: (0..<4).map { "\($0)/\(name)" })

        // On a thread of its own, not the cooperative pool (a CPU-bound sync
        // test there stalls other tests); thread CPU time is per thread, so
        // it is measured inside that thread.
        let (median500, median128, counts) = await withCheckedContinuation { (c: CheckedContinuation<(Double, Double, [Int]), Never>) in
            Thread.detachNewThread {
                func measure(_ query: String) -> (Double, Int) {
                    let start = threadCPU()
                    let result = idx.rank(query)
                    return (threadCPU() - start, result.count)
                }
                var long: [Double] = [], capped: [Double] = [], counts: [Int] = []
                for _ in 0..<3 {
                    let l = measure(query500), k = measure(query128)
                    long.append(l.0); capped.append(k.0); counts += [l.1, k.1]
                }
                c.resume(returning: (long.sorted()[1], capped.sorted()[1], counts))
            }
        }
        #expect(counts.allSatisfy { $0 == 4 })
        #expect(median500 <= 2 * median128)
    }

    @Test("FIX - Queries past the limit match like their first 128 characters")
    func fixQueryPastLimitMatchesLikeFirst128() {
        let name = String(repeating: "q", count: 128)
        #expect(FileMatchIndex(paths: [name]).rank(name + "b") == [0])
        #expect(FileMatchIndex(paths: [name + "c"]).rank(name + "b") == [0])

        let idx = FileMatchIndex(paths: [name, "\(name)/z"])
        let q300 = name + "/" + String(repeating: "b", count: 171)
        let prefix = String(q300.prefix(128))
        #expect(CommandMatcher.fold(" " + q300) == CommandMatcher.fold(prefix))
        #expect(idx.score(q300, 0) == idx.score(prefix, 0))
        #expect(idx.rank(q300) == idx.rank(prefix))
    }

    @Test("GUARD - KNOWN_LIMIT: characters past 128 are ignored")
    func guardKNOWN_LIMIT_charsPastLimitAreIgnored() {
        let query = String(repeating: "q", count: 128) + "b"
        #expect(FileMatchIndex(paths: ["bbbb"]).rank(query).isEmpty)
        #expect(FileMatchIndex(paths: [query]).rank(query) == [0])
    }

    @Test("GUARD - A fullwidth solidus does not switch to path mode")
    func guardFullwidthSolidusIsNotPathMode() throws {
        let query = "a\u{FF0F}b"
        let name = "a\u{FF0F}b.txt"
        let idx = FileMatchIndex(paths: [name, "a/b.txt"])
        let nameIndex = try #require(idx.paths.firstIndex(of: name))
        #expect(idx.rank(query).first == nameIndex)
    }

    @Test("GUARD - Early exit preserves ranking and ties")
    func guardEarlyExitDoesNotChangeRanking() {
        var seed: UInt64 = 426
        func splitMix64() -> UInt64 {
            seed &+= 0x9E3779B97F4A7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        let syllables = ["File", "Side", "main", "Test", "Doc", "Read", "Me", "app", "Swift", "data"]
        func part() -> String {
            syllables[Int(splitMix64() % UInt64(syllables.count))]
        }
        var paths: [String] = []
        for i in 0..<1200 {
            let depth = 1 + Int(splitMix64() % 4)
            let dirs = (0..<depth).map { _ in part() }.joined(separator: "/")
            let name = part() + part() + (i.isMultiple(of: 3) ? String(i) : "")
            paths.append("\(dirs)/\(name).swift")
        }
        let idx = FileMatchIndex(paths: paths)
        for q in ["a", "fs", "main", "tst", "doc/re", "readme", "swift"] {
            for l in [5, 50, 200] {
                let r = idx.rank(q, limit: l, earlyExit: true)
                #expect(r == idx.rank(q, limit: l, earlyExit: false), "\(q), limit \(l)")
                if q == "a" { #expect(!r.isEmpty) }
            }
        }
    }
}
