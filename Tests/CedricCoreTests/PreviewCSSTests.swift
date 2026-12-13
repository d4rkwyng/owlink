import Testing
import CedricCore

@Suite struct PreviewCSSTests {
    @Test func inlineCodeKeepsRemoteURL() {
        let html = Markdown.render("Try `url(https://example.org/a.png)`.", options: .preview)
        #expect(html.contains("<code>url(https://example.org/a.png)</code>"))
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    @Test func fencedCodeAfterStylesheetKeepsRemoteCSS() {
        let css = "@import 'https://example.org/a.css'; p { background: url(//example.org/b) }"
        let code = Markdown.render("```\n\(css)\n```", options: .preview)
        let html = "<STYLE media='screen'>\(css)</STYLE>" + code
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == "<STYLE media='screen'>none; p { background: none }</STYLE>" + code)
    }

    @Test func scrubsAttributesEvenInsideCode() {
        let style = #"<style>p::before { content: '<div title="' }</style>"#
        let html = style + #"<code style="background:url(https://example.org/a)"><svg fill="url(//example.org/b)"></svg></code>"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == style + #"<code style="background:none"><svg fill="none"></svg></code>"#)
    }

    @Test func unclosedStyleStillBlocksRemoteLoads() {
        let html = #"<style>@import "https://example.org/a.css"; p { background:url(local.png) }"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == "<style>none; p { background:url(local.png) }")
    }

    @Test func keepsLinksButDropsRemoteImages() {
        let html = #"<a href="https://example.org"><img src="https://example.org/a.png"></a>"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == #"<a href="https://example.org"><img></a>"#)
    }
}
