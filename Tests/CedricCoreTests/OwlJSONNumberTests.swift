import Foundation
import Testing
@testable import CedricCore

/// JSON numbers come from a model or a server, and a Markdown file's own
/// `data-line` attribute reaches the preview scroll: none may trap.
/// (`String(Int(1e300))` is a crash, not an error, and it ends the process.)
@Suite struct OwlJSONNumberTests {
    static let extremes: [Double] = [
        .nan, .infinity, -.infinity, 1e300, -1e300, 1e19, -1e19, 9.3e18, 9.2e18, 9.0e18, -9.2e18,
        1e15, 1e9, 1e9 + 1, 2_147_483_648, 0, -0.0, 5e-324, .greatestFiniteMagnitude, -.greatestFiniteMagnitude, 0.1, 42, -7,
    ]

    /// Every accessor, on the fixed extremes and on 2,000 doubles from random bit patterns
    /// (seeded, so a failure repeats).
    @Test func noAccessorTrapsOnAnyDouble() {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
        let random = (0..<2_000).map { _ in Double(bitPattern: next()) }
        for n in Self.extremes + random {
            let v = OwlJSON.number(n)
            _ = v.string
            _ = v.int
            _ = v.bool
            _ = v.object
            _ = v["x"]
            _ = v.jsonString
            _ = OwlJSON.object(["k": v, "list": .array([v])]).jsonString
        }
    }

    @Test func hugeNumbersGiveASafeStringAndNoInt() {
        #expect(OwlJSON.number(1e300).string == "1e+300")
        #expect(OwlJSON.number(-1e300).string == "-1e+300")
        #expect(OwlJSON.number(1e300).int == nil)
        #expect(OwlJSON.number(.infinity).int == nil)
        #expect(OwlJSON.number(.nan).int == nil)
        #expect(OwlJSON.number(.nan).string != nil)
    }

    /// What a server or model really sends: parsed from text, then read as a tool argument.
    @Test func parsedHugeLiteralsAreReadSafely() throws {
        let literals = ["1e300", "-1e300", "1E308", "123456789012345678901234567890", "9223372036854775808", "-9223372036854775809", "1e-400"]
        for literal in literals {
            let text = "{\"find\": " + literal + ", \"start\": " + literal + ", \"ok\": true}"
            let obj = try #require(OwlJSON.parse(text))
            _ = obj["find"]?.string
            if let n = obj["start"]?.int { #expect(abs(n) < 1_000_000_000) }
            _ = obj.jsonString
        }
    }

    @Test func nonFiniteNumbersBecomeNullInJSON() {
        #expect(OwlJSON.number(.nan).jsonString == "null")
        #expect(OwlJSON.object(["a": .number(.infinity)]).jsonString == #"{"a":null}"#)
    }

    @Test func ordinaryNumbersKeepTheirForm() {
        #expect(OwlJSON.number(42).string == "42")
        #expect(OwlJSON.number(-7).string == "-7")
        #expect(OwlJSON.number(1e15).string == "1000000000000000")
        #expect(OwlJSON.number(1.5).string == "1.5")
        #expect(OwlJSON.number(12).int == 12)
        #expect(OwlJSON.string("12").int == 12)
        #expect(OwlJSON.number(42).jsonString == "42")
    }

    /// The preview reports the line at its top; `data-line="abc"` makes it NaN.
    @Test func previewScrollLineIsANumberOrNothing() {
        #expect(PreviewScroll.targetLine(.nan, lineCount: 10) == nil)
        #expect(PreviewScroll.targetLine(.infinity, lineCount: 10) == nil)
        #expect(PreviewScroll.targetLine(-.infinity, lineCount: 10) == nil)
        #expect(PreviewScroll.targetLine(3, lineCount: 0) == nil)
        #expect(PreviewScroll.targetLine(3.6, lineCount: 10) == 4)
        #expect(PreviewScroll.targetLine(-5, lineCount: 10) == 0)
        #expect(PreviewScroll.targetLine(1e300, lineCount: 10) == 9)
        #expect(PreviewScroll.targetLine(-1e300, lineCount: 10) == 0)
        #expect(PreviewScroll.targetLine(9.0, lineCount: 10) == 9)
        #expect(PreviewScroll.targetLine(25, lineCount: 10) == 9)
    }
}
