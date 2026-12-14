import Foundation
import Testing
import CedricCore

@Suite struct MultiCaretWholeWordTests {
    @Test("FIX - Selecting foo inside foobar clears whole-word matching")
    func fixSelectionInsideWord() {
        #expect(MultiCaret.keepsWholeWord(true, selection: NSRange(location: 4, length: 3), in: "foo foobar foo") == false)
    }

    @Test("FIX - An underscore after the selection clears whole-word matching")
    func fixSelectionBeforeUnderscore() {
        #expect(MultiCaret.keepsWholeWord(true, selection: NSRange(location: 0, length: 3), in: "foo_bar foo") == false)
    }

    @Test("GUARD - Whole words at both ends of the text keep whole-word matching")
    func guardDocumentEdges() {
        #expect(MultiCaret.keepsWholeWord(true, selection: NSRange(location: 0, length: 3), in: "foo foobar foo"))
        #expect(MultiCaret.keepsWholeWord(true, selection: NSRange(location: 11, length: 3), in: "foo foobar foo"))
    }

    @Test("GUARD - Disabled whole-word matching stays disabled regardless of boundaries")
    func guardDisabledWholeWord() {
        #expect(MultiCaret.keepsWholeWord(false, selection: NSRange(location: 0, length: 3), in: "foo foobar foo") == false)
        #expect(MultiCaret.keepsWholeWord(false, selection: NSRange(location: 4, length: 3), in: "foo foobar foo") == false)
    }

    @Test("GUARD - A full document word and a word before punctuation keep whole-word matching")
    func guardFullWordAndPunctuation() {
        #expect(MultiCaret.keepsWholeWord(true, selection: NSRange(location: 0, length: 3), in: "foo"))
        #expect(MultiCaret.keepsWholeWord(true, selection: NSRange(location: 2, length: 3), in: "a foo."))
    }
}
