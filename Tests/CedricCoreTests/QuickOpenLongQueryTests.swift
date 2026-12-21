import Foundation
import Testing
@testable import CedricCore

@Suite struct QuickOpenLongQueryTests {
    /// Was a timing test (median of thread CPU times, limit 2x): it failed on an efficiency core (flake-quickopen-01).
    /// The cost of a query is set by the folded query every matcher receives (`CommandMatcher.fold`, and `hasSlash`
    /// for path mode): both cap at 128 characters before any scoring, so what is checked is exactly that.
    @Test("FIX - A long query reaches the matcher as its first 128 characters")
    func fixLongQueryCostsAsMuchAsCappedQuery() {
        let query500 = String(repeating: "abcde", count: 100)
        let query128 = String(query500.prefix(128))
        // What every scorer is handed: 128 characters, equal to the capped query's, whitespace not counted.
        #expect(CommandMatcher.fold(query500).count == 128)
        #expect(CommandMatcher.fold(query500) == CommandMatcher.fold(query128))
        #expect(CommandMatcher.fold("  " + query500 + " ") == CommandMatcher.fold(query128))
        // Path mode looks at the same 128 characters, not further.
        let a128 = String(repeating: "a", count: 128), a127 = String(repeating: "a", count: 127)
        #expect(!CommandMatcher.hasSlash(a128 + "/"))
        #expect(CommandMatcher.hasSlash(a127 + "/"))
        #expect(CommandMatcher.hasSlash("   " + a127 + "/"))
        #expect(!CommandMatcher.hasSlash("   " + a128 + "/"))

        // Every entry point that takes the raw query: the file index (rank and score) and the command index.
        let name = query500.map { "\($0)x" }.joined()
        let idx = FileMatchIndex(paths: (0..<4).map { "\($0)/\(name)" })
        let ranked = idx.rank(query500)
        #expect(ranked.count == 4)
        #expect(ranked == idx.rank(query128))
        #expect(idx.score(query500, 0) == idx.score(query128, 0))
        #expect(idx.score(query500, 0) != nil)
        let commands = CommandIndex((0..<4).map { .init(id: "c\($0)", title: name, path: "Menu") })
        #expect(commands.rank(query: query500).count == 4)
        #expect(commands.rank(query: query500) == commands.rank(query: query128))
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
