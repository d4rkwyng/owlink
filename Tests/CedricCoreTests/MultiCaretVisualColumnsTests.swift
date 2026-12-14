import Foundation
import Testing
@testable import CedricCore

private final class CountingString: NSString {
    private let units: [unichar]
    nonisolated(unsafe) private(set) var reads = 0

    init(text: String) {
        units = Array(text.utf16)
        super.init()
    }

    override convenience init() { self.init(text: "") }
    required init?(coder: NSCoder) { return nil }

    override var length: Int { units.count }

    override func character(at index: Int) -> unichar {
        reads += 1
        return units[index]
    }
}

@Suite struct MultiCaretVisualColumnsTests {
    @Test("FIX - A thousand carets share one long line scan")
    func fixLongLine() {
        let text = String(repeating: "x", count: 20_000)
        let lines = LineIndex(text as NSString)
        let counted = CountingString(text: text)
        let offsets = Array(stride(from: 20, through: 20_000, by: 20))
        let columns = MultiCaret.visualColumns(of: offsets, in: counted, lines: lines)
        #expect(columns == offsets)
        #expect(counted.reads <= 2 * 20_000)
    }

    @Test("FIX - Tabs and surrogate pairs share one long line scan")
    func fixLongLineWithTabsAndEmoji() {
        let text = String(repeating: "a\t😀", count: 4_000)
        let plain = text as NSString
        let lines = LineIndex(plain)
        let counted = CountingString(text: text)
        let offsets = Array(stride(from: 0, through: plain.length, by: 12))
        let expected = offsets.map { MultiCaret.visualColumn(of: $0, in: plain, lines: lines) }
        let columns = MultiCaret.visualColumns(of: offsets, in: counted, lines: lines)
        #expect(columns == expected)
        #expect(counted.reads <= 2 * plain.length)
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
}
