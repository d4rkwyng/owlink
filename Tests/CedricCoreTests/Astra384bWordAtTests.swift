import Foundation
import Testing
@testable import CedricCore

/// Caret word expansion next to a non-BMP character (astra-384 follow-up).
/// `word(at:)` must use the same whole-scalar rule as whole-word checks:
/// an emoji ends the word, a non-BMP letter stays inside it.
@Suite struct Astra384bWordAtTests {
    /// FIX: a caret inside the first "cat" walked left through both halves
    /// of U+1F600, so the word was the emoji plus "cat" and Mark All matched 1.
    @Test func astra384bCaretInsideCatAfterEmojiIsTheWordCat() throws {
        let text = "\u{1F600}cat catalog cat" as NSString
        #expect(Occurrences.word(at: 3, in: text) == NSRange(location: 2, length: 3))
        let needle = try #require(Occurrences.needle(selection: NSRange(location: 3, length: 0), in: text))
        #expect(needle.text == "cat")
        #expect(needle.wholeWord)
        #expect(Occurrences.count(needle, in: text) == 2)
    }

    /// FIX: a caret just after the emoji (location 2) also walked left into
    /// the surrogate halves instead of starting at "cat".
    @Test func astra384bCaretRightAfterEmojiIsTheWordCat() {
        let text = "\u{1F600}cat catalog cat" as NSString
        #expect(Occurrences.word(at: 2, in: text) == NSRange(location: 2, length: 3))
    }

    /// GUARD: U+20000 is a letter. A caret on it, or on the letters before
    /// it, already returns the whole word under the per-unit walk.
    @Test func astra384bCaretKeepsNonBMPLetterInsideTheWord() {
        let text = "ab\u{20000}cd" as NSString
        let whole = NSRange(location: 0, length: 6)
        #expect(Occurrences.word(at: 3, in: text) == whole)
        #expect(Occurrences.word(at: 0, in: text) == whole)
        #expect(Occurrences.word(at: 1, in: text) == whole)
        #expect(Occurrences.word(at: 2, in: text) == whole)
    }

    /// GUARD: selecting "cat" glued to U+1D400 is not a whole word, and an
    /// empty-selection caret inside "x\u{1D400}cat" already returns that
    /// full word, letter included.
    @Test func astra384bSelectionBesideLetterAndCaretKeepsTheLetter() throws {
        let selected = "\u{1D400}cat catalog" as NSString
        let selection = NSRange(location: 2, length: 3)
        let needle = try #require(Occurrences.needle(selection: selection, in: selected))
        #expect(needle.text == "cat")
        #expect(!needle.wholeWord)

        let caretText = "x\u{1D400}cat" as NSString
        #expect(Occurrences.word(at: 4, in: caretText) == NSRange(location: 0, length: 6))
        let caretNeedle = try #require(Occurrences.needle(selection: NSRange(location: 4, length: 0), in: caretText))
        #expect(caretNeedle.text == "x\u{1D400}cat")
        #expect(caretNeedle.wholeWord)
    }
}
