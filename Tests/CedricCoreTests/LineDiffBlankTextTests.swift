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
