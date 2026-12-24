import Foundation
import Testing
@testable import CedricCore

/// astra-214: Tab counted columns in the last 4,096 characters only, so
/// past that point it typed the wrong number of spaces.
@Suite struct IndentationStopTests {
    private func spaces(_ line: String, width: Int, before: String = "") -> Int {
        let text = (before + line) as NSString
        return Indentation(usesTabs: false, width: width)
            .spacesToNextStop(in: text, lineStart: (before as NSString).length, offset: text.length)
    }

    @Test func aLongLineReachesTheSameStops() {
        // Column 4,100 at a width of 3: two past a stop.
        #expect(spaces(String(repeating: "a", count: 4_100), width: 3) == 1)
        #expect(spaces(String(repeating: "a", count: 10_001), width: 3) == 1)
        #expect(spaces("a\t" + String(repeating: "a", count: 4_097), width: 3) == 1)
    }

    @Test func shortLinesAndTabs_GUARD() {
        #expect(spaces("", width: 4) == 4)
        #expect(spaces("a", width: 4) == 3)
        #expect(spaces("abcd", width: 4) == 4)
        #expect(spaces("a\tb", width: 4) == 3)
        #expect(spaces("ab", width: 4, before: "x\t\n") == 2)
    }
}
