import Foundation
import Testing
@testable import CedricCore

@Suite struct StyleCheckCapitalTests {
    static let on = StyleCheck.Settings()

    func hints(_ text: String, language: String = "markdown", file: String? = "a.md",
               settings: StyleCheck.Settings? = Self.on) -> [OwlHint] {
        let ctx = OwlContext(fileName: file, language: language, text: text, textStart: 0,
                             visibleRange: NSRange(location: 0, length: (text as NSString).length), selection: nil,
                             documentID: UUID(), editGeneration: 1)
        return RulesHintProvider().check(ctx, facts: OwlDocumentFacts(styleCheck: settings)).filter { StyleCheck.isStyleHint($0.id) }
    }

    func apply(_ h: OwlHint, _ text: String) -> String {
        (text as NSString).replacingCharacters(in: h.range!, with: h.replacement!)
    }

    @Test("FIX - Cutting a filler preserves the fi ligature")
    func fixPreservesFiLigature() throws {
        let text = "Basically, \u{FB01}le this.\n"
        let h = try #require(hints(text).first)
        #expect(apply(h, text) == "\u{FB01}le this.\n")
    }

    @Test("FIX - Cutting a filler preserves sharp S")
    func fixPreservesSharpS() throws {
        let text = "Basically, \u{00DF}eta is here.\n"
        let h = try #require(hints(text).first)
        #expect(apply(h, text) == "\u{00DF}eta is here.\n")
    }

    @Test("GUARD - Cutting a filler capitalizes an ASCII letter")
    func guardCapitalizesASCII() throws {
        let text = "Basically, we planned it.\n"
        let h = try #require(hints(text).first)
        #expect(apply(h, text) == "We planned it.\n")
    }

    @Test("GUARD - Cutting a filler capitalizes an accented letter")
    func guardCapitalizesAccentedLetter() throws {
        let text = "Basically, \u{00E9}t\u{00E9} is here.\n"
        let h = try #require(hints(text).first)
        #expect(apply(h, text) == "\u{00C9}t\u{00E9} is here.\n")
    }

    @Test("GUARD - Cutting a filler keeps the combining mark after a capitalised Greek letter")
    func guardPreservesGreekCombiningMark() throws {
        let text = "Basically, \u{03B1}\u{0345} is here.\n"
        let h = try #require(hints(text).first)
        #expect(apply(h, text) == "\u{0391}\u{0345} is here.\n")
    }
}
