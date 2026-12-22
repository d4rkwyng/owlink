import Foundation
import Testing
@testable import CedricCore

/// A multi-line edit (Replace All with a pattern ending in a newline) that
/// joins a line to the one below it: the lines below the join move up and
/// the joined line's bookmark follows the merged line (astra-380).
@Suite struct BookmarksJoinedLinesTests {
    /// The bookmarks after `range` of `text` became `replacement`, as the editor applies it.
    func after(_ marks: [Int], _ text: String, _ range: NSRange, _ replacement: String) -> [Int] {
        let ns = text as NSString
        let firstLine = ns.substring(to: range.location).filter { $0 == "\n" }.count
        return Bookmarks(marks).replacing(range, with: replacement, in: ns, firstLine: firstLine).lines
    }

    @Test func lineBelowAJoinMovesUp_FIX() {
        // Regex Replace All of `AA\n` with `AA`: "AA/BB/CC" becomes "AABB/CC"; CC was line 2, now line 1.
        let text = "AA\nBB\nCC\n"
        let range = (text as NSString).range(of: "AA\n")
        #expect(after([2], text, range, "AA") == [1])
    }

    @Test func joinedLinesShareTheMergedLine_FIX() {
        // BB's text is now part of line 0, so its bookmark goes there; AA's stays.
        let text = "AA\nBB\nCC\n"
        let range = (text as NSString).range(of: "AA\n")
        #expect(after([1], text, range, "AA") == [0])
        #expect(after([0, 1, 2], text, range, "AA") == [0, 1])
    }

    @Test func joinAtTheEndOfTheTextDropsTheEmptyLastLine_FIX() {
        // "AA/" (a final empty line 1) becomes "AA": line 1 no longer exists, so a mark on it goes.
        let text = "AA\n"
        let range = (text as NSString).range(of: "AA\n")
        #expect(after([1], text, range, "AA") == [])
        #expect(after([0, 1], text, range, "AA") == [0])
    }

    @Test func joinWithTheLastLineWithoutANewline_FIX() {
        // "AA/BB" (no final newline) becomes "AABB": BB's mark goes to line 0.
        let text = "AA\nBB"
        let range = (text as NSString).range(of: "AA\n")
        #expect(after([1], text, range, "AA") == [0])
    }

    @Test func replaceAllSpanThatJoinsTwiceKeepsTheMergedLines_FIX() {
        // Mac Replace All is one edit from the first match to the end of the last:
        // `AA\n` -> `AA` on "AA/BB/AA/CC" turns the span "AA/BB/AA/" into "AABB/AA".
        let text = "AA\nBB\nAA\nCC\n"
        let range = NSRange(location: 0, length: 9)
        let replacement = "AABB\nAA"
        #expect(after([1], text, range, replacement) == [0])      // BB joined line 0
        #expect(after([2], text, range, replacement) == [1])      // the second AA joined CC
        #expect(after([3], text, range, replacement) == [1])      // CC is part of line 1 now
        #expect(after([0, 1, 2, 3], text, range, replacement) == [0, 1])
    }

    @Test func replaceAllSpanThatJoinsAtTheEndOfTheText_FIX() {
        let text = "AA\nBB\nAA\n"
        let range = NSRange(location: 0, length: 9)
        #expect(after([1], text, range, "AABB\nAA") == [0])
        #expect(after([2], text, range, "AABB\nAA") == [1])
        // The empty last line (index 3) is gone with the final newline.
        #expect(after([3], text, range, "AABB\nAA") == [])
    }

    @Test func joinWithAChangedTextAtTheEndOfTheTextDropsTheEmptyLastLine_FIX() {
        // `AA\n` -> `ZZ` at the end: the empty line after the newline no longer exists.
        let text = "AA\n"
        #expect(after([1], text, NSRange(location: 0, length: 3), "ZZ") == [])
        #expect(after([0, 1], text, NSRange(location: 0, length: 3), "ZZ") == [0])
    }

    @Test func replacementKeepingItsNewlineChangesNothing_GUARD() {
        let text = "AA\nBB\nCC\n"
        let range = (text as NSString).range(of: "AA\n")
        #expect(after([0, 1, 2], text, range, "XX\n") == [0, 1, 2])
    }

    @Test func deletingAWholeLineStillShiftsTheLinesBelow_GUARD() {
        let text = "AA\nBB\nCC\n"
        let range = (text as NSString).range(of: "AA\n")
        #expect(after([0, 1, 2], text, range, "") == [0, 1])
    }

    @Test func midLineJoinAlreadyHandled_GUARD() {
        // `A\nB` -> `AB` inside "AA/BB/CC": the block already spans both lines.
        let text = "AA\nBB\nCC\n"
        let range = (text as NSString).range(of: "A\nB")
        #expect(after([2], text, range, "AB") == [1])
    }
}
