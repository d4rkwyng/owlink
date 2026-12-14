import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra312bEscapedBacktickTests {
    func t(_ style: MarkdownFormat.Style, _ s: String) -> String? {
        let (x, sel) = caretText(s)
        return shown(x, MarkdownFormat.toggle(style, in: x, selection: sel))
    }

    // FIX: a backslash-backtick is literal, so italic merges the pair.
    @Test func astra312bEscapedBackticksAreNotACodeSpanForItalic() {
        #expect(t(.italic, "‸a \\`b *c* d\\` e‸") == "*‸a \\`b c d\\` e‸*")
    }

    // FIX: a backslash-backtick is literal, so bold merges the pair.
    @Test func astra312bEscapedBackticksAreNotACodeSpanForBold() {
        #expect(t(.bold, "‸a \\`b **c** d\\` e‸") == "**‸a \\`b c d\\` e‸**")
    }

    // GUARD: an even run of backslashes leaves the backtick able to open a span.
    @Test func astra312bDoubleBackslashBeforeABacktickStillOpensASpan() {
        #expect(t(.italic, "‸a \\\\`b *c* d` e‸") == "*‸a \\\\`b *c* d` e‸*")
    }

    // GUARD: an ordinary code span still protects its asterisks.
    @Test func astra312bAnOrdinaryCodeSpanStillProtectsItsAsterisks() {
        #expect(t(.italic, "‸use `a*b*c` here‸") == "*‸use `a*b*c` here‸*")
    }

    // GUARD: a backslash before the closing backtick still closes the span.
    @Test func astra312bBackslashBeforeTheClosingBacktickStillCloses() {
        #expect(t(.italic, "‸`a\\` and *b*‸") == "*‸`a\\` and b‸*")
    }
}
