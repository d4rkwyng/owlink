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
}
