import Foundation
import Testing
@testable import CedricCore

@Suite struct OwlMarkdownProseTests {
    private func hints(_ text: String, language: String = "markdown", textStart: Int = 0) -> [OwlHint] {
        let context = OwlContext(fileName: nil, language: language, text: text, textStart: textStart,
                                 visibleRange: NSRange(location: 0, length: 0), selection: nil,
                                 documentID: UUID(), editGeneration: 0, isWholeDocument: textStart == 0)
        return RulesHintProvider().check(context, facts: .init(isWholeDocument: textStart == 0))
    }

    private func expectNoFixes(_ text: String) {
        let found = hints(text)
        #expect(found.first { $0.id == RulesHintProvider.duplicateWordID } == nil)
        #expect(found.first { $0.id == RulesHintProvider.doubleSpaceID } == nil)
    }

    @Test("FIX - YAML front matter")
    func frontMatter() {
        expectNoFixes("---\ntitle: the the cat\nsummary: One.  Two. Three.  Four. Five.\n---\nBody.")
    }

    @Test("FIX - YAML front matter closed by dots")
    func frontMatterDots() {
        expectNoFixes("---\ntitle: the the cat.  Two. Three.  Four. Five.\n...\nBody.")
    }

    @Test("FIX - indented code immediately after front matter")
    func indentedAfterFrontMatter() {
        expectNoFixes("---\ntitle: Cat\n---\n    the the cat.  Two. Three.  Four. Five.")
    }

    @Test("FIX - indented code", arguments: ["    ", "\t"])
    func indentedCode(indent: String) {
        expectNoFixes("Example:\n\n\(indent)the the cat\n\(indent)One.  Two. Three.  Four. Five.")
    }

    @Test("FIX - table row")
    func tableRow() {
        expectNoFixes("  | the the cat | One.  Two. Three.  Four. Five. |")
    }

    @Test("FIX - table row without a leading pipe")
    func tableRowWithoutLeadingPipe() {
        expectNoFixes("the the cat | One.  Two. Three.  Four. Five. | End")
    }

    @Test("GUARD - prose between thematic breaks")
    func thematicBreaks() throws {
        let text = "---\nthe the cat.  Two. Three.  Four. Five.\n---"
        let found = hints(text)
        let word = try #require(found.first { $0.id == RulesHintProvider.duplicateWordID })
        let spaces = try #require(found.first { $0.id == RulesHintProvider.doubleSpaceID })
        #expect((text as NSString).replacingCharacters(in: word.range!, with: word.replacement!) == "---\nthe cat.  Two. Three.  Four. Five.\n---")
        #expect((text as NSString).replacingCharacters(in: spaces.range!, with: spaces.replacement!) == "---\nthe the cat. Two. Three. Four. Five.\n---")
    }

    @Test("GUARD - fenced code", arguments: ["~~~", "```"])
    func fencedCode(fence: String) {
        expectNoFixes("\(fence)\nthe the cat.  Two. Three.  Four. Five.\n\(fence)")
    }

    @Test("GUARD - prose and list continuations", arguments: ["", "- Intro\n    ", "---\ntitle: Cat\n---\n"])
    func prose(prefix: String) throws {
        let text = prefix + "the the cat.  Two. Three.  Four. Five."
        let found = hints(text)
        let word = try #require(found.first { $0.id == RulesHintProvider.duplicateWordID })
        let spaces = try #require(found.first { $0.id == RulesHintProvider.doubleSpaceID })
        #expect((text as NSString).replacingCharacters(in: word.range!, with: word.replacement!) == prefix + "the cat.  Two. Three.  Four. Five.")
        #expect((text as NSString).replacingCharacters(in: spaces.range!, with: spaces.replacement!) == prefix + "the the cat. Two. Three. Four. Five.")
    }

    @Test("GUARD - only the start of a Markdown document can open front matter")
    func otherContexts() {
        let text = "---\nthe the cat.  Two. Three.  Four. Five.\n---"
        for found in [hints(text, language: "plain"), hints(text, textStart: 42)] {
            #expect(found.contains { $0.id == RulesHintProvider.duplicateWordID })
            #expect(found.contains { $0.id == RulesHintProvider.doubleSpaceID })
        }
    }
}
