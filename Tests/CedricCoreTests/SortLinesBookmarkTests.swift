import Foundation
import Testing
@testable import CedricCore

@Suite struct SortLinesBookmarkTests {
    // MARK: - FIX

    @Test func deleteAfterSortRemovesTheBookmarkedText() throws {
        let text = "pear\napple\n" as NSString
        let range = NSRange(location: 0, length: text.length)
        let sorted = try TextTools.apply(.sortAscending, to: text as String)
        let marks = Bookmarks([0]).replacing(range, with: sorted, in: text, firstLine: 0)
        let deletion = LineFilter.removing(in: sorted as NSString, where: { line, _ in marks.contains(line) })
        let result = try #require(deletion)
        #expect(result.edit.applied(to: sorted) == "apple\n")
    }

    @Test func descendingSelectionKeepsTheSecondDuplicateMarked() throws {
        let text = "head\na\nz\nb\nz\ntail\n" as NSString
        let range = text.range(of: "a\nz\nb\nz\n")
        let sorted = try TextTools.apply(.sortDescending, to: text.substring(with: range))
        let marks = Bookmarks([0, 4, 5]).replacing(range, with: sorted, in: text, firstLine: 1)
        #expect(marks.lines == [0, 2, 5])
    }

    @Test func numericSortMovesBookmarksPastTheDiffLimit() throws {
        let last = Bookmarks.diffLimit
        let input = (0...last).reversed().map { String($0) }.joined(separator: "\n")
        let sorted = try TextTools.apply(.sortNumeric, to: input)
        let range = NSRange(location: 0, length: input.utf16.count)
        let marks = Bookmarks([0]).replacing(range, with: sorted, in: input as NSString, firstLine: 0)
        #expect(marks.lines == [last])
    }

    // MARK: - GUARD

    @Test func changedDuplicateCountsKeepPositions() {
        let marks = Bookmarks([0]).replacingBlock(firstLine: 0, old: ["red", "blue", "red"],
                                                 new: ["blue", "red", "blue"])
        #expect(marks.lines == [0])
    }

    /// astra-25-g1: with a non-permutation, equal-size rewrite, every mark
    /// keeps its line, whichever of the lines it is on (a partial match must
    /// not move or drop the marks that did match before the failure).
    @Test func aNonPermutationRewriteLeavesEveryMarkWhereItWas() {
        let old: [Substring] = ["red", "blue", "red", "green"]
        let new: [Substring] = ["blue", "red", "blue", "green"]
        for marks in [[0], [1], [2], [0, 1, 2], [1, 2]] {
            let out = Bookmarks(marks).replacingBlock(firstLine: 0, old: old, new: new)
            #expect(out.lines == marks, "marks \(marks) became \(out.lines)")
        }
    }

    @Test func deletionDropsTheRemovedMarkAndShiftsLaterMarks() {
        let marks = Bookmarks([1, 3]).replacingBlock(firstLine: 0, old: ["a", "b", "c", "d"], new: ["a", "c", "d"])
        #expect(marks.lines == [2])
    }
}
