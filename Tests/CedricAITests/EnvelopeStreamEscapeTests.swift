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
    @Test func envelopeStreamOtherEscapesUnchanged_GUARD() {
        let raw = #"{"answer":"A\n\t\"\\\/\r\A"}"#
        let expected = "A" + "\n" + "\t" + "\"" + "\\" + "/" + "\r" + "A"
        #expect(EnvelopeStreamParser.partialAnswer(raw) == expected)
    }

    /// grok18-01: a carriage return, and an emoji written as two escapes, were missing until the answer ended. Every
    /// split of the reply gives the finished parse's text, piece by piece.
    @Test(arguments: [#"{"answer":"one\r\ntwo\rthree"}"#, #"{"answer":"a \ud83d\ude00 b"}"#, #"{"answer":"\ud83d\udc68\u200d\ud83d\udc69 end"}"#])
    func everySplitStreamsTheFinishedAnswer(_ raw: String) {
        guard case .answer(let parsed)? = EnvelopeStreamParser.parse(raw) else { Issue.record("expected an answer"); return }
        for cut in 0...raw.count {
            var parser = EnvelopeStreamParser()
            var streamed = parser.add(String(raw.prefix(cut)))
            streamed += parser.add(String(raw.dropFirst(cut)))
            #expect(Array(streamed.unicodeScalars) == Array(parsed.unicodeScalars), "cut at \(cut)")
        }
        // One character at a time.
        var parser = EnvelopeStreamParser()
        var all = ""
        for c in raw { all += parser.add(String(c)) }
        #expect(Array(all.unicodeScalars) == Array(parsed.unicodeScalars))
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
