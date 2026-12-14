import Testing
@testable import CedricCore

/// Sort Lines Numerically. Plain integers past 2^53 must compare exactly;
/// decimals, separators, and ties stay on the existing path.
@Suite struct EditorToolsLargeIntegerSortTests {
    // MARK: - Fix (fail while leading numbers are Doubles)

    @Test func astra20SortsIntegersPastDoublePrecision() {
        let lines = ["9007199254740993", "9007199254740992", "9007199254740991"]
        #expect(TextTools.sortNumeric(lines) == [
            "9007199254740991", "9007199254740992", "9007199254740993",
        ])
    }

    @Test func astra20SortsTwentyDigitIntegerAfterNineteenDigit() {
        let nineteen = String(repeating: "9", count: 19)
        let twenty = String(repeating: "9", count: 20)
        #expect(TextTools.sortNumeric([twenty, nineteen]) == [nineteen, twenty])
        // 10^19 is 20 digits and rounds to the same Double as 19 nines.
        let tenToThe19 = "1" + String(repeating: "0", count: 19)
        #expect(TextTools.sortNumeric([tenToThe19, nineteen]) == [nineteen, tenToThe19])
    }

    @Test func astra20SortsLargeNegativeIntegersExactly() {
        #expect(TextTools.sortNumeric(["-9007199254740992", "-9007199254740993"]) == [
            "-9007199254740993", "-9007199254740992",
        ])
    }

    // MARK: - Guards (already hold when every key is a Double)

    @Test func astra20SortsSmallIntegersNumerically() {
        #expect(TextTools.sortNumeric(["10", "9", "2"]) == ["2", "9", "10"])
        #expect(TextTools.sortNumeric(["2", "-10", "-3", "9"]) == ["-10", "-3", "2", "9"])
    }

    @Test func astra20SortsDecimalsByValue() {
        #expect(TextTools.sortNumeric(["1.5", "1.25"]) == ["1.25", "1.5"])
        // An integer mixed with decimals stays on Double order.
        #expect(TextTools.sortNumeric(["2", "1.5", "10"]) == ["1.5", "2", "10"])
    }

    @Test func astra20SortsCommaAndUnderscoreSeparators() {
        #expect(TextTools.sortNumeric(["1,000", "999", "1_000"]) == ["999", "1,000", "1_000"])
        // Same value, different separators: original order.
        #expect(TextTools.sortNumeric(["1,000", "1000", "1_000"]) == ["1,000", "1000", "1_000"])
    }

    @Test func astra20KeepsTiedNumbersInOriginalOrder() {
        #expect(TextTools.sortNumeric(["b", "1 x", "a", "1 y"]) == ["1 x", "1 y", "b", "a"])
        #expect(TextTools.sortNumeric(["0010", "10", "9"]) == ["9", "0010", "10"])
    }

    @Test func astra20KeepsLinesWithoutNumbersLastInOriginalOrder() {
        #expect(TextTools.sortNumeric(["zeta", "10", "alpha", "none"]) == ["10", "zeta", "alpha", "none"])
    }

    @Test func astra20bExponentKeysKeepDoubleOrder() {
        #expect(TextTools.sortNumeric(["1001", "1e3", "999"]) == ["999", "1e3", "1001"])
        #expect(TextTools.sortNumeric(["1001", "1e+3", "999"]) == ["999", "1e+3", "1001"])
        // 1e3 is 1000, so it stays ahead of an integer past 2^53.
        #expect(TextTools.sortNumeric(["9007199254740993", "1e3"]) == ["1e3", "9007199254740993"])
    }
}
