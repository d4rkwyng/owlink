import Foundation
import Testing
@testable import CedricCore

/// AA-02: Reflow Paragraph on a fenced code block that holds blank lines.
/// The editor reflows the blank-delimited paragraph around the caret or
/// selection, so a range that began inside a fence never saw its opening
/// fence and joined the statements.
@Suite(.offPool) struct HardWrapFenceTests {
    /// What the Reflow Paragraph command does to `text` for a selection.
    func apply(_ text: String, at loc: Int, length: Int = 0, columns: Int = 20) -> String {
        let ns = text as NSString
        guard let range = HardWrap.paragraphRange(for: NSRange(location: loc, length: length), in: ns) else { return text }
        return ns.replacingCharacters(in: range, with: HardWrap.reflow(ns.substring(with: range), columns: columns))
    }

    func at(_ text: String, _ marker: String) -> Int { (text as NSString).range(of: marker).location }

    static let doc = "Intro.\n\n```swift\nlet a = 1\nlet b = 2\n\nlet c = 3\nlet d = 4\n```\n\nAfter.\n"
    static let tilde = "Intro.\n\n~~~~\nlet a = 1\nlet b = 2\n\nlet c = 3\nlet d = 4\n~~~\n~~~~\n\nAfter.\n"

    @Test func aCaretInsideAFenceLeavesItAlone() {
        let t = Self.doc
        for marker in ["let a", "let b", "let c", "let d", "```swift"] {
            #expect(apply(t, at: at(t, marker) + 2) == t, "caret in \(marker)")
        }
        // On the blank line inside the fence.
        #expect(apply(t, at: at(t, "\n\nlet c") + 1) == t)
    }

    @Test func aSelectionSpanningAFenceLeavesItsLinesAlone() {
        let t = Self.doc
        let from = at(t, "let c")
        #expect(apply(t, at: from, length: at(t, "After") + 3 - from) == t, "from inside the fence to the text after it")
        #expect(apply(t, at: 0, length: at(t, "let b") + 3) == t, "from the text before it into the fence")
        #expect(apply(t, at: 0, length: (t as NSString).length) == t, "everything")
    }

    @Test func aLongerTildeFenceIsClosedOnlyByAtLeastAsManyTildes() {
        let t = Self.tilde
        // The inner "~~~" does not close the four-tilde fence.
        #expect(apply(t, at: at(t, "let c") + 1) == t)
        #expect(apply(t, at: at(t, "let c"), length: at(t, "After") + 3 - at(t, "let c")) == t)
    }

    @Test func proseNextToAFenceIsStillReflowed() {
        let t = "A long sentence that needs wrapping here.\n```\nlet a = 1\n\nlet b = 2\n```\n"
        let out = apply(t, at: 3)
        #expect(out.hasSuffix("```\nlet a = 1\n\nlet b = 2\n```\n"))
        #expect(out.hasPrefix("A long sentence that\nneeds wrapping here.\n"))
    }

    /// astra-569: every line break in a `<pre>` shows, so its rows are kept.
    @Test func anHTMLPreBlockIsLeftAlone() {
        let pre = "<pre>\none  two\nthree four\n\nfive\nsix\n</pre>"
        let t = "Some words before that are long.\n\n\(pre)\n\nAfter one.\nAfter two.\n"
        for marker in ["one  two", "four", "five", "six", "<pre>"] {
            #expect(apply(t, at: at(t, marker) + 1) == t, "caret in \(marker)")
        }
        #expect(HardWrap.reflow(t, columns: 80).contains(pre))
        #expect(HardWrap.reflow("<PRE class=\"x\">a\nb\n</PRE>\n", columns: 80) == "<PRE class=\"x\">a\nb\n</PRE>\n")
        // Never closed: as far as the text goes, as Markdown reads it.
        #expect(HardWrap.reflow("<pre>\na\n\nb\nc\n", columns: 80) == "<pre>\na\n\nb\nc\n")
    }

    @Test func proseBesideAPreIsStillReflowed_GUARD() {
        #expect(HardWrap.reflow("<pre>x</pre>\none\ntwo\n", columns: 80) == "<pre>x</pre>\none two\n")
        #expect(HardWrap.reflow("<prefix one\ntwo\n", columns: 80) == "<prefix one two\n")
        #expect(HardWrap.reflow("a <pre> in\nprose\n", columns: 80) == "a <pre> in prose\n")
    }

    /// astra-568: the edit held the heading below the paragraph too.
    @Test func onlyTheChangedLinesAreEdited() {
        func edit(_ old: String, _ new: String) -> [String] {
            let e = HardWrap.changedLines(at: 10, from: old, to: new)
            let pad = String(repeating: "-", count: 10)
            #expect(((pad + old) as NSString).replacingCharacters(in: e.range, with: e.replacement) == pad + new)
            return [((pad + old) as NSString).substring(with: e.range), e.replacement]
        }
        #expect(edit("one\ntwo\n# Keep\n", "one two\n# Keep\n") == ["one\ntwo", "one two"])
        #expect(edit("# Keep\none\ntwo", "# Keep\none two") == ["one\ntwo", "one two"])
        #expect(edit("a b c\n", "a b\nc\n") == ["a b c", "a b\nc"])
        #expect(edit("same\nsame\n", "same\n") == ["same\n", ""])
        #expect(edit("\u{1F989} a\nb\n# K\n", "\u{1F989} a b\n# K\n") == ["\u{1F989} a\nb", "\u{1F989} a b"])
        // The same letter in its other form is a change.
        #expect(edit("e\u{301}\nx", "\u{E9}\nx") == ["e\u{301}", "\u{E9}"])
    }
}
