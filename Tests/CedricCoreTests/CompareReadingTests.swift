import Foundation
import Testing
@testable import CedricCore

/// astra-90: VoiceOver had nothing to read in a file comparison.
@Suite struct CompareReadingTests {
    private func reading(_ a: String, _ b: String) -> CompareReading {
        let c = LineDiff.compareTexts(a, b)
        return CompareReading(left: c.left, right: c.right, rows: LineDiff.rows(c.ops))
    }

    @Test func eachRowSaysItsLineAndWhatHappened() {
        let r = reading("one\ntwo\nthree\n", "one\n2\nthree\nfour\n")
        #expect(r.text == "Line 1: one\nChanged, left line 2: two Right line 2: 2\nLine 3: three\nAdded, line 4: four")
        #expect(reading("a\nb\n", "b\n").text == "Removed, line 1: a\nLine 1: b")
    }

    @Test func rowsAndCharactersAgree() {
        let r = reading("é😀\nb\n", "é😀\nc\nd\n")
        var at = 0
        for row in 0..<3 {
            let range = r.range(ofRow: row)
            #expect(range.location == at)
            #expect(r.row(at: range.location) == row)
            #expect(r.row(at: range.location + range.length - 1) == row)
            at += range.length
        }
        #expect(at == r.length)
        #expect(r.string(in: r.range(ofRow: 0)) == "Line 1: é😀\n")
        #expect(r.row(at: r.length + 5) == 2)
    }

    @Test func placesOutsideAreAnswered() {
        let r = reading("", "")
        #expect(r.range(ofRow: 3).location == NSNotFound)
        #expect(r.row(at: 4) == 0)
        #expect(r.string(in: NSRange(location: 1, length: Int.max)) == nil)
        #expect(r.string(in: NSRange(location: NSNotFound, length: 0)) == nil)
    }
}
