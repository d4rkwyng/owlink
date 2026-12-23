import Testing
import CedricCore

@Suite struct PreviewCSSTests {
    // GUARD: Network off must scrub all three URL forms in each CSS context.
    @Test(arguments: ["http://example.org/a.png", "https://example.org/a.png", "//example.org/a.png"])
    func blocksRemoteCSSInStylesAttributesAndSVG(url: String) {
        let css = "background:url(\(url))"
        let style = "<style>p { \(css) }</style>"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(style) == "<style>p { background:none }</style>")
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks("<p style=\"\(css)\">text</p>") == #"<p style="background:none">text</p>"#)
        let svg = "<svg><style>circle { fill:url(\(url)) }</style><circle/></svg>"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(svg) == "<svg><style>circle { fill:none }</style><circle/></svg>")
    }

    // GUARD: Both forms of @import must lose the entire remote reference.
    @Test(arguments: ["url(http://example.org/a.css)", #""http://example.org/a.css""#])
    func blocksRemoteImports(target: String) {
        let html = "<style>@import \(target);</style>"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == "<style>none;</style>")
    }

    // FIX: Inline code displays the URL literally.
    @Test(arguments: ["http://example.org/a.png", "https://example.org/a.png"])
    func inlineCodeKeepsRemoteURL(url: String) {
        let html = Markdown.render("Try `url(\(url))`.", options: .preview)
        #expect(html.contains("<code>url(\(url))</code>"))
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // FIX: Scrubbing stops at the uppercase, space-terminated end tag.
    @Test func fencedCodeAfterStylesheetKeepsRemoteCSS() {
        let css = "@import 'https://example.org/a.css'; p { background: url(//example.org/b); mask: url(http://example.org/c) }"
        let code = Markdown.render("```\n\(css)\n```", options: .preview)
        #expect(code.contains("<code>\(css)\n</code>"))
        let html = "<STYLE media='screen'>\(css)</STYLE >" + code
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == "<STYLE media='screen'>none; p { background: none; mask: none }</STYLE >" + code)
    }

    // FIX: Attributes on a style end tag must not extend scrubbing into code.
    @Test func codeAfterStyleEndTagWithAttributesKeepsRemoteURL() {
        let code = "<code>url(http://b.example/y)</code>"
        let html = "<style>@import 'https://a.example/x.css';</style foo='x'>" + code
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == "<style>none;</style foo='x'>" + code)
    }

    // GUARD: Only HTML delimiters can end the style tag name.
    @Test(arguments: ["</style\u{0B}", "</style\u{A0}", "</stylex>"])
    func blocksRemoteURLAfterFalseStyleEnd(content: String) {
        let prefix = "<style>/* \(content) */ p { background:"
        let html = prefix + "url(http://c.example/z) }</style>"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == prefix + "none }</style>")
    }

    // FIX: Plain preformatted text is visible even without a code tag.
    @Test func preTextKeepsRemoteURL() {
        let html = "<pre>background:url(http://example.org/a.png)</pre>"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: Tag-like strings in CSS cannot hide a later remote load.
    @Test(arguments: ["</styl", "<code>"])
    func blocksRemoteURLAfterTagLikeContent(content: String) {
        let prefix = "<style>p::before { content: '\(content)'; background:"
        let html = prefix + "url(http://example.org/a.png) }</STYLE >"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == prefix + "none }</STYLE >")
    }

    // GUARD: A fake start tag in CSS cannot swallow the following real attributes.
    @Test(arguments: ["pre", "code"])
    func scrubsAttributesEvenInsideCode(tag: String) {
        let style = #"<style>p::before { content: '<div title="' }</style>"#
        let html = style + #"<\#(tag) style="background:url(https://example.org/a)"><svg fill="url(//example.org/b)"></svg></\#(tag)>"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == style + #"<\#(tag) style="background:none"><svg fill="none"></svg></\#(tag)>"#)
    }

    // GUARD: An unclosed style body extends to the end of the input.
    @Test func unclosedStyleStillBlocksRemoteLoads() {
        let html = #"<style>@import "https://example.org/a.css"; p { background:url(local.png); mask:url(http://example.org/b) }"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == "<style>none; p { background:url(local.png); mask:none }")
    }

    // PIN (not a privacy GUARD): an unclosed quote in a style end tag. We end the tag at the first
    // '>' and treat what follows as visible text (left alone, like a code sample). The browser ends
    // the style body at "</style " too and reads the rest as end-tag attribute text: it is not CSS to
    // the browser, so nothing loads (runtime probe: ios PreviewNetworkBlockRuntimeTests.
    // testE_networkOn_raw_quotedStyleEndTag_probe, Network on: /q 0 hits, controls fetched). Copilot 2026-12-13 claimed a leak; refuted at runtime (HK-47).
    @Test func quotedStyleEndTagTailIsNotCSS() {
        let html = "<style>a{}</style foo='x>p{background:url(http://example.org/q)}"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: Raw inline HTML can contain active CSS within a Markdown paragraph.
    @Test func blocksStyleInsideMarkdownParagraph() {
        let markdown = "Before <span><style>p { background:url(http://example.org/a) }</style></span> after."
        let html = Markdown.render(markdown, options: .preview)
        #expect(html.contains(">\(markdown)</p>"))
        let scrubbed = HTMLScrub.noScriptNoRemoteKeepingLinks(html)
        #expect(scrubbed.contains(">Before <span><style>p { background:none }</style></span> after.</p>"))
    }

    // FIX: `u\72l(` is an ident whose value is `url` (hex 72 is `r`) followed
    // by `(`. CSS Syntax §4.3.4 consumes a url token.
    @Test func escapedURLTokenIsNeutralized() {
        let html = #"<style>p { background:u\72l(http://example.org/a) }</style>"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == "<style>p { background:none }</style>")
    }

    // GUARD: CSS Syntax §4.3.12, an ident sequence is only ident code points.
    // `/` is not one, so `u/**/rl` is the ident `u`, then a comment, then the
    // ident `rl`. A comment ends the ident. The `(` does not follow an ident
    // whose value is `url`, so this is not a url token. Left unchanged.
    @Test func commentInsideIdentIsNotAURLToken() {
        let html = "<style>p { background:u/**/rl(http://example.org/a) }</style>"
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: A navigable link is preserved while its remote image is removed.
    @Test func keepsLinksButDropsRemoteImages() {
        let html = #"<a href="https://example.org"><img src="https://example.org/a.png"></a>"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == #"<a href="https://example.org"><img></a>"#)
    }
}
