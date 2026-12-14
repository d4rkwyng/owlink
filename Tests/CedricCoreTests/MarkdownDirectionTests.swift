import Testing
@testable import CedricCore

@Suite struct MarkdownDirectionTests {
    // MARK: FIX

    @Test func hebrewListItemsStayTight() {
        let source = "- שלום\n- world\n- עולם"
        let expected = "<ul data-line=\"0\">\n<li data-line=\"0\" dir=\"auto\">שלום</li>\n"
            + "<li data-line=\"1\">world</li>\n<li data-line=\"2\" dir=\"auto\">עולם</li>\n</ul>\n"
        #expect(Markdown.render(source, options: .preview) == expected)
        #expect(MarkdownExport.page(markdown: source, title: "List").contains(expected))
        #expect(md("- שלום\n\n- two") == "<ul>\n<li dir=\"auto\"><p dir=\"auto\">שלום</p></li>\n<li><p>two</p></li>\n</ul>\n")
    }

    @Test func arabicHeadingsKeepTheirAnchors() {
        #expect(md("# مرحبا\n\nمرحبا\n---") == "<h1 id=\"مرحبا\" dir=\"auto\">مرحبا</h1>\n"
            + "<h2 id=\"مرحبا-1\" dir=\"auto\">مرحبا</h2>\n")
    }

    @Test func mixedParagraphChecksContinuationLines() {
        #expect(md("Hello\n**שלום**!\n\nNext") == "<p dir=\"auto\">Hello\n<strong>שלום</strong>!</p>\n<p>Next</p>\n")
    }

    @Test func quoteAndNestedItemsUseTheirOwnText() {
        #expect(md("> שלום") == "<blockquote dir=\"auto\">\n<p dir=\"auto\">שלום</p>\n</blockquote>\n")
        #expect(md("> 3. שלום\n> 4. two") == "<blockquote dir=\"auto\">\n<ol start=\"3\">\n"
            + "<li dir=\"auto\">שלום</li>\n<li>two</li>\n</ol>\n</blockquote>\n")
    }

    @Test func tableBodyCanSetDirectionWithoutChangingColumnAlignment() {
        #expect(md("| A | B |\n|---|---:|\n| x | مرحبا |") == "<table dir=\"auto\">\n<thead>\n"
            + "<tr><th>A</th><th style=\"text-align:right\">B</th></tr>\n</thead>\n<tbody>\n"
            + "<tr><td>x</td><td style=\"text-align:right\" dir=\"auto\">مرحبا</td></tr>\n</tbody>\n</table>\n")
    }

    @Test func otherSupportedLettersAndPresentationForms() {
        for letter in ["\u{0710}", "\u{0780}", "\u{07CA}", "\u{0800}", "\u{0840}", "\u{FB1D}", "\u{FB50}", "\u{FE8D}"] {
            #expect(md(letter) == "<p dir=\"auto\">\(letter)</p>\n")
        }
    }

    // MARK: GUARD

    @Test func latinOnlyIsUnchanged() {
        #expect(md("# Title\n\nText\n\n- one") == "<h1 id=\"title\">Title</h1>\n<p>Text</p>\n<ul>\n<li>one</li>\n</ul>\n")
    }

    @Test func arabicIndicDigitsAloneAreUnchanged() {
        #expect(md("- ١٢٣\n- ٤٥٦") == "<ul>\n<li>١٢٣</li>\n<li>٤٥٦</li>\n</ul>\n")
    }

    @Test func privateUseAloneIsUnchanged() {
        let text = "\u{E000}\u{F8FF}\u{F0000}\u{10FFFD}"
        #expect(Markdown.render(text) == "<p data-line=\"0\">\(text)</p>\n")
    }

    @Test func noncharacterIsUnchanged() {
        let text = String(Unicode.Scalar(0xFDD0)!)
        #expect(Markdown.render(text) == "<p data-line=\"0\">\(text)</p>\n")
    }

    @Test func unrelatedLettersPunctuationMarksAndURLsDoNotCount() {
        #expect(md("،؛؟\u{05B0}\u{064E}") == "<p>،؛؟\u{05B0}\u{064E}</p>\n")
        #expect(md("\u{10800}\u{1E900}") == "<p>\u{10800}\u{1E900}</p>\n")
        #expect(md("[read](/שלום)") == "<p><a href=\"/שלום\">read</a></p>\n")
    }

    @Test func directionDoesNotLeakBetweenRenders() {
        let renderer = MarkdownRenderer(options: .preview, state: .init(scrub: false))
        _ = renderer.render("> שלום")
        #expect(renderer.render("> text") == "<blockquote data-line=\"0\">\n<p data-line=\"0\">text</p>\n</blockquote>\n")
    }
}
