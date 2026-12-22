import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra827LongLongTests {
    private func doubledWordHint(_ text: String, language: String = "plain") -> OwlHint? {
        let context = OwlContext(fileName: nil, language: language, text: text, textStart: 0,
                                 visibleRange: NSRange(location: 0, length: 0), selection: nil,
                                 documentID: UUID(), editGeneration: 0)
        return RulesHintProvider().check(context, facts: .init()).first { $0.id == RulesHintProvider.duplicateWordID }
    }

    @Test(arguments: ["plain", "markdown"])
    func astra827FixMidSentence(language: String) {
        #expect(doubledWordHint("It happened a long long time ago.", language: language) == nil)
    }

    @Test func astra827FixCapitalizedRepeat() {
        #expect(doubledWordHint("Long long ago") == nil)
    }

    @Test(arguments: ["First line.\nlong long\n", "First line.\nlong long"])
    func astra827FixLastLine(text: String) {
        #expect(doubledWordHint(text) == nil)
    }

    @Test func astra827FixOnlyRealDoubles() throws {
        let text = "A long long walk to the the lake took a long long time. On the the way back, we had a long long talk."
        let hint = try #require(doubledWordHint(text))
        #expect(hint.range == (text as NSString).range(of: " the lake took a long long time. On the the"))
        #expect(hint.replacement == " lake took a long long time. On the")
        #expect(hint.title == "2 words typed twice. Fix them?")
    }

    @Test func astra827GuardRealDoubleAtEndWithoutNewline() throws {
        let text = "First line.\nFix the the"
        let hint = try #require(doubledWordHint(text))
        #expect(hint.range == (text as NSString).range(of: " the", options: .backwards))
        #expect(hint.replacement == "")
    }
}
