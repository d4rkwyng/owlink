import Foundation
import Testing
@testable import CedricCore

/// The image alt-text fix must not break the image link.
/// Hints come through the real rules, with style tips on, as in OwlExplainTidyTests.
@Suite struct ImageAltFixTests {
    static let style = OwlDocumentFacts(styleTips: true)

    func find(_ text: String) -> OwlHint? {
        OwlLanguageRulesTests.check(text, language: "markdown", fileName: "a.md", facts: Self.style)
            .first { $0.id == MarkdownRules.imageAltID }
    }

    /// A hint without a fix fails the test instead of crashing the run.
    func apply(_ h: OwlHint, to text: String) throws -> String {
        (text as NSString).replacingCharacters(in: try #require(h.range), with: try #require(h.replacement))
    }

    /// ] in the file name (inlineLink matches a]b.png) closes the alt early.
    @Test func astra739ClosingBracket_FIX() throws {
        let link = "![](a]b.png)"
        let h = try #require(find(link + "\n"))
        #expect(h.replacement == nil)
        #expect(h.kind == .tip)
        #expect(h.range == NSRange(location: 0, length: (link as NSString).length))
    }

    /// [ in the file name (inlineLink matches a[b.png) opens a nested link that takes the destination.
    @Test func astra739OpeningBracket_FIX() throws {
        let link = "![](a[b.png)"
        let h = try #require(find(link + "\n"))
        #expect(h.replacement == nil)
        #expect(h.kind == .tip)
        #expect(h.range == NSRange(location: 0, length: (link as NSString).length))
    }

    /// A backslash in the file name (inlineLink matches a\b.png) can escape the ] that closes the alt.
    @Test func astra739Backslash_FIX() throws {
        let link = #"![](a\b.png)"#
        let h = try #require(find(link + "\n"))
        #expect(h.replacement == nil)
        #expect(h.kind == .tip)
        #expect(h.range == NSRange(location: 0, length: (link as NSString).length))
    }

    /// A backtick in the file name (inlineLink matches a`b.png) pairs with the one in the destination and swallows ](.
    @Test func astra739Backtick_FIX() throws {
        let link = "![](a`b.png)"
        let h = try #require(find(link + "\n"))
        #expect(h.replacement == nil)
        #expect(h.kind == .tip)
        #expect(h.range == NSRange(location: 0, length: (link as NSString).length))
    }

    /// A plain name with hyphens and underscores still gets today's fixed text.
    @Test func astra739PlainName_GUARD() throws {
        let text = "![](my-file_name.png)\n"
        let h = try #require(find(text))
        #expect(h.kind == .fix)
        #expect(h.replacement == "![my file name](")
        #expect(try apply(h, to: text) == "![my file name](my-file_name.png)\n")
    }

    /// Brackets only in a directory are not the alt, so img[1]/logo.png still becomes "logo".
    @Test func astra739DirectoryBrackets_GUARD() throws {
        let text = "![](img[1]/logo.png)\n"
        let h = try #require(find(text))
        #expect(h.kind == .fix)
        #expect(h.replacement == "![logo](")
        #expect(try apply(h, to: text) == "![logo](img[1]/logo.png)\n")
    }

    /// Parentheses in the file name are safe in the alt, so photo(1).png still gets the fix.
    @Test func astra739Parentheses_GUARD() throws {
        let text = "![](photo(1).png)\n"
        let h = try #require(find(text))
        #expect(h.kind == .fix)
        #expect(h.replacement == "![photo(1)](")
        #expect(try apply(h, to: text) == "![photo(1)](photo(1).png)\n")
    }

    /// An unsafe name still produces the hint; the rule does not go quiet.
    @Test func astra739UnsafeStillHints_GUARD() throws {
        let h = try #require(find("![](a]b.png)\n"))
        #expect(h.title == "An image without alt text. Describe it?")
        #expect(h.detail?.hasPrefix("Screen readers read the alt text out") == true)
    }

    /// $ in the file name pairs as math before links and swallows ]( once it is the alt.
    @Test func astra739Dollar_FIX() throws {
        let link = "![](price$tag.png)"
        let h = try #require(find(link + "\n"))
        #expect(h.replacement == nil)
        #expect(h.kind == .tip)
        #expect(h.range == NSRange(location: 0, length: (link as NSString).length))
    }

    /// < in a parenthesized file name (inlineLink matches a(<?x).png) lets <? … ?> swallow ](.
    @Test func astra739LessThan_FIX() throws {
        let link = #"![](a(<?x).png "?>")"#
        let h = try #require(find(link + "\n"))
        #expect(h.replacement == nil)
        #expect(h.kind == .tip)
        #expect(h.range == NSRange(location: 0, length: (link as NSString).length))
    }

    /// With math on, $ pairs before links: the empty alt is still an image, and the filled alt is not.
    @Test func astra739DollarBreaksRendering_GUARD() {
        var options = Markdown.Options()
        options.math = true
        let original = Markdown.render("![](price$tag.png)", options: options)
        let filled = Markdown.render("![price$tag](price$tag.png)", options: options)
        #expect(original.contains("<img"), "got \(original)")
        #expect(!filled.contains("<img"), "got \(filled)")
    }
}
