import Foundation
import Testing
@testable import CedricCore

/// A tab is the whitespace after a list or quote marker too, worth up to
/// four columns, and the text after it stays.
@Suite struct MarkdownTabMarkerTests {
    @Test func aTabAfterAnOrderedMarkerMakesAListItem() {
        let html = Markdown.render("1.\tfoo\n")
        #expect(html.contains("<ol"), "got \(html.debugDescription)")
        #expect(html.contains("<li data-line=\"0\">foo</li>"), "got \(html.debugDescription)")
    }

    @Test func aContinuationUnderAnOrderedTabItemStaysInTheItem() {
        let html = Markdown.render("1.\tfoo\n\n\tbar\n")
        #expect(html.components(separatedBy: "<li").count == 2, "got \(html.debugDescription)")
        #expect(html.contains("bar"), "got \(html.debugDescription)")
        #expect(!html.contains("<pre"), "got \(html.debugDescription)")
    }

    // Spec example 6: `>` then two tabs; the first tab gives one column to
    // the quote marker, and the rest is an indented code block `  foo`.
    @Test func twoTabsAfterAQuoteMarkerMakeIndentedCode() {
        let html = Markdown.render(">\t\tfoo\n")
        #expect(html.contains("<blockquote"), "got \(html.debugDescription)")
        #expect(html.contains("<code>  foo\n</code>"), "got \(html.debugDescription)")
    }

    @Test func aFootnoteContinuationLedByATabKeepsItsText() {
        let html = Markdown.render("a[^1]\n\n[^1]: one\n\ttwo\n")
        #expect(html.contains("two"), "got \(html.debugDescription)")
    }

    // A closing run of `#` needs whitespace before it: the `#` of `C#` is
    // text, also in a heading whose separator is a tab.
    @Test func aTabHeadingKeepsAHashThatEndsItsLastWord() {
        let html = Markdown.render("#\tC#\n")
        #expect(html.hasPrefix("<h1"), "got \(html.debugDescription)")
        #expect(html.contains(">C#</h1>"), "got \(html.debugDescription)")
    }

    @Test func aTabHeadingStillDropsAClosingRunAfterWhitespace() {
        for source in ["#\tfoo ##\n", "#\tfoo\t##\n", "#\tfoo ## \n"] {
            let html = Markdown.render(source)
            #expect(html.contains(">foo</h1>"), "\(source.debugDescription) got \(html.debugDescription)")
        }
        let onlyHashes = Markdown.render("#\t##\n")
        #expect(onlyHashes.contains("></h1>"), "got \(onlyHashes.debugDescription)")
        let both = Markdown.render("#\tC# #\n")
        #expect(both.contains(">C#</h1>"), "got \(both.debugDescription)")
    }

    // The two spaces are the whole indent of the fence; the tab after them
    // is code and stays a tab.
    @Test func aTabPastTheFenceIndentStaysATab() {
        let html = Markdown.render("  ```\n  \tfoo\n  ```\n")
        #expect(html.contains("<code>\tfoo\n</code>"), "got \(html.debugDescription)")
    }

    // A tab the fence indent cuts through leaves its other columns as
    // spaces, and the whole tab behind it stays a tab.
    @Test func aTabSplitByTheFenceIndentLeavesSpaces() {
        let html = Markdown.render("  ```\n\t\tx\n  ```\n")
        #expect(html.contains("<code>  \tx\n</code>"), "got \(html.debugDescription)")
    }

    // No tab here. The second space and U+0301 are one character, so the
    // marker has one space of padding and the content starts at column 2,
    // which keeps the continuation in the item (as before the tab fix).
    @Test func aCombiningMarkAfterTheMarkerPaddingKeepsTheContinuationInTheItem() {
        let html = Markdown.render("-  \u{0301}x\n\n  continuation\n")
        #expect(html == "<ul data-line=\"0\">\n<li data-line=\"0\"><p data-line=\"0\">\u{0301}x</p>\n<p data-line=\"2\">continuation</p></li>\n</ul>\n",
                "got \(html.debugDescription)")
    }

    @Test func aCombiningMarkAfterAnOrderedMarkerPaddingKeepsTheContinuationInTheItem() {
        let html = Markdown.render("1.  \u{0301}x\n\n   continuation\n")
        #expect(html.components(separatedBy: "<li").count == 2, "got \(html.debugDescription)")
        #expect(html.contains("<p data-line=\"2\">continuation</p></li>"), "got \(html.debugDescription)")
    }
}
