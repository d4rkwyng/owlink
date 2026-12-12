import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra404bSetextTextTests {
    func scanner(_ language: Language, _ text: String) -> FoldScanner {
        let ns = text as NSString
        let index = LineIndex(ns)
        let fences = FenceIndex()
        return FoldScanner(language: language, text: ns, index: index,
                           inFence: language == .markdown ? { fences.isInFence(ns, index: index, line: $0) } : nil)
    }

    func region(_ language: Language, _ text: String, _ line: Int) -> ClosedRange<Int>? {
        scanner(language, text).region(at: line).map { $0.header...$0.last }
    }

    @Test func astra404bListItemBeforeDashesIsNotSetext() {
        // FIX: a list item above "---" is not Setext text, so the fold runs through "tail".
        let bullet = "## H\nalpha\n- item\n---\ntail\n## Next"
        #expect(region(.markdown, bullet, 0) == 0...4)
        let ordered = "## H\nalpha\n1. item\n---\ntail\n## Next"
        #expect(region(.markdown, ordered, 0) == 0...4)
    }

    @Test func astra404bQuoteLineBeforeDashesIsNotSetext() {
        // FIX: a block quote line above "---" is not Setext text, so the fold runs through "tail".
        let md = "## H\nalpha\n> quote\n---\ntail\n## Next"
        #expect(region(.markdown, md, 0) == 0...4)
    }

    @Test func astra404bIndentedCodeLineBeforeDashesIsNotSetext() {
        // FIX: an indented code line above "---" is not Setext text, so the fold runs through "tail".
        let md = "## H\nalpha\n\n    code\n---\ntail\n## Next"
        #expect(region(.markdown, md, 0) == 0...5)
    }

    @Test func astra404bClosingFenceBeforeDashesIsNotSetext() {
        // GUARD: the closing fence line is inside the fence, so "---" under it does not end the fold.
        let md = "## H\nalpha\n```\ncode\n```\n---\ntail\n## Next"
        #expect(region(.markdown, md, 0) == 0...6)
    }

    @Test func astra404bParagraphLineStillMakesASetextHeading() {
        // GUARD: a paragraph line above an underline is still a Setext heading.
        // CommonMark 0.31.2 ex. 81/95: the heading is the whole paragraph and starts at its first line, so the fold hides nothing.
        let dashes = "## H\nalpha\nTitle\n---\ntail\n## Next"
        #expect(region(.markdown, dashes, 0) == nil)
        let equals = "# A\nx\nB\n===\ny"
        #expect(region(.markdown, equals, 0) == nil)
        let continued = "## H\nalpha\nTitle\n    more\n---\ntail"
        #expect(region(.markdown, continued, 0) == nil)
    }

    @Test func astra404bParagraphLineAfterABlankStillMakesASetextHeading() {
        // GUARD twin: the same three documents with a blank line before the Setext text.
        let dashes = "## H\nalpha\n\nTitle\n---\ntail\n## Next"
        #expect(region(.markdown, dashes, 0) == 0...1)
        let equals = "# A\nx\n\nB\n===\ny"
        #expect(region(.markdown, equals, 0) == 0...1)
        let continued = "## H\nalpha\n\nTitle\n    more\n---\ntail"
        #expect(region(.markdown, continued, 0) == 0...1)
    }

    @Test func astra404bACrLfFileOpensAsLfSoSetextStillWorks() throws {
        // GUARD: opening a CRLF file normalises to LF, so a Setext underline still ends the fold.
        // This pins the LF normalisation: Folding never sees "\r", so the underline parser needs no CR handling.
        let raw = "## H\r\nalpha\r\nTitle\r\n---\r\ntail\r\n## Next\r\n"
        let decoded = try #require(TextCodec.decode(Data(raw.utf8)))
        #expect(!decoded.text.contains("\r"))
        // CommonMark 0.31.2 ex. 81/95: the heading is the whole paragraph and starts at its first line, so the fold hides nothing.
        #expect(region(.markdown, decoded.text, 0) == nil)
    }

    @Test func astra404bACrLfFileWithABlankBeforeTheSetextTextStillEndsTheFold() throws {
        // GUARD twin: the same CRLF file with a blank line before the Setext text.
        let raw = "## H\r\nalpha\r\n\r\nTitle\r\n---\r\ntail\r\n## Next\r\n"
        let decoded = try #require(TextCodec.decode(Data(raw.utf8)))
        #expect(!decoded.text.contains("\r"))
        #expect(region(.markdown, decoded.text, 0) == 0...1)
    }

    @Test func astra404bFourSpaceLineAfterAtxHeadingKeepsTheFold() {
        // RED: a 4-space line right after an ATX heading is indented code, so "---" does not end the fold.
        let md = "## A\n    code\n---\ntail\n## B"
        #expect(region(.markdown, md, 0) == 0...3)
    }

    @Test func astra404bMultiLineSetextHeadingStartsAtItsFirstLine() {
        // RED: the Setext heading is x/Foo/bar, so it starts at "x" and "## A" folds only "a".
        let split = "## A\na\n\nx\nFoo\nbar\n---\ny\n## B"
        #expect(region(.markdown, split, 0) == 0...1)
        // RED: the heading starts at "x", so "## A" hides nothing.
        let joined = "## A\nx\nFoo\nbar\n---\ny\n## B"
        #expect(region(.markdown, joined, 0) == nil)
        // GUARD: a level-2 Setext heading does not end a level-1 fold.
        let deeper = "# A\nx\nFoo\nbar\n---\ny\n# B"
        #expect(region(.markdown, deeper, 0) == 0...5)
    }

    @Test func astra404bOtherListMarkersBeforeDashesAreNotSetext() {
        // GUARD: "1)", "10.", and "+" followed by a tab are list items, so "---" does not end the fold.
        let paren = "## H\nalpha\n1) item\n---\ntail\n## Next"
        #expect(region(.markdown, paren, 0) == 0...4)
        let ten = "## H\nalpha\n10. item\n---\ntail\n## Next"
        #expect(region(.markdown, ten, 0) == 0...4)
        let plus = "## H\nalpha\n+\titem\n---\ntail\n## Next"
        #expect(region(.markdown, plus, 0) == 0...4)
    }

    @Test func astra404bSetextScanIsLinearOnLongContinuationRuns() {
        // GUARD: c = 8 because the fix does about 2 to 3 steps per line, while the old quadratic scan would take about 2e8.
        let doc = "# H\npara\n" + String(repeating: "    cont\n", count: 20_000) + "---"
        let c = 8
        let s1 = scanner(.markdown, doc)
        #expect(s1.region(at: 0).map { $0.header...$0.last } == 0...20_002)
        #expect(s1.scanSteps <= c * 20_003)
        let s2 = scanner(.markdown, doc)
        _ = s2.allRegions()
        #expect(s2.scanSteps <= c * 20_003)
    }

    @Test func astra404bThematicBreakWithNoRunNeverOpensOne() {
        // RED: a "---" with no open paragraph is a thematic break, so the next "---" is not a Setext underline.
        let dashes = "## A\n---\n---\ntail\n## B"
        #expect(region(.markdown, dashes, 0) == 0...3)
        // RED: "***" is a thematic break too, so the "---" under it does not start a Setext heading.
        let stars = "## A\n***\n---\ntail\n## B"
        #expect(region(.markdown, stars, 0) == 0...3)
        // RED: "___" is a thematic break too, so the "---" under it does not start a Setext heading.
        let underscores = "## A\n___\n---\ntail\n## B"
        #expect(region(.markdown, underscores, 0) == 0...3)
        // GUARD: a paragraph line plus "---" is still a Setext heading starting at line 1, so "## A" hides nothing.
        let paragraph = "## A\nx\n---\ntail\n## B"
        #expect(region(.markdown, paragraph, 0) == nil)
    }

    @Test func astra404bThematicBreakClosesAParagraph() {
        // RED: CommonMark 0.31.2 ex. 58: "***" ends the paragraph at "x", and "Foo"/"---" is the Setext heading at line 3.
        let stars = "## A\nx\n***\nFoo\n---\ny\n## B"
        #expect(region(.markdown, stars, 0) == 0...2)
        // RED: "___" ends that paragraph the same way.
        let underscores = "## A\nx\n___\nFoo\n---\ny\n## B"
        #expect(region(.markdown, underscores, 0) == 0...2)
        // GUARD: "* * *" already closes the run, because a star followed by a space is a list item. It stays 0...2, and a thematic break must keep that.
        let spaced = "## A\nx\n* * *\nFoo\n---\ny\n## B"
        #expect(region(.markdown, spaced, 0) == 0...2)
    }

    @Test func astra404bUnderlineMayHaveTrailingTabs() {
        // RED: a Setext underline may end with a tab, so the heading starts at "Title" and "## A" folds only through "x".
        let tab = "## A\nx\n\nTitle\n---\t\ntail\n## B"
        #expect(region(.markdown, tab, 0) == 0...1)
        // RED: spaces and a tab after the mark run are still an underline.
        let mixed = "## A\nx\n\nTitle\n---  \t \ntail\n## B"
        #expect(region(.markdown, mixed, 0) == 0...1)
        // GUARD: "= =" has an internal space, so it is not an underline (ex. 88) and the fold runs through "tail".
        let internalSpace = "## A\nx\n\nTitle\n= =\ntail\n## B"
        #expect(region(.markdown, internalSpace, 0) == 0...5)
    }

    @Test func astra404bLazyLineAfterListItemIsNotSetext() {
        // RED: "text" is a lazy continuation of the list item, so "---" is a thematic break and the fold runs through "tail".
        let md = "## A\n- item\ntext\n---\ntail\n## B"
        #expect(region(.markdown, md, 0) == 0...4)
    }

    @Test func astra404bLazyEqualsAfterOrderedItemIsNotSetext() {
        // RED: "===" stays inside the ordered item, so it is not a Setext underline and the fold runs through "tail".
        let md = "## A\n1) item\n===\n---\ntail\n## B"
        #expect(region(.markdown, md, 0) == 0...4)
    }

    @Test func astra404bIndentedAndLazyTextInAListIsNotSetext() {
        // RED: indented text and a lazy line stay in the list, so "===" records no Setext heading and the fold runs through "tail".
        let md = "## A\n- item\n    code\ntext\n===\ntail\n## B"
        #expect(region(.markdown, md, 0) == 0...5)
    }

    @Test func astra404bAnUnindentedLineAfterABlankLeavesTheListContext() {
        // GUARD: a blank line, then unindented "Foo", leaves the list. "Foo" / "---" is a Setext heading at line 3.
        let list = "## A\n- item\n\nFoo\n---\ntail\n## B"
        #expect(region(.markdown, list, 0) == 0...1)
        // GUARD: the same blank, then unindented "Foo", leaves the block quote. "Foo" is a Setext heading at line 3.
        let quote = "## A\n> q\n\nFoo\n---\ntail\n## B"
        #expect(region(.markdown, quote, 0) == 0...1)
    }

    @Test func astra404bLinkRefDefIsNotSetextText() {
        // RED: "[foo]: /url" is a link reference definition, so it is not Setext text and "---" does not end the fold.
        let md = "## A\n[foo]: /url\n---\ntail\n## B"
        #expect(region(.markdown, md, 0) == 0...3)
    }

    @Test func astra404bHtmlBlockLineIsNotSetextText() {
        // RED: "<div>" is an HTML block start, so it is not Setext text and "---" does not end the fold.
        let md = "## A\n<div>\n---\n</div>\ntail\n## B"
        #expect(region(.markdown, md, 0) == 0...4)
    }

    @Test func astra404bAFenceInsideAListKeepsTheListContext() {
        // RED: a fence inside a list keeps the list context, so "text" / "---" records no Setext start and the fold runs through "tail".
        // A Setext heading really sits inside the item per CommonMark, but the scanner records none.
        let md = "## A\n- item\n  ```\n  code\n  ```\n  text\n  ---\ntail\n## B"
        #expect(region(.markdown, md, 0) == 0...7)
    }

    func starts(_ text: String) -> [[Int]] {
        var out: [[Int]] = []
        for (l, level) in scanner(.markdown, text).setextStartLevels.enumerated() { if let level { out.append([l, level]) } }
        return out
    }

    func allRegions(_ text: String) -> [ClosedRange<Int>] {
        scanner(.markdown, text).allRegions().map { $0.header...$0.last }
    }

    @Test func astra404bFrontMatterWithTwoKeysIsNotSetext() {
        // RED: the closing "---" under "author: y" is front matter, not a Setext underline (CommonMark itself has no front matter,
        // so the oracle reports [1, 2] here; the scanner follows ProseMask.frontMatterEnd instead). Regions equal main's.
        let md = "---\ntitle: x\nauthor: y\n---\n## A\nbody\n## B\n"
        #expect(starts(md) == [])
        #expect(region(.markdown, md, 4) == 4...5)
        #expect(allRegions(md) == [4...5])
    }

    @Test func astra404bFrontMatterWithOneKeyIsNotSetext() {
        // RED: one key, same rule.
        let md = "---\ntitle: x\n---\n## A\nbody\n## B\n"
        #expect(starts(md) == [])
        #expect(region(.markdown, md, 3) == 3...4)
        #expect(allRegions(md) == [3...4])
    }

    @Test func astra404bFrontMatterClosedByDotsIsNotSetext() {
        // RED: "..." closes front matter too, and an "===" line inside the block is not an underline (the oracle gives [[1, 1]]
        // because CommonMark has no front matter).
        let md = "---\ntitle: x\n===\n...\n## A\nbody\n## B\n"
        #expect(starts(md) == [])
        #expect(region(.markdown, md, 4) == 4...5)
        #expect(allRegions(md) == [4...5])
    }

    @Test func astra404bUnclosedFrontMatterFollowsTheNormalRules() {
        // GUARD: frontMatterEnd is nil with no closing line, so the scanner applies its normal rules; the oracle (markdown-it-py)
        // gives [[1, 1]] for this document ("---" is a thematic break, "title: x\nmore\n===" is a Setext h1 starting at line 1).
        let md = "---\ntitle: x\nmore\n===\n## A\nbody\n## B\n"
        #expect(ProseMask.frontMatterEnd(md as NSString) == nil)
        #expect(starts(md) == [[1, 1]])
    }

    @Test func astra404bSetextAfterFrontMatterIsStillRecorded() {
        // GUARD: a Setext heading after the front matter is recorded (the oracle also has [1, 2] for the front matter, which the rule skips).
        let md = "---\na: b\n---\n\nTitle\n===\n"
        #expect(starts(md) == [[4, 1]])
    }

    @Test func astra404bABlankFirstLineIsNotFrontMatter() {
        // GUARD: line 0 is not exactly "---", so there is no front matter and the normal rules run (the oracle also gives [[2, 2]]).
        let md = "\n---\ntitle: x\n---\n## A\nbody\n## B\n"
        #expect(ProseMask.frontMatterEnd(md as NSString) == nil)
        #expect(starts(md) == [[2, 2]])
    }
}
