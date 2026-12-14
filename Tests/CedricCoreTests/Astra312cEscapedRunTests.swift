import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra312cEscapedRunTests {
    func t(_ style: MarkdownFormat.Style, _ s: String) -> String? {
        let (x, sel) = caretText(s)
        return shown(x, MarkdownFormat.toggle(style, in: x, selection: sel))
    }

    // FIX: a backslash escapes one backtick, so the rest of the run can open a span.
    @Test func astra312cEscapedFirstBacktickLeavesTheRestOfTheRunAbleToOpenASpan() {
        #expect(t(.italic, "‸\\``a *b* c`‸") == "*‸\\``a *b* c`‸*")
    }

    // FIX: the same leftover one-backtick span keeps a bold pair.
    @Test func astra312cBoldVariant() {
        #expect(t(.bold, "‸\\``a **b** c`‸") == "**‸\\``a **b** c`‸**")
    }

    // FIX: three backticks after a backslash leave a two-backtick span.
    @Test func astra312cLongerRunAfterTheEscape() {
        #expect(t(.italic, "‸\\```a *b* c``‸") == "*‸\\```a *b* c``‸*")
    }

    // GUARD: an unclosed leftover backtick is not a span, so the pair merges.
    @Test func astra312cUnclosedRestOfTheRunIsNotASpan() {
        #expect(t(.italic, "‸\\``a *b* c‸") == "*‸\\``a b c‸*")
    }

    // GUARD: two backslashes leave a real two-backtick run, so the pair stays.
    @Test func astra312cDoubleBackslashBeforeADoubleRunStillOpensASpan() {
        #expect(t(.italic, "‸\\\\``a *b* c``‸") == "*‸\\\\``a *b* c``‸*")
    }
}
