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
}
