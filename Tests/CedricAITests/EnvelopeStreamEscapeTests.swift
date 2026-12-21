import Foundation
import Testing
@testable import CedricAI

/// The answer string inside a streaming envelope. Backslash-b and
/// backslash-f are backspace (U+0008) and form feed (U+000C). An escape
/// cut in half waits. The other escapes stay as they are, and a carriage
/// return is still dropped.
@Suite struct EnvelopeStreamEscapeTests {
    @Test func envelopeStreamBackspaceAndFormFeedDecode_FIX() {
        let raw = #"{"answer":"a\bb\fc"}"#
        #expect(EnvelopeStreamParser.partialAnswer(raw) == "a\u{08}b\u{0C}c")
    }

    /// The first piece ends on the lone backslash; the next starts with b.
    /// Nothing stands in for the escape until the letter arrives.
    @Test func envelopeStreamSplitEscapeWaitsThenDecodes_FIX() {
        var parser = EnvelopeStreamParser()
        let beforeLetter = parser.add(#"{"answer":"x\"#)
        let letter = parser.add(#"b"}"#)
        #expect(beforeLetter == "x")
        #expect(letter == "\u{08}")
        #expect(beforeLetter + letter == "x\u{08}")
    }

    /// Newline, tab, quote, backslash, slash, and A stay on the old path.
    /// Backslash-r is still dropped.
    @Test func envelopeStreamOtherEscapesUnchanged_GUARD() {
        let raw = #"{"answer":"A\n\t\"\\\/\r\A"}"#
        let expected = "A" + "\n" + "\t" + "\"" + "\\" + "/" + "A"
        #expect(EnvelopeStreamParser.partialAnswer(raw) == expected)
    }

    /// The finished parse and the stream's final partial answer agree.
    /// `OwlJSON.parse` uses JSONSerialization, which already decodes
    /// backslash-b and backslash-f, so this fails until the stream does too.
    @Test func envelopeStreamBackspaceMatchesFinalParse_FIX() {
        let raw = #"{"answer":"a\bb\fc"}"#
        var parser = EnvelopeStreamParser()
        _ = parser.add(raw)
        let streamed = EnvelopeStreamParser.partialAnswer(parser.raw)
        guard case .answer(let parsed)? = EnvelopeStreamParser.parse(parser.raw) else {
            Issue.record("expected an answer")
            return
        }
        #expect(parsed == streamed)
    }
}
