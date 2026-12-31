import Foundation
import Testing
@testable import CedricCore

/// Breaks `NSString.lineRange` honours besides U+000A. Each of these is one
/// UTF-16 unit, so a selection of "aaa" plus the break has length 4.
private let astra24LineBreaks = ["\u{2028}", "\u{2029}", "\u{0085}", "\r"]

@Suite struct LineOperationsSeparatorTests {
    func r(_ l: Int, _ n: Int = 0) -> NSRange { NSRange(location: l, length: n) }
    func apply(_ e: TextEdit, _ t: String) -> String { e.applied(to: t) }

    // MARK: Fix (these fail while only U+000A counts as a break)

    @Test(arguments: astra24LineBreaks)
    func astra24DeleteSeparatorRemovesOnlyThatLine(_ sep: String) {
        let t = "aaa\(sep)bbb\(sep)ccc"
        let edit = LineOperations.deleteLines(r(0, 4), in: t as NSString)
        #expect(apply(edit, t) == "bbb\(sep)ccc")
    }

    @Test(arguments: astra24LineBreaks)
    func astra24LineBlockStopsAtTheSeparator(_ sep: String) {
        let t = "aaa\(sep)bbb\(sep)ccc" as NSString
        #expect(LineOperations.lineBlock(r(0, 4), in: t) == r(0, 4))
    }

    @Test(arguments: astra24LineBreaks)
    func astra24DuplicateKeepsSeparator(_ sep: String) {
        let t = "aaa\(sep)bbb"
        let edit = LineOperations.duplicate(r(0, 4), in: t as NSString)
        #expect(apply(edit, t) == "aaa\(sep)aaa\(sep)bbb")
    }

    @Test(arguments: astra24LineBreaks)
    func astra24DeleteLaterLineKeepsTheBreakBeforeIt(_ sep: String) {
        let t = "aaa\(sep)bbb\(sep)ccc"
        let edit = LineOperations.deleteLines(r(4, 4), in: t as NSString)
        #expect(apply(edit, t) == "aaa\(sep)ccc")
    }

    /// hunt30-30: the last line has no break, and the one it takes over became a newline.
    @Test(arguments: astra24LineBreaks)
    func hunt30MoveKeepsTheSeparator(_ sep: String) throws {
        let t = "aaa\nbbb\(sep)ccc", moved = "aaa\nccc\(sep)bbb"
        let down = try #require(LineOperations.moveDown(r(4, 4), in: t as NSString))
        #expect(apply(down, t) == moved)
        #expect(down.selection == r(8, 3), "the moved line, which ends the text now")
        let up = try #require(LineOperations.moveUp(r(9), in: t as NSString))
        #expect(apply(up, t) == moved)
        #expect(up.selection == r(5))
    }

    // MARK: Guards (already hold when only U+000A counts as a break)

    @Test func astra24DeleteLFRemovesOnlyThatLine() {
        let t = "aaa\nbbb\nccc"
        #expect(apply(LineOperations.deleteLines(r(0, 4), in: t as NSString), t) == "bbb\nccc")
        #expect(LineOperations.lineBlock(r(0, 4), in: t as NSString) == r(0, 4))
    }

    @Test func astra24MidLineSelectionTakesTheWholeLine() {
        let unicode = "aaa\u{2028}bbb\u{2028}ccc" as NSString
        #expect(LineOperations.lineBlock(r(1, 1), in: unicode) == r(0, 4))
        let lf = "aaa\nbbb\nccc"
        #expect(LineOperations.lineBlock(r(1, 2), in: lf as NSString) == r(0, 4))
        #expect(apply(LineOperations.deleteLines(r(1, 2), in: lf as NSString), lf) == "bbb\nccc")
    }

    @Test func astra24EmptySelectionTakesTheCaretLine() {
        let unicode = "aaa\u{2028}bbb\u{2028}ccc" as NSString
        #expect(LineOperations.lineBlock(r(1), in: unicode) == r(0, 4))
        #expect(LineOperations.lineBlock(r(5), in: unicode) == r(4, 4))
        let lf = "aaa\nbbb\nccc" as NSString
        #expect(LineOperations.lineBlock(r(0), in: lf) == r(0, 4))
        #expect(LineOperations.lineBlock(r(5), in: lf) == r(4, 4))
        #expect(LineOperations.lineBlock(r(0), in: "" as NSString) == r(0))
    }

    @Test func astra24TwoLineSelectionTakesBothLines() {
        // Ends inside the second line, so the block is those two lines.
        let unicode = "aaa\u{2028}bbb\u{2028}ccc" as NSString
        #expect(LineOperations.lineBlock(r(1, 5), in: unicode) == r(0, 8))
        let lf = "aaa\nbbb\nccc" as NSString
        #expect(LineOperations.lineBlock(r(1, 5), in: lf) == r(0, 8))
        #expect(LineOperations.lineBlock(r(0, 8), in: lf) == r(0, 8))
    }

    @Test func astra24SelectionAtDocumentEndWithoutABreak() {
        let unicode = "aaa\u{2028}bbb"
        let ns = unicode as NSString
        #expect(LineOperations.lineBlock(r(4, 3), in: ns) == r(4, 3))
        #expect(LineOperations.lineBlock(r(5, 2), in: ns) == r(4, 3))
        #expect(LineOperations.lineBlock(r(7), in: ns) == r(4, 3))
        #expect(apply(LineOperations.deleteLines(r(5, 2), in: ns), unicode) == "aaa")
        let lf = "aaa\nbbb"
        #expect(LineOperations.lineBlock(r(4, 3), in: lf as NSString) == r(4, 3))
        #expect(apply(LineOperations.deleteLines(r(5, 2), in: lf as NSString), lf) == "aaa")
    }

    @Test func astra24CRLFTextUnchanged() {
        let t = "aaa\r\nbbb\r\nccc"
        let ns = t as NSString
        #expect(LineOperations.lineBlock(r(0, 5), in: ns) == r(0, 5))
        // A selection that stops between CR and LF still takes that whole line.
        #expect(LineOperations.lineBlock(r(0, 4), in: ns) == r(0, 5))
        #expect(apply(LineOperations.deleteLines(r(0, 5), in: ns), t) == "bbb\r\nccc")
        #expect(apply(LineOperations.deleteLines(r(0, 4), in: ns), t) == "bbb\r\nccc")
        #expect(LineOperations.lineBlock(r(5, 4), in: ns) == r(5, 5))
        #expect(apply(LineOperations.deleteLines(r(5, 4), in: ns), t) == "aaa\r\nccc")
        #expect(LineOperations.lineBlock(r(1, 6), in: ns) == r(0, 10))
        #expect(apply(LineOperations.duplicate(r(0, 5), in: ns), t) == "aaa\r\naaa\r\nbbb\r\nccc")
        #expect(apply(LineOperations.duplicate(r(0, 4), in: ns), t) == "aaa\r\naaa\r\nbbb\r\nccc")
        let end = "aaa\r\nbbb"
        #expect(LineOperations.lineBlock(r(5, 3), in: end as NSString) == r(5, 3))
        // The last line has no break, so Delete Line takes the one unit before
        // it (the LF). The CR of the CRLF stays.
        #expect(apply(LineOperations.deleteLines(r(6, 2), in: end as NSString), end) == "aaa\r")
    }

    // MARK: Fix (move and comment: these fail while only U+000A counts as a break)

    // FIX. moveDown returns nil while only U+000A counts as a break: the
    // selection ending on the separator takes the next line, and that block
    // does not end in U+000A.
    @Test(arguments: ["\u{2028}", "\u{2029}"])
    func astra24bMoveDownSwapsTheSeparatorLine(_ sep: String) throws {
        let t = "aaa\(sep)bbb\(sep)ccc"
        let edit = try #require(LineOperations.moveDown(r(0, 4), in: t as NSString))
        #expect(apply(edit, t) == "bbb\(sep)aaa\(sep)ccc")
        #expect(edit.selection == r(4, 4))
    }

    // FIX. moveUp takes the following line too while only U+000A counts as a
    // break, so the last line is dragged along and a U+000A is invented.
    @Test(arguments: ["\u{2028}", "\u{2029}"])
    func astra24bMoveUpSwapsTheSeparatorLine(_ sep: String) throws {
        let t = "aaa\(sep)bbb\(sep)ccc"
        let edit = try #require(LineOperations.moveUp(r(4, 4), in: t as NSString))
        #expect(apply(edit, t) == "bbb\(sep)aaa\(sep)ccc")
        #expect(edit.selection == r(0, 4))
    }

    // FIX. A block comment wraps whatever lineBlock returns, so the next line
    // shows up inside the markers while only U+000A counts as a break. A line
    // comment would not: both versions prefix the run once and the text matches.
    @Test(arguments: ["\u{2028}", "\u{2029}"])
    func astra24bToggleCommentStopsBeforeTheNextLine(_ sep: String) throws {
        let t = "aaa\(sep)bbb"
        let syntax = CommentSyntax(block: ("/*", "*/"))
        let edit = try #require(LineOperations.toggleComment(r(0, 4), in: t as NSString, syntax: syntax))
        #expect(apply(edit, t) == "/* aaa */\(sep)bbb")
        // The selection is the commented line, including its break, and not "bbb".
        #expect(edit.selection == r(0, ("/* aaa */\(sep)" as NSString).length))
    }

    // MARK: Guards (CRLF stays one break on the base code too)

    // GUARD. The first CRLF line moves as one line, including a selection
    // that stops between CR and LF.
    @Test func astra24bMoveDownCRLFStaysOneBreak() throws {
        let t = "aaa\r\nbbb\r\nccc"
        let ns = t as NSString
        let full = try #require(LineOperations.moveDown(r(0, 5), in: ns))
        #expect(apply(full, t) == "bbb\r\naaa\r\nccc")
        #expect(full.selection == r(5, 5))
        let between = try #require(LineOperations.moveDown(r(0, 4), in: ns))
        #expect(apply(between, t) == "bbb\r\naaa\r\nccc")
        #expect(between.selection == r(5, 4))
    }

    // GUARD. The second CRLF line moves as one line, including a selection
    // that stops between CR and LF.
    @Test func astra24bMoveUpCRLFStaysOneBreak() throws {
        let t = "aaa\r\nbbb\r\nccc"
        let ns = t as NSString
        let full = try #require(LineOperations.moveUp(r(5, 5), in: ns))
        #expect(apply(full, t) == "bbb\r\naaa\r\nccc")
        #expect(full.selection == r(0, 5))
        let between = try #require(LineOperations.moveUp(r(5, 4), in: ns))
        #expect(apply(between, t) == "bbb\r\naaa\r\nccc")
        #expect(between.selection == r(0, 4))
    }

    // GUARD. Commenting the first CRLF line leaves the next line alone, and
    // the CRLF pair stays together. A selection between CR and LF is the same line.
    @Test func astra24bToggleCommentCRLFStaysOneBreak() throws {
        let t = "aaa\r\nbbb\r\nccc"
        let ns = t as NSString
        let syntax = CommentSyntax(line: "//")
        let line = "// aaa\r\n"
        for sel in [r(0, 5), r(0, 4)] {
            let edit = try #require(LineOperations.toggleComment(sel, in: ns, syntax: syntax))
            #expect(apply(edit, t) == line + "bbb\r\nccc")
            #expect(edit.selection == r(0, (line as NSString).length))
        }
    }

    /// astra-24b: a selection over such lines got one marker, on the first.
    @Test(arguments: ["\u{2028}", "\u{2029}", "\u{85}", "\r"])
    func everySelectedLineIsCommentedAndBack(_ sep: String) throws {
        let t = "aaa\(sep)  bbb\(sep)\(sep)ccc\nddd\r\neee"
        let syntax = CommentSyntax(line: "//")
        let all = r(0, (t as NSString).length)
        let on = try #require(LineOperations.toggleComment(all, in: t as NSString, syntax: syntax))
        let commented = apply(on, t)
        #expect(commented == "// aaa\(sep)//   bbb\(sep)\(sep)// ccc\n// ddd\r\n// eee")
        let off = try #require(LineOperations.toggleComment(r(0, (commented as NSString).length), in: commented as NSString, syntax: syntax))
        #expect(apply(off, commented) == t)
    }
}
