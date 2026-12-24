import Foundation
import Testing
@testable import CedricCore

/// Whole-word matching next to a non-BMP character (astra-384).
/// A surrogate pair is one character: an emoji is not a word character,
/// a non-BMP letter still is.
@Suite struct Astra384OccurrencesTests {
    /// FIX: the trail half of U+1F600 was a word unit, so the "cat" after
    /// the emoji was not a whole word and "catalog" was marked too.
    @Test func astra384EmojiBeforeSelectedWordIsWholeWord() throws {
        let text = "\u{1F600}cat catalog cat" as NSString
        let selection = NSRange(location: 2, length: 3)
        let needle = try #require(Occurrences.needle(selection: selection, in: text))
        #expect(needle.text == "cat")
        #expect(needle.wholeWord)
        #expect(Occurrences.count(needle, in: text) == 2)
    }

    /// FIX: the lead half of an emoji after the word was a word unit, so
    /// the selected "cat" was not whole-word and "catalog" was marked too.
    @Test func astra384EmojiAfterSelectedWordIsWholeWord() throws {
        let text = "cat\u{1F600} catalog cat" as NSString
        let selection = NSRange(location: 0, length: 3)
        let needle = try #require(Occurrences.needle(selection: selection, in: text))
        #expect(needle.text == "cat")
        #expect(needle.wholeWord)
        #expect(Occurrences.count(needle, in: text) == 2)
    }

    /// FIX: emoji on both sides. Each neighbouring surrogate half was a
    /// word unit, so the selected "cat" was not whole-word (3 marks, not 2).
    @Test func astra384EmojiOnBothSidesOfSelectedWordIsWholeWord() throws {
        let text = "\u{1F600}cat\u{1F600} catalog cat" as NSString
        let selection = NSRange(location: 2, length: 3)
        let needle = try #require(Occurrences.needle(selection: selection, in: text))
        #expect(needle.text == "cat")
        #expect(needle.wholeWord)
        #expect(Occurrences.count(needle, in: text) == 2)
    }

    /// GUARD: an ASCII neighbor already yields a whole-word needle. The
    /// same selection in "x cat catalog cat" marks 2, not the "cat" in "catalog".
    @Test func astra384ControlAsciiNeighborMarksTwo() throws {
        let text = "x cat catalog cat" as NSString
        let selection = NSRange(location: 2, length: 3)
        let needle = try #require(Occurrences.needle(selection: selection, in: text))
        #expect(needle.text == "cat")
        #expect(needle.wholeWord)
        #expect(Occurrences.count(needle, in: text) == 2)
    }

    /// GUARD: U+1D400 is a letter, so "cat" glued to it is not a whole word
    /// and the needle is not wholeWord. A fix must not treat every non-BMP
    /// scalar as a non-word.
    @Test func astra384NonBMPLetterBesideWordIsNotWholeWord() throws {
        let text = "\u{1D400}cat catalog" as NSString
        let selection = NSRange(location: 2, length: 3)
        let needle = try #require(Occurrences.needle(selection: selection, in: text))
        #expect(needle.text == "cat")
        #expect(!needle.wholeWord)
    }

    /// GUARD: word(at:) still returns the whole word when a non-BMP letter
    /// sits inside it. Surrogate halves of a letter must not split the word.
    @Test func astra384WordAtKeepsNonBMPLetterInsideTheWord() {
        let text = "ab\u{20000}cd" as NSString
        #expect(Occurrences.word(at: 3, in: text) == NSRange(location: 0, length: 6))
    }

    /// astra-384c: half of a pair on its own counted as part of the word.
    @Test func astra384cALoneSurrogateIsNotPartOfAWord() {
        let before = NSString(characters: [0xD83D, 0x63, 0x61, 0x74], length: 4)
        #expect(Occurrences.word(at: 1, in: before) == NSRange(location: 1, length: 3))
        let after = NSString(characters: [0x63, 0x61, 0x74, 0xD83D], length: 4)
        #expect(Occurrences.word(at: 1, in: after) == NSRange(location: 0, length: 3))
    }
}
