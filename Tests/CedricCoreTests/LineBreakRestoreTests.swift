import Foundation
import Testing
@testable import CedricCore

@Suite struct LineBreakRestoreTests {
    // FIX: One insertion per restored break shifts the surviving suffix repeatedly.
    @Test func undoFirstHalfScalesWithFileSize() {
        func bestCPU(megabytes: Int) -> Double {
            // 20 bytes per group. Undo restores as many records as survive after it.
            let file = String(repeating: "aaaaa\nbbbbb\ncccccc\r\n", count: megabytes * 50_000)
            let (normalized, original) = LineBreaks.read(file, dominant: .lf)
            let text = normalized as NSString
            let half = NSRange(location: 0, length: text.length / 2)
            var best = Double.infinity
            for _ in 0..<3 {
                var breaks = original
                let removed = breaks.replace(half, newLength: 0)
                breaks.replace(NSRange(location: 0, length: 0), newLength: half.length)

                let start = Timing.threadCPU()
                let left = breaks.restore(removed, at: 0, within: half, in: text)
                best = min(best, Timing.threadCPU() - start)
                #expect(left.isEmpty)
                #expect(breaks == original)
            }
            return best
        }

        let small = bestCPU(megabytes: 1)
        let large = bestCPU(megabytes: 5)
        // Allow more than twice the linear ratio, well below quadratic growth (25x).
        #expect(large / small < 12)
    }

    // GUARD: Unrestored offsets stay relative to the original edit for a later retry.
    @Test func partialRestoreReturnsRelativeOffsetsForRetry() {
        let entry = LineBreaks.entry
        let removed = [entry(0, .cr), entry(1, .crlf), entry(2, .cr), entry(3, .crlf), entry(4, .cr)]
        var breaks = LineBreaks(dominant: .lf)
        let text: NSString = "🙂\nx\n\n"
        let left = breaks.restore(removed, at: 2, within: NSRange(location: 3, length: 4), in: text)
        // Outside the range, no longer a newline, and past the end of the text.
        #expect(left == [removed[0], removed[1], removed[4]])
        #expect(breaks.others == [entry(4, .cr), entry(5, .crlf)])
        #expect(breaks.counts == [0, 1, 1])

        let rest = breaks.restore(left, at: 2, within: NSRange(location: 2, length: 1), in: text)
        #expect(rest == [removed[1], removed[4]])
        #expect(breaks.others == [entry(2, .cr), entry(4, .cr), entry(5, .crlf)])
        #expect(breaks.counts == [0, 1, 2])
    }

    // GUARD: Sorting unordered input must preserve the first kind at a duplicate offset.
    @Test func unorderedDuplicatesKeepFirstKind() {
        let entry = LineBreaks.entry
        let removed = [entry(5, .crlf), entry(1, .cr), entry(1, .crlf)]
        var breaks = LineBreaks(dominant: .lf)
        let text: NSString = "a\nbcd\n"
        let left = breaks.restore(removed, at: 0, within: NSRange(location: 0, length: text.length), in: text)
        #expect(left.isEmpty)
        #expect(breaks.others == [entry(1, .cr), entry(5, .crlf)])
        #expect(breaks.counts == [0, 1, 1])
    }

    // GUARD: Existing breaks take precedence over restored entries at the same offset.
    @Test func existingAndFirstRestoredKindsWin() {
        let entry = LineBreaks.entry
        var breaks = LineBreaks(dominant: .lf, others: [entry(0, .cr), entry(3, .crlf), entry(6, .cr)])
        let removed = [entry(5, .crlf), entry(1, .cr), entry(1, .crlf), entry(2, .lf), entry(3, .cr)]
        let range = NSRange(location: 1, length: 5)
        let left = breaks.restore(removed, at: 0, within: range, in: "\n\n\n\n\n\n\n")
        #expect(left.isEmpty)
        #expect(breaks.others == [entry(0, .cr), entry(1, .cr), entry(3, .crlf), entry(5, .crlf), entry(6, .cr)])
        #expect(breaks.counts == [0, 2, 3])
    }
}
