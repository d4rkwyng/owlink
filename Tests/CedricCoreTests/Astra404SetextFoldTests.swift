import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra404SetextFoldTests {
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

    @Test func astra404SetextEqualsEndsALevelOneFold() {
        // FIX: a "=" underline is a level-1 heading and ends the fold above it.
        let md = "# A\nx\nB\n===\ny\n"
        // CommonMark 0.31.2 ex. 81/95: the heading is the whole paragraph and starts at its first line, so the fold hides nothing.
        #expect(region(.markdown, md, 0) == nil)
    }

    @Test func astra404SetextEqualsAfterABlankEndsALevelOneFold() {
        // FIX twin: the Setext text starts a paragraph after a blank line, so it ends the fold above it.
        let md = "# A\nx\n\nB\n===\ny\n"
        #expect(region(.markdown, md, 0) == 0...1)
    }

    @Test func astra404SetextDashesEndALevelTwoFold() {
        // FIX: a "-" underline is a level-2 heading and ends a level-2 fold.
        let md = "## S\nx\nT\n---\ny\n# U\nz\n"
        // CommonMark 0.31.2 ex. 81/95: the heading is the whole paragraph and starts at its first line, so the fold hides nothing.
        #expect(region(.markdown, md, 0) == nil)
    }

    @Test func astra404SetextDashesAfterABlankEndALevelTwoFold() {
        // FIX twin: the Setext text starts a paragraph after a blank line, so it ends a level-2 fold.
        let md = "## S\nx\n\nT\n---\ny\n# U\nz\n"
        #expect(region(.markdown, md, 0) == 0...1)
    }

    @Test func astra404AllRegionsAgreeWithRegionAt() {
        // FIX: allRegions ends where region(at:) does, and a Setext heading is not a fold.
        let md = "# A\nx\nB\n===\ny\n"
        let s = scanner(.markdown, md)
        // CommonMark 0.31.2 ex. 81/95: the heading is the whole paragraph and starts at its first line, so the fold hides nothing.
        #expect(s.allRegions().map { $0.header...$0.last } == [])
        #expect(s.region(at: 2) == nil)
    }

    @Test func astra404AllRegionsAgreeWithRegionAtAfterABlank() {
        // FIX twin: with a blank line before the Setext text, allRegions ends where region(at:) does.
        let md = "# A\nx\n\nB\n===\ny\n"
        let s = scanner(.markdown, md)
        #expect(s.allRegions().map { $0.header...$0.last } == [0...1])
        #expect(s.region(at: 3) == nil)
    }

    @Test func astra404ADeeperSetextHeadingStaysInsideTheFold() {
        // GUARD: a level-2 underline does not end a level-1 fold.
        let md = "# A\nx\nT\n---\ny\n# B\nz\n"
        #expect(region(.markdown, md, 0) == 0...4)
    }

    @Test func astra404AThematicBreakIsNotASetextHeading() {
        // GUARD: "---" after a blank line, or after an ATX heading, is not a Setext heading.
        let blank = "# A\nx\n\n---\ny\n"
        #expect(region(.markdown, blank, 0) == 0...4)
        let atx = "# A\n## B\n---\ny\n"
        #expect(region(.markdown, atx, 0) == 0...3)
    }

    @Test func astra404ASetextLookAlikeInsideAFenceDoesNotEndTheFold() {
        // GUARD: "=" inside a fence is not a Setext heading.
        let md = "# A\n```\nB\n===\n```\ny\n"
        #expect(region(.markdown, md, 0) == 0...5)
    }
}
