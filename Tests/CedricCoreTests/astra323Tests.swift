import Foundation
import Testing
@testable import CedricCore

/// astra-323: reference labels match after Unicode case folding, so ß matches ss.
@Suite struct Astra323ReferenceLabelTests {
    /// FIX: `[STRASSE]` resolves to a definition written with ß.
    @Test func astra323StrasseShortcutMatchesSharpSDefinition() {
        #expect(md("[STRASSE]\n\n[Straße]: http://x") == "<p><a href=\"http://x\">STRASSE</a></p>\n")
    }

    /// FIX: `[Straße]` resolves to a definition written with ss.
    @Test func astra323SharpSShortcutMatchesStrasseDefinition() {
        #expect(md("[Straße]\n\n[STRASSE]: http://x") == "<p><a href=\"http://x\">Straße</a></p>\n")
    }

    /// FIX: a full reference `[text][STRASSE]` uses the folded label.
    @Test func astra323FullReferenceMatchesSharpSDefinition() {
        #expect(md("[text][STRASSE]\n\n[Straße]: http://x") == "<p><a href=\"http://x\">text</a></p>\n")
    }

    /// FIX: capital sharp s (U+1E9E) folds to ss, so `[GROẞ]` matches `[gross]`.
    @Test func astra323CapitalSharpSMatchesGrossDefinition() {
        let label = "GRO\u{1E9E}"
        #expect(md("[\(label)]\n\n[gross]: http://x") == "<p><a href=\"http://x\">\(label)</a></p>\n")
    }

    /// GUARD: ASCII case still matches.
    @Test func astra323FooStillMatchesLowercaseDefinition() {
        #expect(md("[Foo]\n\n[foo]: u") == "<p><a href=\"u\">Foo</a></p>\n")
    }

    /// GUARD: an accent is not folded away, so café does not match cafe.
    @Test func astra323AccentedLabelDoesNotMatchUnaccentedDefinition() {
        #expect(md("[café]\n\n[cafe]: u") == "<p>[café]</p>\n")
    }

    /// GUARD: inner runs of spaces still collapse to one space for the match.
    @Test func astra323InnerWhitespaceStillCollapses() {
        #expect(md("[a   b]\n\n[a b]: u") == "<p><a href=\"u\">a   b</a></p>\n")
    }

    /// GUARD: a label with no definition stays plain text.
    @Test func astra323UnmatchedLabelStaysPlainText() {
        #expect(md("[missing]\n\n[other]: u") == "<p>[missing]</p>\n")
    }
}
