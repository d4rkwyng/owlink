import Foundation
import Testing
@testable import CedricCore

/// astra-749: Bookmark All Matches looks for the word off the main thread in a huge file.
@Suite struct OccurrencesInTheBackgroundTests {
    /// The same matches as the search in one go, wherever the chunks are cut.
    @Test(arguments: [1, 2, 3, 5, 7, 64])
    func chunksFindTheSame(chunk: Int) throws {
        for text in ["foo food foo\nxfoo foo", "aaaaaaa", "ab abab ab", "", "foo"] {
            for needle in [Occurrences.Needle("foo", wholeWord: true), .init("foo", wholeWord: false), .init("aa", wholeWord: false), .init("ab", wholeWord: true)] {
                let ns = text as NSString
                #expect(try Occurrences.findAll(needle, in: ns, chunk: chunk, isCancelled: { false }) == Occurrences.findAll(needle, in: ns), "\(text) \(needle)")
            }
        }
        #expect(try Occurrences.findAll(.init("a", wholeWord: false), in: "aaaaaa", limit: 4, chunk: chunk, isCancelled: { false }).count == 4)
    }

    @Test func itStopsWhenCancelled() {
        var asked = 0
        #expect(throws: FindEngine.FindError.cancelled) {
            try Occurrences.findAll(.init("a", wholeWord: false), in: "bbbbbbbbbb", chunk: 2, isCancelled: { asked += 1; return asked > 2 })
        }
        #expect(asked == 3)
    }

    /// The Mac command's own code: a huge text takes the background search.
    @Test func theMacCommandUsesIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/EditingFeatures.swift"), encoding: .utf8)
        let from = try #require(source.range(of: "func bookmarkAllMatches()"))
        let body = source[from.lowerBound...].prefix(3_000)
        #expect(body.contains("ns.length > Occurrences.backgroundLength") && body.contains("Occurrences.findAll(needle, in: text as NSString, isCancelled:"))
    }
}
