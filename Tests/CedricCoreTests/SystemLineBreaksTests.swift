import Foundation
import Testing
@testable import CedricCore

/// A mixed file's line endings through the edits a text view makes itself, against a model that knows each break.
@Suite struct SystemLineBreaksTests {
    /// The text as (character, ending) pairs, and the undo history as whole texts: what the endings must be.
    private struct Model {
        typealias Unit = (c: unichar, ending: LineEnding?)
        var units: [Unit]
        var text: NSString { NSString(characters: units.map(\.c), length: units.count) }
        var endings: [LineEnding] { units.compactMap(\.ending) }
        func newlines(_ r: NSRange) -> [Int] { (0..<r.length).filter { units[r.location + $0].c == 10 } }
    }

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    private func units(_ s: String, _ ending: LineEnding) -> [Model.Unit] {
        s.utf16.map { ($0, $0 == 10 ? ending : nil) }
    }

    /// 200 runs of typing, deleting, replacing, Undo and Redo. `widened`: the storage reports more than what changed.
    @Test(arguments: [false, true]) func everyBreakKeepsItsEnding(widened: Bool) {
        for seed in 1...200 {
            var g = Random(state: UInt64(seed) &* 977)
            var m = Model(units: [])
            for _ in 0..<12 {
                m.units += units(["a", "", "bc"].randomElement(using: &g)! + "\n", Bool.random(using: &g) ? .crlf : .lf)
            }
            var others: [Int] = []
            for (i, u) in m.units.enumerated() where u.ending == .crlf { others.append(LineBreaks.entry(i, .crlf)) }
            var breaks = LineBreaks(dominant: .lf, others: others)
            var system = SystemLineBreaks()
            typealias Step = (range: NSRange, old: [Model.Unit], new: [Model.Unit])
            var undo: [Step] = [], redo: [Step] = []

            func apply(_ range: NSRange, _ new: [Model.Unit], _ origin: SystemLineBreaks.Origin) {
                var reported = range
                if widened {
                    let a = Int.random(in: 0...min(3, range.location), using: &g)
                    let b = Int.random(in: 0...min(3, m.units.count - NSMaxRange(range)), using: &g)
                    reported = NSRange(location: range.location - a, length: range.length + a + b)
                }
                let old = m.newlines(reported)
                m.units.replaceSubrange(range.location..<NSMaxRange(range), with: new)
                system.note(reported, newLength: reported.length + new.count - range.length, oldNewlines: old,
                            asked: widened || origin == .edit ? (range, new.count) : nil, in: m.text, origin: origin, breaks: &breaks)
            }

            for step in 0..<60 {
                switch Int.random(in: 0..<10, using: &g) {
                case 0...5:
                    let at = Int.random(in: 0...m.units.count, using: &g)
                    let range = NSRange(location: at, length: min(m.units.count - at, [0, 1, 1, 2, 4].randomElement(using: &g)!))
                    let new = units(["", "x", "\n", "y\n", "😀"].randomElement(using: &g)!, .lf)
                    undo.append((range, Array(m.units[range.location..<NSMaxRange(range)]), new))
                    redo = []
                    apply(range, new, .edit)
                case 6...8:
                    guard let s = undo.popLast() else { continue }
                    redo.append(s)
                    apply(NSRange(location: s.range.location, length: s.new.count), s.old, .undo)
                default:
                    guard let s = redo.popLast() else { continue }
                    undo.append(s)
                    apply(s.range, s.new, .redo)
                }
                guard breaks.endings(in: m.text as String) == m.endings else {
                    Issue.record("seed \(seed), step \(step)")
                    break
                }
            }
        }
    }

    /// Backspace three times, taken back by one Undo.
    @Test func oneUndoOfSeveralDeletions() {
        var breaks = LineBreaks(dominant: .lf, others: [LineBreaks.entry(1, .crlf), LineBreaks.entry(5, .crlf)])
        var s = SystemLineBreaks()
        // "a\r\nb\nc\r\n": the "\n" after "b", "b", and the CRLF after "a".
        s.note(NSRange(location: 3, length: 1), newLength: 0, oldNewlines: [0], asked: nil, in: "a\nbc\n", origin: .edit, breaks: &breaks)
        s.note(NSRange(location: 2, length: 1), newLength: 0, oldNewlines: [], asked: nil, in: "a\nc\n", origin: .edit, breaks: &breaks)
        s.note(NSRange(location: 1, length: 1), newLength: 0, oldNewlines: [0], asked: nil, in: "ac\n", origin: .edit, breaks: &breaks)
        #expect(breaks.endings(in: "ac\n") == [.crlf])
        s.note(NSRange(location: 1, length: 0), newLength: 3, oldNewlines: [], asked: nil, in: "a\nb\nc\n", origin: .undo, breaks: &breaks)
        #expect(breaks.endings(in: "a\nb\nc\n") == [.crlf, .lf, .crlf])
        s.note(NSRange(location: 1, length: 3), newLength: 0, oldNewlines: [0, 2], asked: nil, in: "ac\n", origin: .redo, breaks: &breaks)
        #expect(breaks.endings(in: "ac\n") == [.crlf])
    }

    /// Return typed over a CRLF, then a letter, taken back by one Undo: the break is the CRLF again.
    @Test func undoOfReturnTypedOverABreak() {
        var breaks = LineBreaks(dominant: .lf, others: [LineBreaks.entry(1, .crlf)])
        var s = SystemLineBreaks()
        s.note(NSRange(location: 1, length: 1), newLength: 1, oldNewlines: [0], asked: (NSRange(location: 1, length: 1), 1),
               in: "a\nb\n", origin: .edit, breaks: &breaks)
        #expect(breaks.endings(in: "a\nb\n") == [.lf, .lf])
        s.note(NSRange(location: 2, length: 0), newLength: 1, oldNewlines: [], asked: (NSRange(location: 2, length: 0), 1),
               in: "a\nxb\n", origin: .edit, breaks: &breaks)
        s.note(NSRange(location: 1, length: 2), newLength: 1, oldNewlines: [0], asked: nil, in: "a\nb\n", origin: .undo, breaks: &breaks)
        #expect(breaks.endings(in: "a\nb\n") == [.crlf, .lf])
    }

    /// The system's Replace All reports one range from the first match to the last: the breaks between them stay.
    @Test func aReportOfSeveralReplacementsKeepsTheBreaksBetweenThem() {
        // "x\r\nx\nx\r\n" with each x made "yy".
        var breaks = LineBreaks(dominant: .lf, others: [LineBreaks.entry(1, .crlf), LineBreaks.entry(5, .crlf)])
        var s = SystemLineBreaks()
        s.note(NSRange(location: 0, length: 5), newLength: 8, oldNewlines: [1, 3], asked: nil, in: "yy\nyy\nyy\n", origin: .edit, breaks: &breaks)
        #expect(breaks.endings(in: "yy\nyy\nyy\n") == [.crlf, .lf, .crlf])
    }
}
