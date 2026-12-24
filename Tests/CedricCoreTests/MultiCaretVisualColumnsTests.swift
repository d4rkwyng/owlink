import Foundation
import Testing
@testable import CedricCore

/// Counts the UTF-16 units a scan reads.
private final class Reads {
    private let units: [unichar]
    nonisolated(unsafe) private(set) var count = 0

    init(_ text: String) { units = Array(text.utf16) }

    func unit(_ i: Int) -> unichar {
        count += 1
        return units[i]
    }
}

@Suite struct MultiCaretVisualColumnsTests {
    @Test("FIX - A thousand carets share one long line scan")
    func fixLongLine() {
        let text = String(repeating: "x", count: 20_000)
        let lines = LineIndex(text as NSString)
        let counted = Reads(text)
        let offsets = Array(stride(from: 20, through: 20_000, by: 20))
        let columns = MultiCaret.visualColumns(of: offsets, lines: lines, tabWidth: 4, unit: counted.unit)
        #expect(columns == offsets)
        #expect(counted.count <= 2 * 20_000)
    }

    @Test("FIX - Tabs and surrogate pairs share one long line scan")
    func fixLongLineWithTabsAndEmoji() {
        let text = String(repeating: "a\t😀", count: 4_000)
        let plain = text as NSString
        let lines = LineIndex(plain)
        let counted = Reads(text)
        let offsets = Array(stride(from: 0, through: plain.length, by: 12))
        let expected = offsets.map { MultiCaret.visualColumn(of: $0, in: plain, lines: lines) }
        let columns = MultiCaret.visualColumns(of: offsets, lines: lines, tabWidth: 4, unit: counted.unit)
        #expect(columns == expected)
        #expect(counted.count <= 2 * plain.length)
    }

    @Test("GUARD - Unsorted offsets and duplicates keep their order across lines")
    func guardInputOrder() {
        let text = "ab\tc\n\td😀e\nxyz" as NSString
        let lines = LineIndex(text)
        let offsets = [13, 3, 9, 5, 3, 0, 11, 6, 4, 9, 14]
        for width in [4, 8] {
            let expected = offsets.map { MultiCaret.visualColumn(of: $0, in: text, lines: lines, tabWidth: width) }
            #expect(MultiCaret.visualColumns(of: offsets, in: text, lines: lines, tabWidth: width) == expected)
        }
    }

    @Test("GUARD - Tabs advance to a stop and surrogate pairs count once")
    func guardTabAndSurrogateColumns() {
        let tab = "a\tb" as NSString
        let emoji = "😀x" as NSString
        #expect(MultiCaret.visualColumns(of: [0, 1, 2, 3], in: tab, lines: LineIndex(tab), tabWidth: 4) == [0, 1, 4, 5])
        #expect(MultiCaret.visualColumns(of: [0, 2, 3], in: emoji, lines: LineIndex(emoji)) == [0, 1, 2])
    }

    @Test("GUARD - Empty input and end offsets with and without a final newline")
    func guardEmptyAndEndOffsets() {
        let text = "a" as NSString
        let trailing = "a\n" as NSString
        #expect(MultiCaret.visualColumns(of: [], in: text, lines: LineIndex(text)) == [])
        #expect(MultiCaret.visualColumns(of: [1], in: text, lines: LineIndex(text)) == [1])
        #expect(MultiCaret.visualColumns(of: [1, 2], in: trailing, lines: LineIndex(trailing)) == [1, 0])
    }

    /// astra-77: an accent or a variation selector of its own counted as a column.
    @Test func aCharacterOfSeveralUnitsIsOneColumn() {
        let text = "e\u{301}e\u{301}xy\nabcdef\n\u{2764}\u{FE0F}ab\n\u{1F469}\u{200D}\u{1F4BB}z" as NSString
        let lines = LineIndex(text)
        #expect(MultiCaret.visualColumn(of: 4, in: text, lines: lines) == 2)
        #expect(MultiCaret.visualColumn(of: 5, in: text, lines: lines) == 3)
        // Below the caret after the x: after the c.
        let below = MultiCaret.caretBeside([MultiCaret.Caret(anchor: 5, head: 5)], below: true, in: text, lines: lines)
        #expect(below?.head == 7 + 3)
        let heart = lines.starts[2], joined = lines.starts[3]
        #expect(MultiCaret.visualColumns(of: [heart + 2, heart + 3, joined + 5, joined + 6], in: text, lines: lines) == [1, 2, 1, 2])
    }

    /// astra-116: ⌥⌫ with several carets left half of a joined emoji.
    @Test func aWordMoveNeverStopsInsideAnEmoji() {
        let joined = "\u{1F469}\u{200D}\u{1F4BB}"
        let text = "a \(joined) b" as NSString
        #expect(MultiCaret.wordLeft(7, in: text) == 2)
        #expect(MultiCaret.wordRight(2, in: text) == 7)
        #expect(MultiCaret.wordLeft(text.length, in: text) == 8)
        #expect(MultiCaret.wordRight(0, in: text) == 1)
    }
}
