import Testing
@testable import CedricCore

/// astra-385: inside a character class, `\b` is the backspace character
/// (U+0008). Outside a class it is still a word boundary.
@Suite struct Astra385RegexClassBackspaceTests {
    // FIX: fails on 70bb0a7f. `[\b]` is described as a word boundary.
    @Test func astra385ClassBackspaceIsNotAWordBoundary() {
        let text = RegexExplain.explain(#"[\b]"#).text
        #expect(text.contains("backspace"))
        #expect(!text.contains("word boundary"))
    }

    // FIX: fails on 70bb0a7f. A mixed class still calls `\b` a word boundary.
    @Test func astra385MixedClassBackspaceIsNotAWordBoundary() {
        let text = RegexExplain.explain(#"[a\b]"#).text
        #expect(text.contains("backspace"))
        #expect(!text.contains("word boundary"))
    }

    // GUARD: passes before and after. Both `\b`s outside a class stay word boundaries.
    @Test func astra385WordBoundaryOutsideAClassStaysABoundary() {
        let boundaries = RegexExplain.explain(#"^\bfoo\b$"#).parts.filter { $0.token == #"\b"# }
        #expect(boundaries.count == 2)
        #expect(boundaries.allSatisfy { $0.meaning == "a word boundary" })
    }

    // GUARD: passes before and after. Other escapes inside a class are unchanged.
    @Test func astra385DigitAndWordClassEscapesStay() {
        let text = RegexExplain.explain(#"[\d\w]"#).text
        #expect(text.contains("a digit"))
        #expect(text.contains("a word character"))
    }
}
