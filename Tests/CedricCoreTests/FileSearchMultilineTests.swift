import Foundation
import Testing
@testable import CedricCore

/// astra-340: a Find in Files match over several lines, or over more than
/// the 400 units a result keeps, still carries the range to select when the
/// result is opened (a bare caret was all the user got before).
@Suite struct FileSearchMultilineTests {
    func search(_ text: String, query: String) throws -> [FileSearchResult] {
        let root = tempDir()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try text.write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        var rows: [FileSearchResult] = []
        _ = try FileSearch(FileSearchOptions(root: root, query: query, regex: true, caseSensitive: true)).run { rows.append($0) }
        return rows
    }

    @Test func multiLineRegexMatchKeepsItsRange() throws {
        let rows = try search("x red\nblue y\nred\nblue\n", query: #"red\nblue"#)
        // Two matches, one per starting line.
        #expect(rows.count == 2, "\(rows.count)")
        let first = try #require(rows.first)
        #expect(first.line == 1 && first.column == 3)
        // The highlight is the part on the line; the match to select is the whole.
        #expect(first.ranges == [NSRange(location: 2, length: 3)], "\(first.ranges)")
        #expect(first.matchRanges == [NSRange(location: 2, length: 8)], "\(first.matchRanges)")
        #expect(first.primaryRange == NSRange(location: 2, length: 8), "\(String(describing: first.primaryRange))")
    }

    @Test func matchLongerThanTheKeptSnippetStillCarriesItsRange() throws {
        let rows = try search("ab" + String(repeating: "c", count: 600) + "d\n", query: "b" + String(repeating: "c", count: 500))
        let row = try #require(rows.first)
        #expect(row.primaryRange == NSRange(location: 1, length: 501), "\(String(describing: row.primaryRange))")
    }

    @Test func singleLineResultKeepsEveryMatchOnTheLine() throws {
        let rows = try search("one\ntwo needle needle\n", query: "needle")
        let row = try #require(rows.first)
        #expect(row.matchRanges == [NSRange(location: 8, length: 6), NSRange(location: 15, length: 6)])
        #expect(row.ranges == [NSRange(location: 4, length: 6), NSRange(location: 11, length: 6)])
    }
}
