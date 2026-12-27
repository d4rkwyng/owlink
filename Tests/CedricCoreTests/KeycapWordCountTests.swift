import Foundation
import Testing
@testable import CedricCore

/// A keycap (ASCII 0-9, optional U+FE0F, then U+20E3) is an emoji.
/// The digit is not a word, and it ends a word. Keycaps keep the existing
/// character and line counts (CR LF is one character).
@Suite struct KeycapWordCountTests {
    /// `TextStats.count` reads the range in chunks of this many UTF-16 units.
    private let chunk = 16_384

    private func counted(_ s: String, _ range: NSRange? = nil) -> TextCounts? {
        let ns = s as NSString
        return TextStats.count(ns, range: range ?? NSRange(location: 0, length: ns.length))
    }

    /// digit + U+FE0F + U+20E3 is one keycap. No word, three characters, one line.
    @Test func theQualifiedKeycap() {
        #expect(counted("1\u{FE0F}\u{20E3}") == TextCounts(words: 0, lines: 1, characters: 3))
    }

    /// digit + U+20E3, with no variation selector, is the same kind of keycap.
    @Test func theUnqualifiedKeycap() {
        #expect(counted("1\u{20E3}") == TextCounts(words: 0, lines: 1, characters: 2))
    }

    /// keycaps in prose are not words, including a keycap that ends the text with no newline after it.
    @Test func theKeycapsInProse() {
        // see, and, now, then. The three keycap digits do not count. One break, no trailing newline: two lines.
        let s = "see 1\u{FE0F}\u{20E3} and 2\u{20E3} now\nthen 3\u{FE0F}\u{20E3}"
        #expect(s.utf16.count == 27)
        #expect(counted(s) == TextCounts(words: 4, lines: 2, characters: 27))
    }

    /// a run of only keycaps, over several lines and ending on a newline, has no words and no reading time.
    @Test func theKeycapsOnly() {
        let s = "0\u{FE0F}\u{20E3}\n1\u{20E3}\n2\u{FE0F}\u{20E3}\n"
        let got = counted(s)
        #expect(s.utf16.count == 11)
        #expect(got == TextCounts(words: 0, lines: 3, characters: 11))
        #expect(got?.readingMinutes == 0)
    }

    /// a keycap ends a word, so letters on each side are two words (qualified and unqualified).
    @Test func theKeycapBetweenLetters() {
        #expect(counted("abc1\u{FE0F}\u{20E3}def") == TextCounts(words: 2, lines: 1, characters: 9))
        #expect(counted("abc1\u{20E3}def") == TextCounts(words: 2, lines: 1, characters: 8))
    }

    /// the digit is the last unit of a chunk and U+FE0F is the first unit of the next.
    @Test func theKeycapSplitAfterTheDigit() {
        let at = chunk - 1
        let alone = String(repeating: " ", count: at) + "1\u{FE0F}\u{20E3}"
        let ns = alone as NSString
        #expect(ns.character(at: at) == 0x31)
        #expect(ns.character(at: at + 1) == 0xFE0F)
        #expect(ns.character(at: at + 2) == 0x20E3)
        #expect(counted(alone) == TextCounts(words: 0, lines: 1, characters: at + 3))

        // The same split ends the word of x's; "def" is a second word.
        let joined = String(repeating: "x", count: at) + "1\u{FE0F}\u{20E3}def"
        #expect((joined as NSString).character(at: at) == 0x31)
        #expect((joined as NSString).character(at: at + 1) == 0xFE0F)
        #expect(counted(joined) == TextCounts(words: 2, lines: 1, characters: at + 6))

        // Unqualified: U+20E3 itself is the first unit of the next chunk.
        let bare = String(repeating: " ", count: at) + "1\u{20E3}"
        #expect((bare as NSString).character(at: at) == 0x31)
        #expect((bare as NSString).character(at: at + 1) == 0x20E3)
        #expect(counted(bare) == TextCounts(words: 0, lines: 1, characters: at + 2))
    }

    /// the digit and U+FE0F are in one chunk and U+20E3 is the first unit of the next.
    @Test func theKeycapSplitAfterTheSelector() {
        let at = chunk - 2
        let alone = String(repeating: " ", count: at) + "1\u{FE0F}\u{20E3}"
        let ns = alone as NSString
        #expect(ns.character(at: at) == 0x31)
        #expect(ns.character(at: at + 1) == 0xFE0F)
        #expect(ns.character(at: at + 2) == 0x20E3)
        #expect(counted(alone) == TextCounts(words: 0, lines: 1, characters: at + 3))

        let joined = String(repeating: "x", count: at) + "1\u{FE0F}\u{20E3}def"
        #expect((joined as NSString).character(at: at) == 0x31)
        #expect((joined as NSString).character(at: at + 1) == 0xFE0F)
        #expect((joined as NSString).character(at: at + 2) == 0x20E3)
        #expect(counted(joined) == TextCounts(words: 2, lines: 1, characters: at + 6))
    }

    /// the range does not start at 0, and its first chunk boundary falls inside a keycap.
    @Test func theKeycapSplitInAnOffsetRange() {
        let prefix = "Go "
        let start = prefix.utf16.count
        #expect(start == 3)
        let body = String(repeating: "x", count: chunk - 1) + "1\u{FE0F}\u{20E3}yz"
        let s = prefix + body
        let ns = s as NSString
        let boundary = start + chunk
        #expect(ns.character(at: boundary - 1) == 0x31)
        #expect(ns.character(at: boundary) == 0xFE0F)
        #expect(ns.character(at: boundary + 1) == 0x20E3)
        let range = NSRange(location: start, length: body.utf16.count)
        // "Go" is outside the range. The x's and "yz" are the two words; the keycap ends the first.
        #expect(counted(s, range) == TextCounts(words: 2, lines: 1, characters: range.length))
    }

    /// the second digit is the keycap, so the digit after it is a new word. Main counts 1.
    @Test func theSecondKeycapDigitInARun() {
        #expect(counted("12\u{FE0F}\u{20E3}3") == TextCounts(words: 2, lines: 1, characters: 5))
    }

    /// plain digits and numbers still count as words, including a number split by a dot or a line break.
    @Test func thePlainDigits() {
        #expect(counted("0") == TextCounts(words: 1, lines: 1, characters: 1))
        #expect(counted("9") == TextCounts(words: 1, lines: 1, characters: 1))
        #expect(counted("42") == TextCounts(words: 1, lines: 1, characters: 2))
        #expect(counted("1 2 3") == TextCounts(words: 3, lines: 1, characters: 5))
        #expect(counted("a1b2") == TextCounts(words: 1, lines: 1, characters: 4))
        #expect(counted("3.14") == TextCounts(words: 2, lines: 1, characters: 4))
        #expect(counted("10\n20\n") == TextCounts(words: 2, lines: 2, characters: 6))
    }

    /// a plain digit is a word when it is the last unit, and when it sits at index 16383 of a longer text.
    @Test func thePlainDigitAtEndAndAtChunkEdge() {
        #expect(counted("7") == TextCounts(words: 1, lines: 1, characters: 1))
        #expect(counted("page 3") == TextCounts(words: 2, lines: 1, characters: 6))

        let at = chunk - 1
        let end = String(repeating: " ", count: at) + "4"
        let endNS = end as NSString
        #expect(endNS.length == chunk)
        #expect(endNS.character(at: at) == 0x34)
        #expect(counted(end) == TextCounts(words: 1, lines: 1, characters: chunk))

        let longer = String(repeating: " ", count: at) + "4 tail"
        let longerNS = longer as NSString
        #expect(longerNS.character(at: at) == 0x34)
        #expect(longerNS.character(at: at + 1) == 0x20)
        #expect(counted(longer) == TextCounts(words: 2, lines: 1, characters: at + 6))
    }

    /// a digit plus U+FE0F, with no U+20E3, still counts, at the end of the text and in the middle.
    @Test func theDigitSelectorWithoutKeycap() {
        #expect(counted("1\u{FE0F}") == TextCounts(words: 1, lines: 1, characters: 2))
        #expect(counted("go 5\u{FE0F}") == TextCounts(words: 2, lines: 1, characters: 5))
        #expect(counted("a1\u{FE0F}b") == TextCounts(words: 1, lines: 1, characters: 4))
        #expect(counted("1\u{FE0F} z") == TextCounts(words: 2, lines: 1, characters: 4))
        #expect(counted("5\u{FE0F}6") == TextCounts(words: 1, lines: 1, characters: 3))

        // U+FE0F is the last unit of the text, on the chunk boundary. Nothing follows it.
        let atEnd = String(repeating: " ", count: chunk - 2) + "1\u{FE0F}"
        let endNS = atEnd as NSString
        #expect(endNS.length == chunk)
        #expect(endNS.character(at: chunk - 2) == 0x31)
        #expect(endNS.character(at: chunk - 1) == 0xFE0F)
        #expect(counted(atEnd) == TextCounts(words: 1, lines: 1, characters: chunk))

        // The same pair in the middle of a longer text: a space, not U+20E3, follows in the next chunk.
        let mid = String(repeating: " ", count: chunk - 2) + "1\u{FE0F} z"
        let midNS = mid as NSString
        #expect(midNS.character(at: chunk - 2) == 0x31)
        #expect(midNS.character(at: chunk - 1) == 0xFE0F)
        #expect(midNS.character(at: chunk) == 0x20)
        #expect(counted(mid) == TextCounts(words: 2, lines: 1, characters: chunk - 2 + 4))
    }

    /// 16,382 spaces, then "1\u{FE0F}a". U+FE0F ends the chunk and "a" is not U+20E3, so the run is one word.
    @Test func theRejectedKeycapAcrossChunks() {
        let at = chunk - 2
        #expect(at == 16_382)
        let s = String(repeating: " ", count: at) + "1\u{FE0F}a"
        let ns = s as NSString
        #expect(ns.length == 16_385)
        #expect(ns.character(at: at) == 0x31)
        #expect(ns.character(at: at + 1) == 0xFE0F)
        #expect(at + 1 == chunk - 1)
        #expect(ns.character(at: at + 2) == 0x61)
        #expect(at + 2 == chunk)
        #expect(counted(s) == TextCounts(words: 1, lines: 1, characters: 16_385))
    }

    /// a range that stops on the keycap's digit still counts that digit; the tail is outside the range.
    @Test func theRangeEndsAfterTheKeycapDigit() {
        let short = " 1\u{FE0F}\u{20E3}" as NSString
        #expect(short.character(at: 1) == 0x31)
        #expect(short.character(at: 2) == 0xFE0F)
        #expect(TextStats.count(short, range: NSRange(location: 1, length: 1)) == TextCounts(words: 1, lines: 1, characters: 1))

        let word = "word1\u{FE0F}\u{20E3}" as NSString
        #expect(TextStats.count(word, range: NSRange(location: 0, length: 5)) == TextCounts(words: 1, lines: 1, characters: 5))

        // The digit is the last unit of the range and of the first chunk. The keycap tail is in the string, past the range.
        let prefix = "hello"
        let start = prefix.utf16.count
        let s = prefix + String(repeating: " ", count: chunk - 1) + "1\u{FE0F}\u{20E3}"
        let ns = s as NSString
        let range = NSRange(location: start, length: chunk)
        #expect(ns.character(at: NSMaxRange(range) - 1) == 0x31)
        #expect(ns.character(at: NSMaxRange(range)) == 0xFE0F)
        #expect(TextStats.count(ns, range: range) == TextCounts(words: 1, lines: 1, characters: chunk))
    }

    /// a range that stops on U+FE0F still counts the digit. U+20E3 is past the end, and nothing is read there.
    @Test func theRangeEndsAfterTheSelector() {
        let short = "1\u{FE0F}\u{20E3}" as NSString
        #expect(short.character(at: 0) == 0x31)
        #expect(short.character(at: 1) == 0xFE0F)
        #expect(short.character(at: 2) == 0x20E3)
        #expect(TextStats.count(short, range: NSRange(location: 0, length: 2)) == TextCounts(words: 1, lines: 1, characters: 2))

        // 16,383 spaces, then the keycap. Range (0, 16385) includes the digit and U+FE0F and stops before U+20E3.
        let at = chunk - 1
        #expect(at == 16_383)
        let s = String(repeating: " ", count: at) + "1\u{FE0F}\u{20E3}"
        let ns = s as NSString
        let range = NSRange(location: 0, length: 16_385)
        #expect(NSMaxRange(range) == at + 2)
        #expect(ns.character(at: at) == 0x31)
        #expect(ns.character(at: at + 1) == 0xFE0F)
        #expect(ns.character(at: NSMaxRange(range) - 1) == 0xFE0F)
        #expect(ns.character(at: NSMaxRange(range)) == 0x20E3)
        #expect(TextStats.count(ns, range: range) == TextCounts(words: 1, lines: 1, characters: 16_385))
    }

    /// "12" plus a keycap is still one word. The "1" counted; the "2" is the keycap base.
    @Test func theTwelveThenKeycap() {
        #expect(counted("12\u{FE0F}\u{20E3}") == TextCounts(words: 1, lines: 1, characters: 4))
        #expect(counted("12\u{20E3}") == TextCounts(words: 1, lines: 1, characters: 3))

        let at = chunk - 2
        let s = String(repeating: " ", count: at) + "12\u{FE0F}\u{20E3}"
        let ns = s as NSString
        #expect(ns.character(at: at) == 0x31)
        #expect(ns.character(at: at + 1) == 0x32)
        #expect(ns.character(at: at + 2) == 0xFE0F)
        #expect(ns.character(at: at + 3) == 0x20E3)
        #expect(counted(s) == TextCounts(words: 1, lines: 1, characters: at + 4))
    }

    /// "#" and "*" keycaps count no words. A letter is still a word on either side of them.
    @Test func theHashAndStarKeycaps() {
        #expect(counted("#\u{FE0F}\u{20E3}") == TextCounts(words: 0, lines: 1, characters: 3))
        #expect(counted("*\u{FE0F}\u{20E3}") == TextCounts(words: 0, lines: 1, characters: 3))
        #expect(counted("#\u{20E3}") == TextCounts(words: 0, lines: 1, characters: 2))
        #expect(counted("*\u{20E3}") == TextCounts(words: 0, lines: 1, characters: 2))
        #expect(counted("a #\u{FE0F}\u{20E3} b *\u{20E3} c") == TextCounts(words: 3, lines: 1, characters: 12))
        #expect(counted("a#\u{FE0F}\u{20E3}b") == TextCounts(words: 2, lines: 1, characters: 5))
    }

    /// an apostrophe still splits a word, and "_" still joins one.
    @Test func theApostropheAndSnakeCase() {
        #expect(counted("don't") == TextCounts(words: 2, lines: 1, characters: 5))
        #expect(counted("snake_case") == TextCounts(words: 1, lines: 1, characters: 10))
        #expect(counted("don't snake_case") == TextCounts(words: 3, lines: 1, characters: 16))
    }

    /// Han and kana stay one word each. The prolonged sound mark stays part of the kana before it.
    @Test func theChineseAndJapanese() {
        #expect(counted("日本語の文章です。") == TextCounts(words: 8, lines: 1, characters: 9))
        #expect(counted("我爱北京") == TextCounts(words: 4, lines: 1, characters: 4))
        #expect(counted("コーヒー") == TextCounts(words: 2, lines: 1, characters: 4))
        #expect(counted("Owlink日本") == TextCounts(words: 3, lines: 1, characters: 8))
        // Korean is still counted by its spaces.
        #expect(counted("안녕하세요 세계") == TextCounts(words: 2, lines: 1, characters: 8))
    }

    /// a combining mark still continues a word, and U+20E3 after a letter is not a keycap.
    @Test func theCombiningMarkAndKeycapAfterALetter() {
        #expect(counted("cafe\u{301}") == TextCounts(words: 1, lines: 1, characters: 5))
        #expect(counted("e\u{301}") == TextCounts(words: 1, lines: 1, characters: 2))
        #expect(counted("a\u{20E3}") == TextCounts(words: 1, lines: 1, characters: 2))
        #expect(counted("a\u{FE0F}\u{20E3}") == TextCounts(words: 1, lines: 1, characters: 3))
        #expect(counted("a\u{20E3}b") == TextCounts(words: 1, lines: 1, characters: 3))
        #expect(counted("a\u{FE0F}\u{20E3}b") == TextCounts(words: 1, lines: 1, characters: 4))
    }

    /// a non-ASCII digit is still a word, and a surrogate pair is still one character and not a word.
    @Test func theNonAsciiDigitsAndSurrogates() {
        #expect(counted("\u{FF11}") == TextCounts(words: 1, lines: 1, characters: 1))
        #expect(counted("\u{FF11}\u{FF12}") == TextCounts(words: 1, lines: 1, characters: 2))
        #expect(counted("\u{FF11}\u{FE0F}\u{20E3}") == TextCounts(words: 1, lines: 1, characters: 3))
        #expect(counted("\u{0661}") == TextCounts(words: 1, lines: 1, characters: 1))
        #expect(counted("\u{1F600}") == TextCounts(words: 0, lines: 1, characters: 1))
        #expect(counted("a\u{1F600}b") == TextCounts(words: 2, lines: 1, characters: 3))
    }
}
