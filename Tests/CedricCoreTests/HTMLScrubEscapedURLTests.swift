import Foundation
import Testing
@testable import CedricCore

/// Network off must neutralize a CSS url token whose name is written with
/// escapes (`u\72l(` is `url(` to WebKit). The base scrubber matches only a
/// literal `url(`. Contexts with no backslash stay on that path. In a style
/// attribute a character reference that is one backslash (`&#92;`, `&bsol;`)
/// is that same escape: the browser decodes it before CSS parsing.
@Suite struct HTMLScrubEscapedURLTests {
    /// Both Network-off entry points. The whole token, through its `)`, becomes `none`.
    private func expectNeutralized(_ html: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for out in [HTMLScrub.noScriptNoRemote(html), HTMLScrub.noScriptNoRemoteKeepingLinks(html)] {
            #expect(!out.contains("example.org"), "\(out)", sourceLocation: sourceLocation)
            #expect(!out.lowercased().contains("url("), "\(out)", sourceLocation: sourceLocation)
            #expect(out.contains("none"), "\(out)", sourceLocation: sourceLocation)
        }
    }

    private func expectBoth(_ html: String, _ want: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(HTMLScrub.noScriptNoRemote(html) == want, "\(HTMLScrub.noScriptNoRemote(html))", sourceLocation: sourceLocation)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == want, "\(HTMLScrub.noScriptNoRemoteKeepingLinks(html))", sourceLocation: sourceLocation)
        expectNeutralized(html, sourceLocation: sourceLocation)
    }

    /// Both Network-off entry points give exactly `want`, and no remote host is left.
    private func expectDropped(_ html: String, _ want: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for out in [HTMLScrub.noScriptNoRemote(html), HTMLScrub.noScriptNoRemoteKeepingLinks(html)] {
            #expect(out == want, "\(out)", sourceLocation: sourceLocation)
            #expect(!out.contains("example.org"), "\(out)", sourceLocation: sourceLocation)
        }
    }

    // FIX: `u\72l(` is an ident whose value is `url` (hex 72 is `r`) followed by `(`.
    // CSS Syntax §4.3.4 consumes a url token. The base scrubber leaves it.
    @Test func escapedURLInStyleBody_FIX() {
        let html = #"<style>p { background:u\72l(http://example.org/a) }</style>"#
        expectBoth(html, "<style>p { background:none }</style>")
    }

    // FIX: the same token in a double-quoted style attribute. The style context
    // is that start tag, not the element's text.
    @Test func escapedURLInDoubleQuotedStyleAttribute_FIX() {
        let html = #"<p style="background:u\72l(http://example.org/a)">text</p>"#
        expectBoth(html, #"<p style="background:none">text</p>"#)
    }

    // FIX: the same token in a single-quoted style attribute.
    @Test func escapedURLInSingleQuotedStyleAttribute_FIX() {
        let html = #"<p style='background:u\72l(http://example.org/a)'>text</p>"#
        expectBoth(html, "<p style='background:none'>text</p>")
    }

    // FIX: each spelling is a CSS ident whose value is `url` (ASCII case-insensitive)
    // followed by `(`, so §4.3.4 consumes a url token. A hex escape is 1 to 6 hex
    // digits plus one optional whitespace; any other non-newline character after
    // `\` is that one character. The base scrubber matches none of these.
    //
    // `\75rl(` — `\75` is U+0075 `u`, then literal `r` and `l`.
    // `\000075rl(` — six hex digits, the maximum, still U+0075, then `r` and `l`.
    // `\75 rl(` — the space is the hex escape's one optional whitespace, not part of the value.
    // `u\52 L(` — `\52` is U+0052 `R`; the space ends that hex escape; `L` is the third piece.
    // `\55\52\4c(` — `\55` is `U`, `\52` is `R`, `\4c` is `L` (U+004C). Value "URL".
    // `u\rl(` — `r` is not a hex digit, so `\r` is an identity escape of `r`, between literal `u` and `l`.
    @Test func escapedIdentSpellingsAreURLTokens_FIX() {
        let tokens = [
            #"\75rl(http://example.org/a)"#,
            #"\000075rl(http://example.org/a)"#,
            #"\75 rl(http://example.org/a)"#,
            #"u\52 L(http://example.org/a)"#,
            #"\55\52\4c(http://example.org/a)"#,
            #"u\rl(http://example.org/a)"#,
        ]
        for token in tokens {
            expectBoth("<style>p { background:\(token) }</style>", "<style>p { background:none }</style>")
        }
    }

    // GUARD: `\url(` is ident `url` too (`\u` is an identity escape: `u` is not a
    // hex digit and not a newline). The base pass already replaces the literal
    // `url(...)` part, leaving `\none`, which is a harmless ident (`\n` is an
    // identity escape of `n`) that loads nothing. Same result on base and tip.
    @Test func backslashBeforeLiteralURLIsAlreadyNeutralized_GUARD() {
        let html = #"<style>p { background:\url(http://example.org/a) }</style>"#
        let want = #"<style>p { background:\none }</style>"#
        #expect(HTMLScrub.noScriptNoRemote(html) == want)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == want)
    }

    // FIX: the context contains a backslash, so the whole url token is neutralized,
    // including an escape that sits in the argument rather than the name. Not decoded.
    @Test func escapedCharacterInsideURLArgument_FIX() {
        expectBoth(#"<style>p { background:url(h\74tp://example.org/a) }</style>"#,
                   "<style>p { background:none }</style>")
        expectBoth(#"<style>p { background:url("\68ttp://example.org/a") }</style>"#,
                   "<style>p { background:none }</style>")
    }

    // FIX: `@import` plus an escaped url, an `@import` string whose URL is escaped,
    // and an escaped spelling of the keyword (`\69` is `i`). The semicolon stays;
    // the reference, through the closing `)` or the closing quote, becomes `none`.
    @Test func escapedImportForms_FIX() {
        expectBoth(#"<style>@import u\72l(http://example.org/a);</style>"#,
                   "<style>none;</style>")
        expectBoth(#"<style>@import "h\74tp://example.org/a";</style>"#,
                   "<style>none;</style>")
        expectBoth(#"<style>@\69mport "http://example.org/a";</style>"#,
                   "<style>none;</style>")
    }

    // FIX: a backslash anywhere in the style context neutralizes every url( there,
    // including a data: or local one the remote pass would have kept. Collateral
    // damage to a legitimate escape in the same context is accepted.
    @Test func backslashNeutralizesLocalURLInTheSameContext_FIX() {
        let html = #"<style>p { content: "\201C"; background:url(data:image/png;base64,AAAA); mask:url(img/a.png) }</style>"#
        let want = #"<style>p { content: "\201C"; background:none; mask:none }</style>"#
        expectBoth(html, want)
    }

    // FIX: an escape that decodes to some other letter still counts as a piece.
    // `\41` is `A`, so the ident is `Arl`, not `url`. Fail closed: neutralized anyway.
    @Test func escapeDecodingToAnotherLetterStillNeutralized_FIX() {
        expectBoth(#"<style>\41rl(http://example.org/a)</style>"#,
                   "<style>none</style>")
    }

    // FIX: every escaped url in one style body, and two in one attribute, become
    // `none`. The text between them is kept exactly.
    @Test func everyEscapedURLInOneContextIsNeutralized_FIX() {
        expectBoth(#"<style>a u\72l(http://example.org/a) mid \75rl(http://example.org/b) end u\52l(http://example.org/c)</style>"#,
                   "<style>a none mid none end none</style>")
        expectBoth(#"<p style="a u\72l(http://example.org/a) mid \75rl(http://example.org/b)">z</p>"#,
                   #"<p style="a none mid none">z</p>"#)
    }

    // FIX: the token is the last bytes of the input. No trailing newline, and the
    // style element has no closing tag, so the style context runs to the end.
    // With a `)`, the token includes it. With no `)`, an unterminated token runs
    // to the end of the context, which is how a browser reads it.
    @Test func escapedURLAtEndOfInput_FIX() {
        expectBoth(#"<style>u\72l(http://example.org/a)"#, "<style>none")
        expectBoth(#"<style>u\72l(http://example.org/a"#, "<style>none")
    }

    // FIX: a double-quoted style attribute. The HTML parser decodes character
    // references before CSS parsing, so each of these is U+005C to WebKit and
    // the token is `url(`. The start tag has no literal U+005C. The decoded text
    // holds a remote url-like token, so the whole `style` attribute is dropped
    // (not rewritten: no offset arithmetic); the rest of the tag stays.
    //
    // `&#92;`, `&#x5c;`, `&#X5C;` and `&#0092;` are numeric references for
    // U+005C (leading zeros are allowed). `&bsol;` is the named one.
    //
    // The form with no semicolon is `&#92` followed by `r`, not by a digit.
    // HTML's decimal character reference state consumes only ASCII digits
    // (U+0030–U+0039). Any other character is a parse error and is
    // reconsumed in the numeric character reference end state, so the
    // reference is 92 and `r` is the next code point. (`&#927` would be
    // U+039F, and that `7` would not be left for CSS.) `x` is not a digit
    // either, but it is a CSS hex digit, so a following `\x` would swallow
    // later hex digits. `r` is not a hex digit, so the decoded CSS is
    // `u\rl(`: `\r` is an identity escape of `r`, then literal `l` and `(`.
    // That is the same url token as the literal `u\rl(` case above.
    @Test func backslashCharacterReferenceInDoubleQuotedStyleAttribute_FIX() {
        let inputs = [
            #"<p style="background:u&#92;72l(http://example.org/a)">text</p>"#,
            #"<p style="background:u&#x5c;72l(http://example.org/a)">text</p>"#,
            #"<p style="background:u&#X5C;72l(http://example.org/a)">text</p>"#,
            #"<p style="background:u&#0092;72l(http://example.org/a)">text</p>"#,
            #"<p style="background:u&#92rl(http://example.org/a)">text</p>"#,
            #"<p style="background:u&bsol;72l(http://example.org/a)">text</p>"#,
        ]
        for html in inputs {
            expectDropped(html, "<p >text</p>")
        }
    }

    // FIX: two entity-backslash tokens and an `&amp;` in one attribute (a
    // backslash plus another reference: the whole attribute goes), and one
    // entity-backslash token in a style body (the decoded text holds a remote
    // token: the body is emptied). A style body is HTML raw text, so a browser
    // would not decode the reference there; it is dropped anyway (fail closed).
    @Test func everyBackslashReferenceInAttributeAndStyleBody_FIX() {
        let html = #"<p style="a u&#92;72l(http://example.org/a) mid u&bsol;72l(http://example.org/b) &amp;">z</p><style>u&#x5c;72l(http://example.org/c)</style>"#
        expectDropped(html, "<p >z</p><style></style>")
    }

    // FIX: the start tag never closes, and the url token has no `)`. The
    // attribute runs through the end of the input and is dropped from its name
    // to there. `&#92;` is the only backslash.
    @Test func backslashReferenceAtEndOfUnclosedTag_FIX() {
        let html = #"<p style="u&#92;72l(http://example.org/a"#
        expectDropped(html, "<p ")
    }

    // GUARD: with Network on and JavaScript off, the iOS preview calls
    // `HTMLScrub.noScript` (`ios/Owlink/PreviewController.swift`: `network ?
    // HTMLScrub.noScript : HTMLScrub.noScriptNoRemoteKeepingLinks`). `noScript`
    // does not scrub CSS, so the escaped url stays byte for byte. This pass is
    // not on that path.
    @Test func networkOnLeavesEscapedCSSByteForByte_GUARD() {
        let html = #"<style>p { background:u\72l(http://example.org/a) }</style>"#
        #expect(HTMLScrub.noScript(html) == html)
    }

    // GUARD: no backslash, so the context stays on today's rule. An unescaped
    // local or data: url( is not remote and is kept byte for byte.
    @Test func unescapedLocalURLWithoutBackslashStays_GUARD() {
        let html = "<style>p { background:url(data:image/png;base64,AAAA); mask:url(img/a.png) }</style>"
        #expect(HTMLScrub.noScriptNoRemote(html) == html)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: CSS Syntax §4.3.12, an ident sequence is only ident code points.
    // `/` is not one, so `u/**/rl` is the ident `u`, then a comment, then the
    // ident `rl`. A comment ends the ident. The `(` does not follow an ident
    // whose value is `url`, so this is not a url token. There is also no
    // backslash, so the fail-closed pass does not run. Left unchanged.
    @Test func commentInsideIdentIsNotAURLToken_GUARD() {
        let html = "<style>p { background:u/**/rl(http://example.org/a) }</style>"
        #expect(HTMLScrub.noScriptNoRemote(html) == html)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: a backslash that is only a string escape, with no url-like token
    // and no @import, is left byte for byte. The fail-closed pass must not
    // rewrite the rest of the declaration.
    @Test func backslashWithoutURLOrImportStays_GUARD() {
        let html = #"<style>p { content: "\201C"; color: red }</style>"#
        #expect(HTMLScrub.noScriptNoRemote(html) == html)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: `&#92;` in a style attribute, but no url-like token and no
    // @import. The reference is not rewritten. The attribute comes back
    // byte for byte. Same on base and tip: the pass emits the original
    // chunk when the scan replaces nothing.
    @Test func backslashReferenceWithoutURLOrImportStays_GUARD() {
        let html = #"<p style="content:'a&#92;b';color:red">text</p>"#
        #expect(HTMLScrub.noScriptNoRemote(html) == html)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: `&amp;` and `&quot;` next to a local `url(`, and no backslash
    // (literal or reference). Nothing to rewrite. Byte for byte on base and tip.
    @Test func ampAndQuotWithLocalURLStayByteForByte_GUARD() {
        let html = #"<p style="background:url(img/a.png);content:&amp;&quot;">text</p>"#
        #expect(HTMLScrub.noScriptNoRemote(html) == html)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: the backslash is in one style context. The local url( is in
    // another start tag that has no backslash, so that tag stays byte for byte.
    @Test func backslashInAnotherContextLeavesLocalURL_GUARD() {
        let html = #"<style>p { content: "\201C" }</style><p style="background:url(img/a.png)">x</p>"#
        #expect(HTMLScrub.noScriptNoRemote(html) == html)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    // GUARD: a remote literal url( is still replaced, as the existing pass does
    // when the context has no backslash.
    @Test func plainRemoteURLIsStillReplaced_GUARD() {
        let html = "<style>p { background:url(http://example.org/a) }</style>"
        let want = "<style>p { background:none }</style>"
        #expect(HTMLScrub.noScriptNoRemote(html) == want)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == want)
    }

    // GUARD: prose outside any tag is not a style context. An escaped url there
    // is text, and both Network-off entry points leave it unchanged.
    @Test func proseOutsideTagsKeepsEscapedURL_GUARD() {
        let html = #"see u\72l(x) later"#
        #expect(HTMLScrub.noScriptNoRemote(html) == html)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
    }

    /// Same measurement as `HTMLScrubLinearTests.workIsLinearOnUnclosedTags`: count
    /// full-pattern attempts (debug builds), not wall-clock time. A wall-clock ratio
    /// moved under load; the attempt count does not. `u\7 ` and `\75rl` never reach
    /// a `(`, so they are not tokens. The first unterminated `url(` runs to the end
    /// of the style context and swallows the rest, so the count stays tiny.
    @Test func escapedURLWorkStaysLinearOnUnclosedPieces_GUARD() {
        #if DEBUG
        let counter = HTMLScrub.AttemptCounter()
        let html = "<style>"
            + String(repeating: "u\\7 ", count: 20_000)
            + String(repeating: "\\75rl", count: 20_000)
            + String(repeating: "url(", count: 20_000)
        _ = HTMLScrub.$fullAttempts.withValue(counter) { HTMLScrub.noScriptNoRemote(html) }
        #expect(counter.count <= 10, "\(counter.count) full-pattern attempts")
        #endif
    }
}
