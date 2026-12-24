import Foundation
import Testing
@testable import CedricCore

/// The text sent for a hint when what is on screen is over the cap by itself: whole lines (astra-777), and in one very
/// long line the part around the caret, not the line's first 8 KB (astra-729).
@Suite struct WindowAroundTheCaretTests {
    private func window(_ text: String, visible: NSRange? = nil, caret: Int?, maxUTF8: Int? = OwlContextWindow.byteCap) -> OwlContextWindow {
        let ns = text as NSString
        return OwlContextWindow(text: ns, visible: visible ?? NSRange(location: 0, length: ns.length), selection: caret.map { NSRange(location: $0, length: 0) },
                                fileName: "a.txt", language: "plain", documentID: UUID(), editGeneration: 1, maxUTF8: maxUTF8)
    }

    @Test(arguments: ["word ", "語の", "😀a"], [nil, OwlContextWindow.byteCap] as [Int?])
    func aLongLineIsCutAroundTheCaret(piece: String, maxUTF8: Int?) throws {
        let text = String(repeating: piece, count: 20_000 / (piece as NSString).length), ns = text as NSString
        for caret in [0, 14_000, 9_001, ns.length - 1, ns.length] {
            let w = window(text, caret: caret, maxUTF8: maxUTF8), got = w.context.text
            let end = w.offset + (got as NSString).length
            #expect(w.offset <= caret && caret <= end, "caret \(caret) in \(w.offset)..<\(end)")
            // Not at its very edge, unless that is the line's.
            #expect((w.offset == 0 || caret - w.offset > 500) && (end >= ns.length - 1 || end - caret > 500), "caret \(caret) in \(w.offset)..<\(end)")
            #expect((got as NSString).length <= OwlContextWindow.byteCap && got.utf8.count <= maxUTF8 ?? .max)
            #expect(got.utf8.count > 7_000 || maxUTF8 == nil, "\(got.utf8.count) bytes: the room is used")
            #expect(ns.substring(with: NSRange(location: w.offset, length: (got as NSString).length)) == got)
            #expect(!got.unicodeScalars.contains("\u{FFFD}"))
            #expect(w.context.selection?.location == caret - w.offset)
        }
    }

    @Test func manyVisibleLinesAreSentWhole() {
        let text = (1...600).map { "Line number \($0) of the notes." }.joined(separator: "\n") + "\n", ns = text as NSString
        let far = ns.range(of: "Line number 500 ").location
        for caret in [nil, 10, far] as [Int?] {
            let w = window(text, caret: caret), got = w.context.text
            #expect(got.hasPrefix("Line number") && got.hasSuffix("notes.\n"), "\(got.suffix(30))")
            #expect(got.utf8.count <= OwlContextWindow.byteCap && got.utf8.count > 8_000)
            #expect(got.contains("Line number \(caret == far ? 500 : 1) of"))
        }
    }

    /// GUARD: a caret off the screen doesn't pull the window away from what is on it.
    @Test func aCaretOffScreenIsLeftOut() {
        let text = String(repeating: "x", count: 15_000) + "\n" + String(repeating: "tail line\n", count: 3_000)
        let w = window(text, visible: NSRange(location: 0, length: 15_000), caret: (text as NSString).length)
        #expect(w.offset == 0 && w.context.text.hasPrefix("xxx"))
    }
}
