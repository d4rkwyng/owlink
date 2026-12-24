import Foundation
import Testing
@testable import CedricCore

@Suite struct LineIndexOffsetTests {
    @Test("FIX - Go to a column on a plain line")
    func fixGoToColumnOnPlainLine() {
        let text = "alpha\nbeta\ngamma"
        let index = LineIndex(text as NSString)
        #expect(index.offset(line: 2, column: 3) == 8)
        #expect(index.offset(line: 3, column: 1) == 11)
        #expect(index.offset(line: 1, column: 6) == 5)
    }

    @Test("FIX - Column between an emoji's surrogates")
    func fixColumnBetweenEmojiSurrogates() {
        let text = "x\n\u{1F600}abc\nlast"
        let index = LineIndex(text as NSString)
        #expect(index.offset(line: 2, column: 1) == 2)
        #expect(index.offset(line: 2, column: 2) == 3)
        #expect(index.offset(line: 2, column: 3) == 4)
        #expect(index.offset(line: 2, column: 4) == 5)
    }

    @Test("FIX - Column past the end clamps to the line end")
    func fixColumnPastEndClampsToLineEnd() {
        let text = "x\n\u{1F600}abc\nlast"
        let index = LineIndex(text as NSString)
        #expect(index.offset(line: 2, column: 99) == 7)
        #expect(index.offset(line: 1, column: 99) == 1)
        #expect(index.offset(line: 3, column: 99) == 12)
    }

    @Test("FIX - Line past the end clamps to the last line")
    func fixLinePastEndClampsToLastLine() {
        let text = "x\n\u{1F600}abc\nlast"
        let index = LineIndex(text as NSString)
        #expect(index.offset(line: 99, column: 1) == 8)
        #expect(index.offset(line: Int.max, column: Int.max) == 12)
    }

    @Test("GUARD - Line 1 column 1 is offset 0")
    func guardLineOneColumnOneIsOffsetZero() {
        let text = "alpha\nbeta\ngamma"
        let index = LineIndex(text as NSString)
        #expect(index.offset(line: 1, column: 1) == 0)
        #expect(index.offset(line: 0, column: 0) == 0)
        #expect(index.offset(line: Int.min, column: Int.min) == 0)
        let empty = LineIndex("" as NSString)
        #expect(empty.offset(line: 5, column: 5) == 0)
    }

    /// astra-118: a link's column between the halves of an emoji.
    @Test func aColumnInsideACharacterIsItsStart() {
        let text = "ab\n\u{1F989}x\ne\u{301}" as NSString
        let index = LineIndex(text)
        #expect(index.offset(line: 2, column: 1, in: text) == 3)
        #expect(index.offset(line: 2, column: 2, in: text) == 3)
        #expect(index.offset(line: 2, column: 3, in: text) == 5)
        #expect(index.offset(line: 2, column: 99, in: text) == 6)
        #expect(index.offset(line: 3, column: 2, in: text) == 7)
        #expect(index.offset(line: 3, column: 3, in: text) == 9)
        #expect(index.offset(line: 1, column: 3, in: text) == 2)
    }
}
