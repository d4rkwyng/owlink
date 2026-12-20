import Foundation
import Testing
@testable import CedricCore

/// astra-319: the Mac word-goal field formats a goal with the user's locale,
/// which may use Arabic-Indic, extended Arabic-Indic, or Devanagari digits.
/// `WordGoal.parse` has to read that text back as the same integer.
@Suite struct WordGoalDigitsTests {
    @Test func arabicIndicDigitsParse_FIX() {
        // ٥٠٠
        #expect(WordGoal.parse("\u{0665}\u{0660}\u{0660}") == 500)
        // ١٬٥٠٠, with U+066C ARABIC THOUSANDS SEPARATOR.
        #expect(WordGoal.parse("\u{0661}\u{066C}\u{0665}\u{0660}\u{0660}") == 1500)
        // ۱۲۰۰, extended Arabic-Indic.
        #expect(WordGoal.parse("\u{06F1}\u{06F2}\u{06F0}\u{06F0}") == 1200)
        // १०००, Devanagari.
        #expect(WordGoal.parse("\u{0967}\u{0966}\u{0966}\u{0966}") == 1000)
    }

    /// A goal the Arabic (Egypt) decimal formatter just wrote must parse
    /// back to itself. If `ar_EG` still emits ASCII digits here, pin the
    /// numbering system to Arabic-Indic so the check is not an ASCII no-op.
    @Test func aFormattedGoalReparsesToItself_FIX() {
        for goal in [500, 1500] {
            let text = formattedArabic(goal)
            #expect(text.unicodeScalars.contains { !$0.isASCII })
            #expect(WordGoal.parse(text) == goal)
        }
    }

    @Test func nonAsciiZeroClears_FIX() {
        // ٠ ARABIC-INDIC DIGIT ZERO.
        #expect(WordGoal.clears("\u{0660}"))
        #expect(WordGoal.parse("\u{0660}") == nil)
    }

    @Test func nonDecimalNumericsAndLettersStayNil_GUARD() {
        // ½, ①, and Ⅷ are numeric, but they are not decimal digits.
        #expect(WordGoal.parse("\u{00BD}") == nil)
        #expect(WordGoal.parse("\u{2460}") == nil)
        #expect(WordGoal.parse("\u{2167}") == nil)
        #expect(WordGoal.parse("12a") == nil)
        #expect(WordGoal.parse("") == nil)
        // ٥a
        #expect(WordGoal.parse("\u{0665}a") == nil)
        let pastRange = WordGoal.range.upperBound + 1
        #expect(WordGoal.parse(String(pastRange)) == nil)
        #expect(WordGoal.parse("1000") == 1000)
    }

    /// `ar_EG` decimal text, or `ar-EG-u-nu-arab` when that locale's digits
    /// are still ASCII on this machine.
    private func formattedArabic(_ goal: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "ar_EG")
        let first = formatter.string(from: NSNumber(value: goal)) ?? ""
        if first.unicodeScalars.contains(where: { !$0.isASCII }) { return first }
        formatter.locale = Locale(identifier: "ar-EG-u-nu-arab")
        return formatter.string(from: NSNumber(value: goal)) ?? ""
    }
}
