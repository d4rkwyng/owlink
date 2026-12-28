import Foundation
import Testing
@testable import CedricCore

/// Multi-line setext headings in the outline (astra-408).
/// Line numbers are 0-based, matching `MarkdownOutline.Heading.line`.
@Suite struct MarkdownOutlineMultilineSetextTests {
    typealias H = MarkdownOutline.Heading

    // FIX: on 70bb0a7f the title kept only the first paragraph line.
    @Test func astra408TwoLineSetextJoinsBothLines() {
        let text = "intro line\nsecond zebra words\n==========="
        #expect(MarkdownOutline.headings(in: text) == [
            H(level: 1, title: "intro line second zebra words", line: 0),
        ])
    }

    // FIX: on 70bb0a7f the second and third paragraph lines were dropped.
    @Test func astra408ThreeLineSetextJoinsAllLines() {
        let text = "north wind\nsecond zebra\nfinal words\n----"
        #expect(MarkdownOutline.headings(in: text) == [
            H(level: 2, title: "north wind second zebra final words", line: 0),
        ])
    }

    // FIX: on 70bb0a7f continuation whitespace was never joined in, so the trim was untested.
    @Test func astra408SetextContinuationTrimsSurroundingSpace() {
        let text = "intro line\n   second zebra words   \n===="
        #expect(MarkdownOutline.headings(in: text) == [
            H(level: 1, title: "intro line second zebra words", line: 0),
        ])
    }

    // GUARD: a one-line setext heading already used that single line.
    @Test func astra408SingleLineSetextHeadingUnchanged() {
        let text = "Intro line\n===="
        #expect(MarkdownOutline.headings(in: text) == [
            H(level: 1, title: "Intro line", line: 0),
        ])
    }

    // GUARD: an ATX heading after a paragraph stays that heading alone.
    @Test func astra408AtxHeadingAfterAParagraphUnchanged() {
        let text = "intro line\nsecond zebra words\n# Later heading"
        #expect(MarkdownOutline.headings(in: text) == [
            H(level: 1, title: "Later heading", line: 2),
        ])
    }

    // GUARD: a blank line ends the paragraph, so a later "====" is not an underline.
    // Pinned to 70bb0a7f: the outline emits no heading for this text.
    @Test func astra408BlankLineThenEqualsIsNotAHeading() {
        let text = "intro line\n\n===="
        #expect(MarkdownOutline.headings(in: text) == [])
    }

    /// A log or a transcript saved as Markdown: hundreds of thousands of lines and no blank one. Each line was added to
    /// a copy of all the ones before it (100,000 lines took seconds, on the main thread in Open Quickly).
    @Test func aLongTextWithoutBlankLinesIsReadOnce() {
        let text = String(repeating: "Some prose about owls and the night sky.\n", count: 100_000) + "\n# End\n"
        let start = ContinuousClock.now
        #expect(MarkdownOutline.headings(in: text).map(\.title) == ["End"])
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func aSetextHeadingIsItsWholeParagraph() {
        let h = MarkdownOutline.headings(in: "one\n  two\nthree\n===\nfour\n---\n")
        #expect(h.map(\.title) == ["one two three", "four"])
        #expect(h.map(\.line) == [0, 4])
    }
}
