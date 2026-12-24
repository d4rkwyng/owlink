import Testing
@testable import CedricCore

@Suite struct LineDiffBlankTextTests {
    @Test("FIX - A single newline is one empty line")
    func fixSingleBlankLine() {
        #expect(LineDiff.lines("\n") == [""])
    }

    @Test("FIX - Adding a second blank line produces one added row")
    func fixAddingBlankLine() {
        let ops = LineDiff.diff(LineDiff.lines("\n"), LineDiff.lines("\n\n"))
        let rows = LineDiff.rows(ops)
        #expect(rows.map(\.kind) == [.same, .added])
    }

    @Test("GUARD - Empty text and trailing newlines retain their line counts")
    func guardLineSplitting() {
        #expect(LineDiff.lines("") == [])
        #expect(LineDiff.lines("a\n") == ["a"])
        #expect(LineDiff.lines("a\n\n") == ["a", ""])
        #expect(LineDiff.lines("a") == ["a"])
    }

    @Test("GUARD - Applying a line diff reconstructs the target lines")
    func guardDiffRoundTrip() {
        let a = LineDiff.lines("a\nb\n")
        let b = LineDiff.lines("a\nc\n")
        let ops = LineDiff.diff(a, b)
        #expect(LineDiff.apply(ops, a: a, b: b) == b)
    }
}

/// astra-619: a cancelled compare kept a core busy until the diff ended.
@Suite struct LineDiffCancelTests {
    @Test func aCancelStopsTheSearch() {
        let a = (0..<3000).map { "a\($0)" }.joined(separator: "\n"), b = (0..<3000).map { "b\($0)" }.joined(separator: "\n")
        var asked = 0
        let c = LineDiff.compareTexts(a, b, isCancelled: { asked += 1; return asked == 2 })
        #expect(asked == 2, "it went on after the cancel, or never asked")
        #expect(LineDiff.apply(c.ops, a: c.left, b: c.right) == c.right)
    }
}
