import Foundation
import Testing
@testable import CedricCore

/// Fix Typos in JavaScript and TypeScript: the code inside a template string's `${ }` isn't spelling.
@Suite struct TemplateSpellScopeTests {
    // Like both Fix Typos callers: the tokens of the lines the range touches.
    private func checked(_ text: String, _ language: Language = .javascript, selecting part: String? = nil) -> [String] {
        let ns = text as NSString, index = LineIndex(ns), engine = HighlightEngine(language: language)
        let range = part.map { ns.range(of: $0) } ?? NSRange(location: 0, length: ns.length)
        let first = index.line(containing: range.location), last = index.line(containing: NSMaxRange(range))
        let tokens = engine.tokens(forLines: first..<(last + 1), in: ns, index: index)
        return SpellScope.ranges(language: language, tokens: tokens, in: range, text: ns).map { ns.substring(with: $0) }
    }

    @Test(arguments: [Language.javascript, .typescript])
    func aNameInATemplateIsSkippedAndItsTextIsNot(_ language: Language) {
        let text = "const recieve = 1; const s = `🦉 teh ${ recieve } midle ${recieve} endd`;"
        #expect(checked(text, language) == ["`🦉 teh ", " midle ", " endd`"])
        #expect(checked(text, language, selecting: " recieve } mid") == [" mid"])
    }

    @Test func bracesAndQuotesInsideTheExpression() {
        #expect(checked(#"`a ${fn({key: "}", other: '}'}) + recieve} b`"#) == ["`a ", " b`"])
    }

    @Test func aNestedTemplateHidesTheCodeAroundIt() {
        let words = checked("`start ${ok ? `inner ${recieve}` : adress} end`").joined(separator: "|")
        #expect(!words.contains("recieve") && !words.contains("adress"), "\(words)")
        #expect(words.contains("start") && words.contains("end"), "\(words)")
    }

    @Test func anExpressionOverSeveralLines() {
        let text = "`start ${fn(\n  1) + adress} after\nend ${recieve}`"
        #expect(checked(text) == ["`start ", " after", "end ", "`"])
        #expect(checked(text, selecting: "adress} aft") == [" aft"])
    }

    @Test func everythingElseIsCheckedAsBefore() {
        #expect(checked(#"`a \${word} \` b`; "${word}"; '{word}'; // ${word}"#) == [#"`a \${word} \` b`"#, #""${word}""#, "'{word}'", "// ${word}"])
        #expect(checked("`plain teh`") == ["`plain teh`"])
        #expect(checked(#""${word}""#, .python) == [#""${word}""#])
    }
}
