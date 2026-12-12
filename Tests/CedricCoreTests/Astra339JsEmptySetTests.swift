import Foundation
import Testing
@testable import CedricCore

/// astra-339: JavaScript literals close [] and [^]. Other patterns stay as they are.
@Suite struct Astra339JsEmptySetTests {
    // FIX: /[^]/g is any character, and the set is closed.
    @Test func astra339JsAnyCharacterSetHasNoWarning() {
        let e = RegexExplain.explain("/[^]/g")
        #expect(e.warnings.isEmpty)
        #expect(e.parts.contains { $0.token == "[^]" && $0.meaning.contains("any character") })
    }

    // FIX: /[]/ matches nothing, and the set is closed.
    @Test func astra339JsEmptySetMatchesNothing() {
        let e = RegexExplain.explain("/[]/")
        #expect(e.warnings.isEmpty)
        #expect(e.parts.contains { $0.token == "[]" && $0.meaning.contains("never matches") })
    }

    // FIX: characters after a JavaScript [^] are their own parts.
    @Test func astra339ParsingContinuesAfterTheJsSet() {
        let e = RegexExplain.explain("/a[^]b/")
        #expect(e.warnings.isEmpty)
        #expect(e.parts.map(\.token) == ["a", "[^]", "b"])
    }

    // GUARD: with no slashes, a ] right after [ is a member of a closed set.
    @Test func astra339NonLiteralBracketFirstStaysLiteral() {
        let e = RegexExplain.explain("[]abc]")
        #expect(e.warnings.isEmpty)
        #expect(e.parts.map(\.token) == ["[]abc]"])
        #expect(e.parts.first?.meaning == "one character of: “]”, “a”, “b”, “c”")
    }

    // GUARD: a bare [^] and an unclosed /[a/ still warn that the set is never closed.
    @Test func astra339BareCaretBracketStillWarnsAndUnclosedLiteralSetStillWarns() {
        let neverClosed = "A [ set is never closed: this pattern doesn’t compile."
        #expect(RegexExplain.explain("[^]").warnings == [neverClosed])
        #expect(RegexExplain.explain("/[a/").warnings == [neverClosed])
    }
}
