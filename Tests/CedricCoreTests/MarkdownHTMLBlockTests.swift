import Foundation
import Testing
@testable import CedricCore

/// CommonMark 0.31 section 4.6: which lines start an HTML block, and that
/// inline HTML (an `<img>` in a paragraph) leaves the paragraph's Markdown alone.
@Suite struct MarkdownHTMLBlockTests {
    @Test func imgSplitOverTwoLinesStaysInTheParagraphAndStrikethroughRenders() {
        let src = """
        # Welcome, Fellow Adventure Seeker
        <img src="sg-logo.webp" alt="Sierra Vault" width="200"
        style="float: right; margin: 0 0 10px 10px;">
        ~~***Pull up a pixelated barstool ... we still have snacks.***~~

        From the parser-driven adventures ...
        """
        let html = md(src)
        #expect(html.contains("<p><img src=\"sg-logo.webp\" alt=\"Sierra Vault\" width=\"200\"\nstyle=\"float: right; margin: 0 0 10px 10px;\">\n<del>"), "got \(html)")
        #expect(html.contains("Pull up a pixelated barstool ... we still have snacks."), "got \(html)")
        #expect(!html.contains("~~") && !html.contains("***"), "got \(html)")
        #expect(html.contains("<strong>") && html.contains("<em>") && html.contains("</del>"), "got \(html)")
        #expect(html.hasSuffix("<p>From the parser-driven adventures ...</p>\n"), "got \(html)")
    }

    @Test func imgAloneOnACompleteLineIsATypeSevenBlockToTheBlankLine() {
        let html = md("<img src=\"a.png\">\n*kept raw*\n\n*para*")
        #expect(html == "<img src=\"a.png\">\n*kept raw*\n<p><em>para</em></p>\n", "got \(html)")
    }

    @Test func aTypeSevenLineCannotInterruptAParagraph() {
        let html = md("text\n<img src=\"a.png\">\n*more*")
        #expect(html == "<p>text\n<img src=\"a.png\">\n<em>more</em></p>\n", "got \(html)")
        let span = md("text\n<span>\n*more*")
        #expect(span == "<p>text\n<span>\n<em>more</em></p>\n", "got \(span)")
    }

    @Test func aDivStillInterruptsAParagraph() {
        let html = md("text\n<div class=\"x\">\n*raw*\n</div>\n\nafter")
        #expect(html == "<p>text</p>\n<div class=\"x\">\n*raw*\n</div>\n<p>after</p>\n", "got \(html)")
    }

    @Test func imgPictureVideoAreNotBlockTags() {
        for tag in ["img", "picture", "video"] {
            #expect(!MarkdownRenderer.htmlBlockTags.contains(tag))
            let html = md("text\n<\(tag) src=\"x\" alt=\"a\"\n**b**")
            #expect(html.contains("<strong>b</strong>"), "\(tag): \(html)")
        }
    }

    @Test func typeOneRunsToItsClosingTagThroughBlankLines() {
        let html = md("<pre>\n*a*\n\n*b*\n</pre>\n*c*")
        #expect(html == "<pre>\n*a*\n\n*b*\n</pre>\n<p><em>c</em></p>\n", "got \(html)")
    }

    @Test func iframeAndCenterAreTypeSix() {
        #expect(md("text\n<center>\n*x*\n</center>").hasPrefix("<p>text</p>\n<center>\n*x*"))
        #expect(md("text\n<iframe src=\"https://x\">").hasPrefix("<p>text</p>\n"))
    }

    @Test func commentRunsToItsEndMarker() {
        let html = md("<!-- a\n\nb -->\n*c*")
        #expect(html == "<!-- a\n\nb -->\n<p><em>c</em></p>\n", "got \(html)")
    }

    @Test func scriptInInlineHTMLIsStillStripped() {
        let scrubbed = HTMLScrub.noScript(Markdown.render("text <script>alert(1)</script> and <iframe src=\"https://x\"></iframe> **b**\n"))
        let low = scrubbed.lowercased()
        #expect(!low.contains("<script") && !low.contains("alert(1)") && !low.contains("<iframe"), "got \(scrubbed)")
        #expect(scrubbed.contains("<strong>b</strong>"), "got \(scrubbed)")
        let mid = HTMLScrub.noScript(Markdown.render("para\n<script>alert(2)</script>\n"))
        #expect(!mid.lowercased().contains("alert(2)"), "got \(mid)")
    }

    /// A type-1 `<script>` block can now run past blank lines to its closing
    /// tag; through the whole render path, nothing of it may survive the
    /// scrub, neither the tag nor its body as visible text.
    @Test func scriptBlockWithBlankLinesIsStrippedOnTheBlockPath() {
        let src = "Before\n\n<script>\nvar a = 'leak-one';\n\nalert('leak-two');\n</script>\n\n**after**\n"
        let rendered = Markdown.render(src)
        #expect(rendered.contains("var a = 'leak-one';\n\nalert('leak-two');"), "the block is one raw block: \(rendered)")
        for scrubbed in [HTMLScrub.noScript(rendered), HTMLScrub.noScriptNoRemoteKeepingLinks(rendered)] {
            let low = scrubbed.lowercased()
            #expect(!low.contains("<script"), "got \(scrubbed)")
            #expect(!low.contains("leak-one") && !low.contains("leak-two"), "got \(scrubbed)")
            #expect(scrubbed.contains(">Before</p>") && scrubbed.contains("<strong>after</strong>"), "got \(scrubbed)")
        }
    }

    @Test func unterminatedScriptAtTheEndIsStrippedWithItsBody() {
        let src = "Intro\n\n<script>\nalert('leak-three');\n\nmore('leak-four')\n"
        let rendered = Markdown.render(src)
        for scrubbed in [HTMLScrub.noScript(rendered), HTMLScrub.noScriptNoRemoteKeepingLinks(rendered)] {
            let low = scrubbed.lowercased()
            #expect(!low.contains("<script"), "got \(scrubbed)")
            #expect(!low.contains("leak-three") && !low.contains("leak-four"), "got \(scrubbed)")
            #expect(scrubbed.contains(">Intro</p>"), "got \(scrubbed)")
        }
    }
}
