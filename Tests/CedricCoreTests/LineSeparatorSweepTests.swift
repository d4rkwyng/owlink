import Foundation
import Testing
@testable import CedricCore

/// astra-330: a regex's idea of a line (`\n`) against NSString's lineRange
/// (which also breaks on \r, U+2028, U+2029 and U+0085). Every call site
/// that combines the two gets the same document.
private let sweepSeparators: [String] = ["\n", "\r", "\r\n", "\u{2028}", "\u{2029}", "\u{85}"]

@Suite struct LineSeparatorSweepTests {
    @Test(arguments: sweepSeparators) func todoOwnerNeverCrossesALineBreak(_ sep: String) {
        let text = "TODO(Ada\(sep)Lee): later\(sep)end"
        let items = Todos.find(text, language: "plain")
        #expect(items.count == 1)
        #expect(items.first?.tag == "TODO")
        // The owner group stops at the break, so the tag is the bare word and
        // the note is whatever is left on its own line: never a crash.
        #expect((items.first?.text.count ?? 0) <= 160)
    }

    @Test func aWholeDocumentWithAllFourSeparators() {
        let text = "TODO(a\u{2028}b): one\u{2029}FIXME(c\rd): two\u{85}XXX(e\r\nf): three\nHACK(ok): four\n"
        let items = Todos.find(text, language: "plain")
        // (Line starts are counted on \n only, so a tag after another
        // separator isn't at a line start for Todos: only the first and the
        // one after \n are found. No trap is the point.)
        #expect(items.first?.tag == "TODO")
        #expect(items.last?.tag == "HACK")
        #expect(items.last?.text == "four")
        let code = Todos.find("# TODO(Ada\u{2028}Lee): x\n", language: "shell")
        #expect(code.count <= 1)
    }

    @Test func otherLineRangeCallSitesSurviveTheSameDocument() {
        let doc = "---\u{2028}title\u{2029}---\u{85}\rbody \"\"\" x\u{2028}EOF\r\n\u{2029}/ a\r"
        let ns = doc as NSString
        // Each reads lines by lineRange: none may trap, whatever it returns.
        _ = ProseMask.frontMatterEnd(ns)
        _ = CodeMask.startsInside(ns, language: "python")
        _ = CodeMask.startsInside(ns, language: "c")
        _ = CodeMask.startsInsideHeredoc(ns)
        _ = CodeMask.firstBlankLineEnd(ns)
        for at in 0..<ns.length { _ = OwlEditValidation.hasStraySlash(ns, lineOf: at) }
    }
}
