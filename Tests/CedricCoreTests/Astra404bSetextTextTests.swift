import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra404bSetextTextTests {
    func scanner(_ language: Language, _ text: String) -> FoldScanner {
        let ns = text as NSString
        let index = LineIndex(ns)
        let fences = FenceIndex()
        return FoldScanner(language: language, text: ns, index: index,
                           inFence: language == .markdown ? { fences.isInFence(ns, index: index, line: $0) } : nil)
    }

    func region(_ language: Language, _ text: String, _ line: Int) -> ClosedRange<Int>? {
        scanner(language, text).region(at: line).map { $0.header...$0.last }
    }

    @Test func astra404bListItemBeforeDashesIsNotSetext() {
        // FIX: a list item above "---" is not Setext text, so the fold runs through "tail".
        let bullet = "## H\nalpha\n- item\n---\ntail\n## Next"
        #expect(region(.markdown, bullet, 0) == 0...4)
        let ordered = "## H\nalpha\n1. item\n---\ntail\n## Next"
        #expect(region(.markdown, ordered, 0) == 0...4)
    }

    @Test func astra404bQuoteLineBeforeDashesIsNotSetext() {
        // FIX: a block quote line above "---" is not Setext text, so the fold runs through "tail".
        let md = "## H\nalpha\n> quote\n---\ntail\n## Next"
        #expect(region(.markdown, md, 0) == 0...4)
    }

    @Test func astra404bIndentedCodeLineBeforeDashesIsNotSetext() {
        // FIX: an indented code line above "---" is not Setext text, so the fold runs through "tail".
        let md = "## H\nalpha\n\n    code\n---\ntail\n## Next"
        #expect(region(.markdown, md, 0) == 0...5)
    }

    @Test func astra404bClosingFenceBeforeDashesIsNotSetext() {
        // GUARD: the closing fence line is inside the fence, so "---" under it does not end the fold.
        let md = "## H\nalpha\n```\ncode\n```\n---\ntail\n## Next"
        #expect(region(.markdown, md, 0) == 0...6)
    }

    @Test func astra404bParagraphLineStillMakesASetextHeading() {
        // GUARD: a paragraph line above an underline is still a Setext heading.
        let dashes = "## H\nalpha\nTitle\n---\ntail\n## Next"
        #expect(region(.markdown, dashes, 0) == 0...1)
        let equals = "# A\nx\nB\n===\ny"
        #expect(region(.markdown, equals, 0) == 0...1)
        let continued = "## H\nalpha\nTitle\n    more\n---\ntail"
        #expect(region(.markdown, continued, 0) == 0...1)
    }

    @Test func astra404bACrLfFileOpensAsLfSoSetextStillWorks() throws {
        // GUARD: opening a CRLF file normalises to LF, so a Setext underline still ends the fold.
        // This pins the LF normalisation: Folding never sees "\r", so the underline parser needs no CR handling.
        let raw = "## H\r\nalpha\r\nTitle\r\n---\r\ntail\r\n## Next\r\n"
        let decoded = try #require(TextCodec.decode(Data(raw.utf8)))
        #expect(!decoded.text.contains("\r"))
        #expect(region(.markdown, decoded.text, 0) == 0...1)
    }
}
