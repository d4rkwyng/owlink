import Foundation
import Testing
@testable import CedricCore

/// Kana separators and voiced marks in `TextStats.classify`.
/// Each kana scalar is one word. A `.mark` does not add a word, and `.other` does not either.
@Suite struct TextStatsKanaMarksTests {
    func c(_ s: String, _ r: NSRange? = nil) -> TextCounts? {
        let ns = s as NSString
        return TextStats.count(ns, range: r ?? NSRange(location: 0, length: ns.length))
    }

    /// U+30FB separates and is not a word. Six kana stay six words (base counts the dot: 7).
    /// ASCII letters around the same dot are two words (base counts the dot: 3).
    @Test func middleDotSeparatesButIsNotAWord_FIX() {
        #expect(c("ジョン\u{30FB}スミス")?.words == 6)
        #expect(c("a\u{30FB}b")?.words == 2)
    }

    /// Combining voiced and semi-voiced marks continue the kana before them.
    @Test func combiningDakutenIsNotAWord_FIX() {
        #expect(c("か\u{3099}")?.words == 1)
        #expect(c("は\u{309A}")?.words == 1)
    }

    /// Halfwidth voiced and semi-voiced marks continue the halfwidth kana before them.
    @Test func halfwidthVoicedMarksAreNotWords_FIX() {
        #expect(c("ｶ\u{FF9E}")?.words == 1)
        #expect(c("ﾊ\u{FF9F}")?.words == 1)
    }

    /// Plain kana are one word each. The prolonged mark lengthens and is not a word,
    /// matching `TextStatsTests` (`コーヒー` is 2).
    @Test func plainKanaAndTheProlongedMarkStillCount_GUARD() {
        #expect(c("ひらがな")?.words == 4)
        #expect(c("カタカナ")?.words == 4)
        #expect(c("コーヒー")?.words == 2)
    }
}
