import Foundation
import Testing
@testable import CedricCore

/// Reflow Paragraph must not open a continuation line on a word Markdown
/// would read as a block marker. Widths below are display columns; 10 is the
/// narrowest column `reflow` honors.
@Suite(.offPool) struct Astra316ReflowBlockMarkerTests {
    func lines(_ s: String) -> [String] {
        var l = s.components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l
    }

    /// The words, in order, with line breaks turned back into single spaces.
    func words(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).joined(separator: " ")
    }

    // FIX: a ">" word must not open a continuation line.
    @Test func astra316GreaterThanNeverStartsALine() {
        // "rate requests" is 13 columns, so ">" is the first word that does not fit.
        let columns = 13
        let text = "rate requests > 50 per second"
        let out = HardWrap.reflow(text, columns: columns)
        #expect(out == "rate requests >\n50 per second", "\(out)")
        #expect(lines(out).allSatisfy { !$0.hasPrefix(">") })
        #expect(words(out) == text)
    }

    // FIX: a lone "-", "+", or "*" must not open a continuation line.
    @Test func astra316BulletMarkersNeverStartALine() {
        // "alpha beta" fills 10 columns, so the bullet is the next break.
        let columns = 10
        for bullet in ["-", "+", "*"] {
            let text = "alpha beta \(bullet) gamma delta"
            let out = HardWrap.reflow(text, columns: columns)
            #expect(out == "alpha beta \(bullet)\ngamma\ndelta", "\(bullet): \(out)")
            #expect(lines(out).allSatisfy { !$0.hasPrefix(bullet) })
            #expect(words(out) == text)
        }
    }

    // FIX: "2." and "10)" must not open a continuation line.
    @Test func astra316NumberedMarkersNeverStartALine() {
        // "alpha beta" fills 10 columns; "2." (2) and "10)" (3) do not fit.
        let columns = 10
        for marker in ["2.", "10)"] {
            let text = "alpha beta \(marker) gamma delta"
            let out = HardWrap.reflow(text, columns: columns)
            #expect(out == "alpha beta \(marker)\ngamma\ndelta", "\(marker): \(out)")
            #expect(lines(out).allSatisfy { !$0.hasPrefix(marker) })
            #expect(words(out) == text)
        }
    }

    // FIX: a lone "##" must not open a continuation line.
    @Test func astra316HashRunNeverStartsALine() {
        // "alpha beta" fills 10 columns, so "##" (2) is the next break.
        let columns = 10
        let text = "alpha beta ## gamma delta"
        let out = HardWrap.reflow(text, columns: columns)
        #expect(out == "alpha beta ##\ngamma\ndelta", "\(out)")
        #expect(lines(out).allSatisfy { !$0.hasPrefix("#") })
        #expect(words(out) == text)
    }

    // FIX: "---", "===", and "```js" must not open a continuation line.
    @Test func astra316RuleFenceAndSetextWordsNeverStartALine() {
        // "alpha beta" fills 10 columns. Each marker is wider than the room left,
        // and the following word does not fit beside it, so it would sit alone.
        let columns = 10
        let cases = ["---", "===", "```js"]
        for word in cases {
            let text = "alpha beta \(word) sentence end"
            let out = HardWrap.reflow(text, columns: columns)
            #expect(out == "alpha beta \(word)\nsentence\nend", "\(word): \(out)")
            #expect(lines(out).allSatisfy { !$0.hasPrefix(word) })
            #expect(words(out) == text)
        }
    }

    // GUARD: "#tag", "a-b", "-5", "3.5", "1.5", "50.", and "*bold*" still wrap.
    @Test func astra316OrdinaryWordsThatLookLikeMarkersStillWrap() {
        // Same 10-column break as the fixes: "alpha beta" fills the line.
        // "50." is two digits and a period, so it is an ordered marker and
        // stays on the first line. The others are not markers.
        let columns = 10
        let wrapping = ["#tag", "a-b", "-5", "3.5", "1.5", "*bold*"]
        for word in wrapping {
            let text = "alpha beta \(word) zz"
            let out = HardWrap.reflow(text, columns: columns)
            #expect(out == "alpha beta\n\(word) zz", "\(word): \(out)")
            #expect(lines(out).dropFirst().first?.hasPrefix(word) == true, "\(word)")
        }
        let fifty = "alpha beta 50. zz"
        let out = HardWrap.reflow(fifty, columns: columns)
        #expect(out == "alpha beta 50.\nzz", "\(out)")
        #expect(lines(out).allSatisfy { !$0.hasPrefix("50.") })
        #expect(words(out) == fifty)
    }

    // GUARD: a real list item keeps its marker and its hanging indent.
    @Test func astra316AListItemKeepsItsOwnMarkerAndWrapsUnderIt() {
        // 10 is the narrowest column. "aaaa" fits after "- "; each later word does not.
        // "plain line" is 10 columns and has no marker, so it stays one line.
        let columns = 10
        let text = "- aaaa bbbb cccc dddd eeee\n\nplain line\n"
        let out = HardWrap.reflow(text, columns: columns)
        #expect(out == "- aaaa\n  bbbb\n  cccc\n  dddd\n  eeee\n\nplain line\n")
        let ls = lines(out)
        #expect(ls.first?.hasPrefix("- ") == true)
        #expect(ls.dropFirst().prefix(4).allSatisfy { $0.hasPrefix("  ") })
        #expect(ls.last == "plain line")
    }
}
