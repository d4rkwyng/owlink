import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra312CodeSpanEmphasisTests {
    func t(_ style: MarkdownFormat.Style, _ s: String) -> String? {
        let (x, sel) = caretText(s)
        return shown(x, MarkdownFormat.toggle(style, in: x, selection: sel))
    }

    // FIX: italic over a code span keeps the asterisks inside it.
    @Test func astra312ItalicOverACodeSpanKeepsItsAsterisks() {
        #expect(t(.italic, "‸use `a*b*c` here‸") == "*‸use `a*b*c` here‸*")
    }

    // FIX: bold over a code span keeps the double asterisks inside it.
    @Test func astra312BoldOverACodeSpanKeepsItsDoubleAsterisks() {
        #expect(t(.bold, "‸use `a**b**c` here‸") == "**‸use `a**b**c` here‸**")
    }

    // FIX: a pair outside a code span still merges; the span keeps its asterisks.
    @Test func astra312RealPairOutsideStillMergesNextToACodeSpan() {
        #expect(t(.italic, "‸x *y* `a*b*c`‸") == "*‸x y `a*b*c`‸*")
    }

    // GUARD: italic still merges a pair inside the selection.
    @Test func astra312ItalicStillMergesAPairInsideTheSelection() {
        #expect(t(.italic, "‸a *b* c‸") == "*‸a b c‸*")
    }

    // GUARD: bold still merges a pair inside the selection.
    @Test func astra312BoldStillMergesAPairInsideTheSelection() {
        #expect(t(.bold, "‸a **b** c‸") == "**‸a b c‸**")
    }

    // GUARD: an unclosed backtick is not a code span, so the pair still merges.
    @Test func astra312AnUnclosedBacktickIsNotACodeSpan() {
        #expect(t(.italic, "‸a `b *c* d‸") == "*‸a `b c d‸*")
    }
}
