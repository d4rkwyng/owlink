import Foundation
import Testing
@testable import CedricCore

/// A tab counts as up to four columns of indent (CommonMark), but the
/// preview drops indent by CHARACTERS: a tab is one character, so the
/// text after it is deleted (`\tfoo` loses `foo`).
@Suite struct MarkdownTabIndentTests {
    private func code(_ html: String) -> String {
        guard let a = html.range(of: "<code>") ?? html.range(of: "<code class=\"language-x\">"),
              let b = html.range(of: "</code>") else { return "no <code> in \(html)" }
        return String(html[a.upperBound..<b.lowerBound])
    }

    // CommonMark spec example 1: a tab-indented code block.
    @Test func aTabIndentedCodeBlockKeepsItsText() {
        let html = Markdown.render("\tfoo\tbaz\t\tbim\n")
        #expect(code(html) == "foo\tbaz\t\tbim\n", "got \(html.debugDescription)")
    }

    // Spec example 2: two spaces and a tab.
    @Test func spacesThenATabIndentedCodeBlockKeepsItsText() {
        let html = Markdown.render("  \tfoo\tbaz\t\tbim\n")
        #expect(code(html) == "foo\tbaz\t\tbim\n", "got \(html.debugDescription)")
    }

    @Test func aMultiLineTabIndentedCodeBlockKeepsEveryLine() {
        let html = Markdown.render("\tlet a = 1\n\tlet b = 2\n")
        #expect(code(html) == "let a = 1\nlet b = 2\n", "got \(html.debugDescription)")
    }

    // Spec example 5-ish: a tab inside the content after the indent is kept.
    @Test func aTabAfterSpacesKeepsTheRest() {
        let html = Markdown.render("    a\tb\n")
        #expect(code(html) == "a\tb\n", "got \(html.debugDescription)")
    }

    // A fence indented two spaces drops up to two columns of indent from
    // each body line; a tab is partly consumed and what is left stays.
    @Test func aFenceBodyLineLedByATabKeepsItsText() {
        let html = Markdown.render("  ```\n\tx\n  ```\n")
        #expect(code(html) == "  x\n", "got \(html.debugDescription)")
    }

    // List item continuation lines indented with a tab belong to the item
    // and keep their text.
    @Test func aListContinuationLedByATabKeepsItsText() {
        let html = Markdown.render("- a\n\tb\n")
        #expect(html.contains("b"), "got \(html.debugDescription)")
        #expect(html.contains("a\nb"), "got \(html.debugDescription)")
    }

    @Test func aNestedItemIndentedByATabKeepsItsText() {
        let html = Markdown.render("- a\n\t- nested\n")
        #expect(html.contains("nested"), "got \(html.debugDescription)")
        #expect(html.contains("<ul") && html.components(separatedBy: "<ul").count == 3, "got \(html.debugDescription)")
    }

    // Non-ASCII text after the tab must not change what is dropped.
    @Test func aTabThenNonASCIIKeepsTheText() {
        let html = Markdown.render("\tétoile\n")
        #expect(code(html) == "étoile\n", "got \(html.debugDescription)")
    }
}

/// Official CommonMark 0.31.2 §2.2 Tabs examples 1–11. The renderer adds
/// `data-line` attributes, so these check the visible text and structure,
/// not byte-identical CommonMark HTML.
@Suite struct MarkdownTabsSpecTests {
    private func code(_ html: String) -> String {
        guard let a = html.range(of: "<code>") ?? html.range(of: "<code class=\"language-x\">"),
              let b = html.range(of: "</code>") else { return "no <code> in \(html)" }
        return String(html[a.upperBound..<b.lowerBound])
    }

    // Example 1.
    @Test func spec1TabIndentedCodeKeepsItsText() {
        let html = Markdown.render("\tfoo\tbaz\t\tbim\n")
        #expect(code(html) == "foo\tbaz\t\tbim\n", "got \(html.debugDescription)")
    }

    // Example 2.
    @Test func spec2SpacesThenTabIndentedCodeKeepsItsText() {
        let html = Markdown.render("  \tfoo\tbaz\t\tbim\n")
        #expect(code(html) == "foo\tbaz\t\tbim\n", "got \(html.debugDescription)")
    }

    // Example 3: a tab after non-ASCII text stays a tab, and columns
    // are not measured in characters.
    @Test func spec3TabStopsAreColumnsNotCharacters() {
        let html = Markdown.render("    a\ta\n    ὐ\ta\n")
        #expect(code(html) == "a\ta\nὐ\ta\n", "got \(html.debugDescription)")
    }

    // Example 4: a tab continues a list item as a paragraph.
    @Test func spec4TabContinuesAListItemAsAParagraph() {
        let html = Markdown.render("  - foo\n\n\tbar\n")
        #expect(html.contains("<li"), "got \(html.debugDescription)")
        #expect(html.contains("foo"), "got \(html.debugDescription)")
        #expect(html.contains("bar"), "got \(html.debugDescription)")
        #expect(!html.contains("<pre>"), "got \(html.debugDescription)")
    }

    // Example 5: two tabs; the leftover columns make an indented code block
    // whose text is two spaces plus `bar`.
    @Test func spec5TwoTabsMakeIndentedCodeInAListItem() {
        let html = Markdown.render("- foo\n\n\t\tbar\n")
        #expect(html.contains("foo"), "got \(html.debugDescription)")
        #expect(code(html) == "  bar\n", "got \(html.debugDescription)")
    }

    // Example 6: a tab after `>` is the optional space of a block quote.
    @Test func spec6TabAfterAQuoteMarkerKeepsTheText() {
        let html = Markdown.render(">\tfoo\n")
        #expect(html.contains("<blockquote"), "got \(html.debugDescription)")
        #expect(html.contains("foo"), "got \(html.debugDescription)")
    }

    // Example 7: a tab after `-` is the required space of a list item.
    @Test func spec7TabAfterAListMarkerKeepsTheText() {
        let html = Markdown.render("-\tfoo\n")
        #expect(html.contains("<li"), "got \(html.debugDescription)")
        #expect(html.contains("foo"), "got \(html.debugDescription)")
    }

    // Example 8: a space-indented line and a tab-indented line are one code block.
    @Test func spec8MixedSpaceAndTabIndentedCodeIsOneBlock() {
        let html = Markdown.render("    foo\n\tbar\n")
        #expect(code(html) == "foo\nbar\n", "got \(html.debugDescription)")
    }

    // Example 9: a tab starts a third nested list.
    @Test func spec9TabNestsAThirdList() {
        let html = Markdown.render(" - foo\n   - bar\n\t - baz\n")
        #expect(html.contains("foo") && html.contains("bar") && html.contains("baz"), "got \(html.debugDescription)")
        #expect(html.components(separatedBy: "<ul").count == 4, "got \(html.debugDescription)")
    }

    // Example 10: a tab after `#` is the required space of a heading.
    @Test func spec10TabAfterAHeadingMarkerKeepsTheText() {
        let html = Markdown.render("#\tFoo\n")
        #expect(html.contains("<h1"), "got \(html.debugDescription)")
        #expect(html.contains("Foo"), "got \(html.debugDescription)")
        #expect(!html.contains("#"), "got \(html.debugDescription)")
    }

    // Example 11: tabs between `*` still make a thematic break.
    @Test func spec11TabsInAThematicBreak() {
        let html = Markdown.render("*\t*\t*\t\n")
        #expect(html.contains("<hr"), "got \(html.debugDescription)")
    }
}
