import Foundation
import Testing
@testable import CedricCore
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// A caret is where the characters beside it are, whatever the line's place in the text container.
@MainActor @Suite struct CaretRectTests {
    static func layout(_ text: String, _ style: (NSMutableParagraphStyle) -> Void) -> (NSTextContentStorage, NSTextLayoutManager) {
        let storage = NSTextContentStorage(), layout = NSTextLayoutManager()
        storage.addTextLayoutManager(layout)
        layout.textContainer = NSTextContainer(size: CGSize(width: 300, height: 0))
        let p = NSMutableParagraphStyle()
        style(p)
        #if canImport(AppKit)
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        #else
        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        #endif
        storage.attributedString = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: p])
        layout.ensureLayout(for: layout.documentRange)
        return (storage, layout)
    }

    /// Each character's rectangle has the caret before it on the side it is read from.
    func check(_ text: String, characters: Range<Int>, rightToLeft: Bool, _ style: (NSMutableParagraphStyle) -> Void = { _ in }) throws {
        let (storage, layout) = Self.layout(text, style)
        for i in characters {
            let at = try #require(storage.location(layout.documentRange.location, offsetBy: i))
            let next = try #require(storage.location(at, offsetBy: 1))
            var glyph = CGRect.null
            layout.enumerateTextSegments(in: try #require(NSTextRange(location: at, end: next)), type: .standard, options: []) { _, f, _, _ in
                glyph = f
                return false
            }
            let caret = try #require(layout.caretRect(at: at))
            #expect(abs(caret.minX - (rightToLeft ? glyph.maxX : glyph.minX)) < 1.5, "character \(i): caret \(caret.minX), glyph \(glyph)")
            #expect(abs(caret.midY - glyph.midY) < 1)
        }
    }

    @Test func inHebrewAfterAnotherLine() throws {
        // (The first paragraph alone would hide it: its whole fragment is moved instead.)
        try check("שלום עולם\nabc\nשלום עולם\n", characters: 14..<22, rightToLeft: true)
    }

    @Test func inARightAlignedLine() throws {
        try check("abc\nabcdef\n", characters: 4..<9, rightToLeft: false) { $0.alignment = .right }
    }

    @Test func inAnIndentedWrappedLine() throws {
        try check("abc def ghi " + String(repeating: "word ", count: 12) + "\n", characters: 45..<49, rightToLeft: false) {
            $0.firstLineHeadIndent = 30
            $0.headIndent = 60
        }
    }

    @Test func plainTextIsLeftAlone() throws {
        let (storage, layout) = Self.layout("abc\nabcdef\n") { _ in }
        let at = try #require(storage.location(layout.documentRange.location, offsetBy: 6))
        #expect(layout.caretOffset(at: at) == 0)
        try check("abc\nabcdef\n", characters: 4..<9, rightToLeft: false)
    }
}
