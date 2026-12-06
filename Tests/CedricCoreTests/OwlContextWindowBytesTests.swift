import Foundation
import Testing
@testable import CedricCore

/// The 8 KB window is 8,192 UTF-8 bytes of text, not 8,192 UTF-16 units: accents,
/// CJK and emoji take 2 to 4 bytes each, so a units cap let 24 KB through.
@Suite struct OwlContextWindowBytesTests {
    private func window(_ text: String, visible: NSRange) -> OwlContextWindow {
        OwlContextWindow(text: text as NSString, visible: visible, selection: nil, fileName: nil,
                         language: "markdown", documentID: UUID(), editGeneration: 1)
    }

    /// Mixed é (2 bytes), 漢字 (3 each), 😀 (4, a surrogate pair) and a family
    /// emoji (a ZWJ sequence), one line at a time, well past the cap.
    private func mixed(lines: Int) -> String {
        (0..<lines).map { i in
            "Line \(i): " + String(repeating: "café 漢字 😀 naïve 👨‍👩‍👧 résumé 日本語のテキスト ", count: 4) + "\n"
        }.joined()
    }

    @Test func aMultiByteWindowIsAtMost8192Utf8BytesAndAPrefix() {
        let text = mixed(lines: 600)
        #expect(text.utf8.count > 30_000)
        let w = window(text, visible: NSRange(location: 0, length: 300))
        let sent = w.context.text
        #expect(sent.utf8.count <= 8192, "\(sent.utf8.count) bytes")
        #expect(sent.utf8.count > 8000, "no more trimmed than needed: \(sent.utf8.count)")
        #expect(String(validatingUTF8: Array(sent.utf8CString)) == sent, "valid UTF-8")
        #expect(text.hasPrefix(sent), "a prefix of the original")
        #expect(w.offset == 0 && !w.isWholeDocument)
    }

    @Test func aWindowInTheMiddleIsAContiguousSliceThatKeepsTheVisibleText() {
        let text = mixed(lines: 600) as NSString
        let visible = NSRange(location: text.length / 2, length: 400)
        let w = window(text as String, visible: visible)
        let sent = w.context.text
        #expect(sent.utf8.count <= 8192, "\(sent.utf8.count) bytes")
        #expect(text.substring(with: NSRange(location: w.offset, length: (sent as NSString).length)) == sent, "a slice of the original")
        let local = w.context.visibleRange
        #expect(local.length == 400, "the visible text is inside the excerpt: \(local)")
    }

    @Test func aShortCjkDocumentUnderTheUnitsCapIsStillCutAtTheByteCap() {
        // 5,000 CJK characters: 5,000 UTF-16 units (under 8,192) but 15,000 bytes.
        let text = String(repeating: "漢字かな", count: 1250)
        #expect(text.utf16.count == 5000 && text.utf8.count == 15_000)
        let w = window(text, visible: NSRange(location: 0, length: 100))
        #expect(w.context.text.utf8.count <= 8192, "\(w.context.text.utf8.count) bytes")
        #expect(!w.isWholeDocument)
        #expect(text.hasPrefix(w.context.text))
    }

    @Test func theCutNeverSplitsASurrogatePairOrAnEmojiSequence() {
        // Every 4-byte emoji and every ZWJ family sequence: whatever byte the cap
        // lands on, the text still ends and starts on whole characters.
        for pad in 0..<12 {
            let text = String(repeating: "a", count: pad) + String(repeating: "😀👨‍👩‍👧", count: 900)
            let sent = window(text, visible: NSRange(location: 0, length: 10)).context.text
            #expect(sent.utf8.count <= 8192)
            #expect(text.hasPrefix(sent))
            let ns = sent as NSString
            #expect(ns.rangeOfComposedCharacterSequence(at: ns.length - 1).location + ns.rangeOfComposedCharacterSequence(at: ns.length - 1).length == ns.length)
            #expect(!ns.character(at: ns.length - 1).isHighSurrogate, "pad \(pad)")
        }
    }

    @Test func plainAsciiIsUnchanged() {
        let text = String(repeating: "abcdefghi\n", count: 2000)   // 20,000 bytes
        let w = window(text, visible: NSRange(location: 0, length: 50))
        #expect(w.context.text.utf8.count <= 8192 && w.context.text.utf16.count <= 8192)
        let small = window("hello\n", visible: NSRange(location: 0, length: 0))
        #expect(small.isWholeDocument && small.context.text == "hello\n")
    }
}

private extension unichar {
    var isHighSurrogate: Bool { (0xD800...0xDBFF).contains(self) }
}
