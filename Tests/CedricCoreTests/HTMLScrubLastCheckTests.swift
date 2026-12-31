import Foundation
import Testing
@testable import CedricCore

/// The last check on a style context under Network off: what the token rules
/// can't see drops the whole context, and local pictures stay.
@Suite struct HTMLScrubLastCheckTests {
    private static func both(_ html: String) -> [String] {
        [HTMLScrub.noScriptNoRemote(html), HTMLScrub.noScriptNoRemoteKeepingLinks(html)]
    }

    // FIX: the CSS goes as a whole, the element and its text stay.
    @Test(arguments: [
        "background:image-set('http://evil.test/x' 1x)",
        "background:-webkit-image-set('http://evil.test/x' 1x)",
        "background:IMAGE-SET('http://evil.test/x' 1x)",
        "background:cross-fade('http://evil.test/x', red)",
        "background:filter('http://evil.test/x', blur(1px))",
        "background:src('http://evil.test/x')",
        "background:image-\\73 et('http://evil.test/x' 1x)",
        "background:image-set(var(--picture) 1x)",
        "background:url('ht\ttp://evil.test/x')",
        "background:url('\u{1}http://evil.test/x')",
        "background:url('/\t/evil.test/x')",
        "color:red;background:url(http://evil.test/x",
    ])
    func contextThatStillLoadsIsDropped(css: String) {
        for out in Self.both("<p style=\"\(css)\">t</p>") { #expect(out == "<p >t</p>", "\(out.debugDescription)") }
        for out in Self.both("<style>p{\(css)}</style><p>t</p>") { #expect(out == "<style></style><p>t</p>", "\(out.debugDescription)") }
    }

    // FIX: the same with the function's name written with character references (an attribute decodes them).
    @Test func referencesInTheNameAreDecoded() {
        for out in Self.both("<p style=\"background:image-&#115;et('http://evil.test/x' 1x)\">t</p>") { #expect(out == "<p >t</p>") }
        for out in Self.both("<p style=\"background:image-set&lpar;'http://evil.test/x' 1x)\">t</p>") { #expect(out == "<p >t</p>") }
    }

    // FIX: an `@import` whose scheme has a tab in it.
    @Test func importWithATabInTheScheme() {
        for out in Self.both("<style>@import 'ht\ttp://evil.test/x';</style>") { #expect(out == "<style></style>") }
    }

    // FIX: SVG attributes that are CSS.
    @Test func svgAttributes() {
        for out in Self.both("<svg><g cursor=\"image-set('http://evil.test/x' 1x)\"/></svg>") { #expect(out == "<svg><g /></svg>") }
        for out in Self.both("<svg><g mask=\"u&#114;l(http://evil.test/x)\"/></svg>") { #expect(out == "<svg><g /></svg>") }
    }

    // FIX: in SVG a comment, CDATA or an element inside `<style>` can hide its end tag or split a name. Afterwards
    // the first end tag is the real one for a browser too, so what follows is text.
    @Test(arguments: [
        "<!--</style>-->p{background:url(http://evil.test/x)}",
        "<![CDATA[</style>]]>p{background:url(http://evil.test/x)}",
        "<g title='</style>'>p{background:url(http://evil.test/x)}",
        "p{background:u<!---->rl(http://evil.test/x)}",
        "p{background:u<g></g>rl(http://evil.test/x)}",
        "<!<!---->--</style>-->p{background:url(http://evil.test/x)}",
    ])
    func markupInAnSVGStyle(body: String) throws {
        // Where every remote URL is gone from the whole text already, the markup may stay.
        for out in Self.both("<svg><style>\(body)</style></svg>") where out.contains("http") {
            let start = try #require(out.range(of: "<style>")), end = try #require(out.range(of: "</style>"))
            let css = out[start.upperBound..<end.lowerBound]
            #expect(!css.contains("<") && !css.contains("http"), "\(out.debugDescription)")
        }
    }

    // GUARD: what loads nothing from the network stays as written.
    @Test(arguments: [
        "<img src=\"pictures/cat.png\">",
        "<img src=\"data:image/png;base64,AAAA\">",
        "<p style=\"background-image: url(cat.png); color: red\">t</p>",
        "<p style=\"background:url('data:image/png;base64,AAAA')\">t</p>",
        "<p style=\"filter: blur(2px); width: calc(100% - 4px)\">t</p>",
        "<style>@media (max-width: 600px) { p { color: rgb(1, 2, 3) } }</style>",
        "<style><!-- p { color: red } --></style>",
        "<style>p::before { content: '<b>(x)</b>' }</style>",
        "<svg><style>circle { fill: url(#paint) }</style><circle fill=\"url(#paint)\"/></svg>",
        "<p title=\"image-set('a')\">image-set('http://example.org/a')</p>",
    ])
    func localPicturesAndPlainStyleStay(html: String) {
        for out in Self.both(html) { #expect(out == html, "\(out.debugDescription)") }
    }

    // GUARD: linear on text made of the check's own openers.
    @Test func manyOpenersStayQuick() {
        func seconds(_ n: Int) -> Double {
            let html = "<svg><style>" + String(repeating: "url(\t <!", count: n) + "</style></svg>" + "<p style=\"" + String(repeating: "\\69 url( ", count: n) + "\">"
            let t = Date()
            _ = Self.both(html)
            return Date().timeIntervalSince(t)
        }
        _ = seconds(500)
        let small = seconds(4_000), large = seconds(32_000)
        #expect(large < max(small, 0.02) * 40, "8 times the text took \(large / small) times as long")
    }
}
