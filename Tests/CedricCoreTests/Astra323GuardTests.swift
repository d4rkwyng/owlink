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

    /// GUARD: a collapsed reference still matches ASCII case when the label
    /// is written with SS, and when it is written with ß.
    @Test func astra323CollapsedSsAndSharpSMatchByAsciiCase() {
        #expect(md("[STRASSE][]\n\n[strasse]: http://x") == "<p><a href=\"http://x\">STRASSE</a></p>\n")
        #expect(md("[Straße][]\n\n[straße]: http://x") == "<p><a href=\"http://x\">Straße</a></p>\n")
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
