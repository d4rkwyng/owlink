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
}
