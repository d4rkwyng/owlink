import Foundation
import Testing
@testable import CedricCore

/// astra-323 guards: `normalizeLabel` also matches collapsed reference links
/// and footnote labels. Shortcut and full reference links are covered elsewhere.
@Suite struct Astra323GuardTests {
    /// GUARD: `[Foo][]` resolves to a definition written `[foo]`.
    @Test func astra323CollapsedFooMatchesLowercaseDefinition() {
        #expect(md("[Foo][]\n\n[foo]: http://x") == "<p><a href=\"http://x\">Foo</a></p>\n")
    }

    /// GUARD: `[FILE][]` matches `[file]` regardless of the current locale.
    /// Unicode case fold maps ASCII I to i. `normalizeLabel` pins
    /// `en_US_POSIX` because a Turkish locale maps I to dotless ı, and a
    /// locale-following fold would then miss `[file]`.
    @Test func astra323CollapsedFileMatchesLowercaseDefinition() {
        #expect(md("[FILE][]\n\n[file]: http://x") == "<p><a href=\"http://x\">FILE</a></p>\n")
    }

    /// GUARD: a collapsed `[STRASSE][]` resolves to a `[straße]` definition.
    /// CommonMark case fold maps ß to ss, so the labels are one key. This
    /// already matched before the `en_US_POSIX` pin.
    @Test func astra323CollapsedStrasseMatchesSharpSDefinition() {
        #expect(md("[STRASSE][]\n\n[straße]: http://x") == "<p><a href=\"http://x\">STRASSE</a></p>\n")
    }

    /// GUARD: `[^Note]` against `[^note]: text`. Pinned to the renderer's
    /// current footnote label case (ASCII case matches, and the note is emitted).
    @Test func astra323FootnoteNoteMatchesLowercaseDefinition() {
        #expect(md("[^Note]\n\n[^note]: text") == "<p><sup class=\"footnote-ref\"><a href=\"#fn-note\" id=\"fnref-note\">1</a></sup></p>\n"
            + "<section class=\"footnotes\">\n<hr>\n<ol>\n<li id=\"fn-note\">\n"
            + "<p>text <a href=\"#fnref-note\" class=\"footnote-backref\">↩</a></p>\n"
            + "</li>\n</ol>\n</section>\n")
    }

    /// GUARD: a diacritic is not folded away, so `[cafe][]` does not match `[café]`.
    @Test func astra323CollapsedCafeDoesNotMatchAccentedDefinition() {
        #expect(md("[cafe][]\n\n[café]: http://x") == "<p>[cafe][]</p>\n")
    }

    /// GUARD: a diacritic is not folded away, so `[^cafe]` does not match `[^café]`.
    @Test func astra323FootnoteCafeDoesNotMatchAccentedDefinition() {
        #expect(md("[^cafe]\n\n[^café]: text") == "<p>[^cafe]</p>\n")
    }
}
