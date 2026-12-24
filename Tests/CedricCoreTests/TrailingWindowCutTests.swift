import Foundation
import Testing
@testable import CedricCore

/// The "lines end in spaces" Fix it on a window of a long file: the window
/// can end in the middle of a line (the 8 KB cap cuts at a unit count), and
/// the cut line's last spaces are not a line end.
@Suite struct TrailingWindowCutTests {
    /// 5 lines ending in spaces, filler, then "The cat  sat on the mat" placed so
    /// the 8,192-unit cut falls right after the two spaces of "The cat  ".
    static func longDocument() -> String {
        let head = String(repeating: "trail  \n", count: 5)
        let line = "lorem ipsum dolor sit amet\n"
        let cutLine = "The cat  "
        var doc = head
        while 8192 - cutLine.utf16.count - (doc.utf16.count + line.utf16.count) >= 2 { doc += line }
        let pad = 8192 - cutLine.utf16.count - doc.utf16.count
        doc += String(repeating: "p", count: pad - 1) + "\n"
        doc += cutLine + "sat on the mat\n"
        for _ in 0..<40 { doc += line }
        return doc
    }

    /// The trailing hint's edit applied as the app does: minimal edit at range + textStart.
    static func apply(_ hint: OwlHint, window: OwlContextWindow, to doc: String) -> String {
        let local = window.context.text as NSString
        let edit = OwlEdit.minimal(in: local, range: hint.range!, replacement: hint.replacement!)
        let ns = doc as NSString
        return ns.replacingCharacters(in: NSRange(location: edit.range.location + window.context.textStart, length: edit.range.length),
                                      with: edit.replacement)
    }

    static func window(_ doc: String) -> OwlContextWindow {
        let ns = doc as NSString
        return OwlContextWindow(text: ns, visible: NSRange(location: 0, length: ns.length), selection: nil, fileName: "notes.txt",
                                language: "plain", documentID: UUID(), editGeneration: 0)
    }

    @Test func cutLineKeepsItsSpacesMidLine() throws {
        let doc = Self.longDocument()
        #expect((doc as NSString).length > OwlContextWindow.byteCap)
        let w = Self.window(doc)
        #expect(!w.isWholeDocument)
        #expect(w.context.text.hasSuffix("p\n"), "the window ends with a whole line (astra-777)")
        let hints = RulesHintProvider().check(w.context, facts: OwlDocumentFacts(isWholeDocument: false))
        let trim = try #require(hints.first { $0.id == RulesHintProvider.trailingID })
        let after = Self.apply(trim, window: w, to: doc)
        #expect(after.contains("The cat  sat"))
        #expect(!after.contains("catsat"))
    }

    @Test func realTrailingLinesInsideAWindowStillGetTheHint() throws {
        let doc = Self.longDocument()
        let w = Self.window(doc)
        let hints = RulesHintProvider().check(w.context, facts: OwlDocumentFacts(isWholeDocument: false))
        let trim = try #require(hints.first { $0.id == RulesHintProvider.trailingID })
        let after = Self.apply(trim, window: w, to: doc)
        #expect(after.hasPrefix(String(repeating: "trail\n", count: 5)))
    }

    @Test func lastLineOfTheWholeDocumentWithoutNewlineStillGetsTheHint() throws {
        let doc = "a  \nb  \nc  \nd  \ne  "
        let ctx = OwlContext(fileName: "notes.txt", language: "plain", text: doc, textStart: 0,
                             visibleRange: NSRange(location: 0, length: 0), selection: nil, documentID: UUID(), editGeneration: 0)
        let hints = RulesHintProvider().check(ctx, facts: OwlDocumentFacts())
        let trim = try #require(hints.first { $0.id == RulesHintProvider.trailingID })
        #expect(trim.replacement == "a\nb\nc\nd\ne")
    }
}
