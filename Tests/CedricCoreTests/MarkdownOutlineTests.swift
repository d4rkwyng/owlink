import Foundation
import Testing
@testable import CedricCore

@Suite struct MarkdownOutlineTests {
    typealias H = MarkdownOutline.Heading

    @Test func atxAndSetextHeadingsSkippingCode() {
        let text = """
        ---
        title: # not a heading
        ---
        # One #
        text
        ```sh
        # a shell comment
        ```
        Two **bold**
        ===
        ~~~~
        ## in tildes
        ~~~~
            # indented code
        <!--
        # commented out
        -->
        ### Three [link](x) `code` ###
        Para
        ---
        #hashtag
        - item
        ---
        """
        #expect(MarkdownOutline.headings(in: text) == [
            H(level: 1, title: "One", line: 3),
            H(level: 1, title: "Two bold", line: 8),
            H(level: 3, title: "Three link code", line: 17),
            H(level: 2, title: "Para", line: 18),
        ])
    }

    @Test func limitAndCurrent() {
        let text = (0..<50).map { "## H\($0)\ntext" }.joined(separator: "\n")
        let all = MarkdownOutline.headings(in: text)
        #expect(all.count == 50 && all[3].line == 6)
        #expect(MarkdownOutline.headings(in: text, limit: 10).count == 10)
        #expect(MarkdownOutline.current(all, line: 0) == 0)
        #expect(MarkdownOutline.current(all, line: 7) == 3)
        #expect(MarkdownOutline.current(all, line: 1000) == 49)
        #expect(MarkdownOutline.current([H(level: 1, title: "a", line: 5)], line: 2) == nil)
    }
}

@Suite struct PageBreaksTests {
    @Test func cutsBetweenBlocks() {
        #expect(PageBreaks.cuts(total: 500, pageHeight: 1000, boundaries: [100, 400]) == [0, 500])
        #expect(PageBreaks.cuts(total: 2500, pageHeight: 1000, boundaries: [300, 900, 1050, 1800, 2400]) == [0, 900, 1800, 2500])
        // One block taller than a page: cut at the page height.
        #expect(PageBreaks.cuts(total: 2500, pageHeight: 1000, boundaries: [100, 2400]) == [0, 1000, 2000, 2500])
    }

    /// astra-359: a figure that fits on the next page is not cut through, though its page starts less than half full.
    @Test func aBlockThatFitsAPageIsNotCut() {
        #expect(PageBreaks.cuts(total: 1500, pageHeight: 1000, boundaries: [300, 1100, 1450]) == [0, 300, 1100, 1500])
        // GUARD: a block taller than a page is cut, and the page before it is filled.
        #expect(PageBreaks.cuts(total: 1500, pageHeight: 1000, boundaries: [300, 1400]) == [0, 1000, 1500])
        // GUARD: bare text after the last block: nothing says where it could be cut.
        #expect(PageBreaks.cuts(total: 1500, pageHeight: 1000, boundaries: [300]) == [0, 1000, 1500])
    }

    private func cuts(_ total: CGFloat, _ boundaries: [CGFloat], heads: [CGFloat]) -> [CGFloat] {
        PageBreaks.cuts(total: total, pageHeight: 1000, boundaries: PageBreaks.keepingHeadings(boundaries, headings: heads, pageHeight: 1000))
    }

    /// ios-pdf-heading-01: a heading goes to the next page with its text.
    @Test func aHeadingDoesNotEndAPage() {
        #expect(cuts(1500, [400, 850, 950, 1200, 1500], heads: [950]) == [0, 850, 1500])
        // Two headings in a row go together, and one in the page's upper half moves too.
        #expect(cuts(1500, [400, 800, 880, 960, 1200, 1500], heads: [880, 960]) == [0, 800, 1500])
        #expect(cuts(1700, [300, 400, 1250, 1600], heads: [400]) == [0, 300, 1250, 1700])
        // A page that ends well under the heading is as before.
        #expect(cuts(1500, [100, 500, 900, 1200, 1500], heads: [100]) == [0, 900, 1500])
        // GUARD: what follows is taller than a page with its heading: the heading ends its page, as before.
        #expect(cuts(2100, [900, 1000, 1950], heads: [1000]) == [0, 1000, 1950, 2100])
        // GUARD: a list of headings only still ends its pages between them.
        let only = (1...30).map { CGFloat($0) * 90 }
        #expect(cuts(2700, only, heads: only) == [0, 990, 1980, 2700])
        // GUARD: the last heading, with nothing under it, keeps its end.
        #expect(PageBreaks.keepingHeadings([500, 900], headings: [900], pageHeight: 1000) == [500, 900])
    }

    /// astra-360: a page only for the padding under the last block.
    @Test func paddingAloneGetsNoPage() {
        #expect(PageBreaks.cuts(total: 1040, pageHeight: 1000, boundaries: [980], contentEnd: 980) == [0, 1000])
        #expect(PageBreaks.cuts(total: 2040, pageHeight: 1000, boundaries: [900, 1890], contentEnd: 1890) == [0, 900, 1900])
        // GUARD: content past the last block (bare text) keeps its page, and so does a block past `contentEnd`.
        #expect(PageBreaks.cuts(total: 1080, pageHeight: 1000, boundaries: [980], contentEnd: 1020) == [0, 980, 1080])
        #expect(PageBreaks.cuts(total: 1080, pageHeight: 1000, boundaries: [980, 1015], contentEnd: 900) == [0, 980, 1080])
    }
}
