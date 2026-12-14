import Foundation
import Testing
import CedricAI
import CedricCore

@Suite struct AIGrammarMatchTests {
    // FIX
    @Test func oneReportCannotChooseBetweenSentences() {
        let text = "We left then. It was later then usual." as NSString
        let raw = #"{"issues":[{"find":"then","replacement":"than"}]}"#
        #expect(AIGrammar.parse(raw, text: text).isEmpty)
    }

    @Test func usedRangeDoesNotResolveAmbiguity() {
        let text = "It was later then usual. We left then." as NSString
        let raw = #"{"issues":[{"find":"later then","replacement":"later than"},{"find":"then","replacement":"than"}]}"#
        let issues = GrammarMap.issues(AIGrammar.parse(raw, text: text), text: text)
        #expect(issues.map(\.range) == [text.range(of: "later then")])
    }

    @Test func differentCorrectionsCannotBeAssignedByOrder() {
        let text = "He go today. She go yesterday." as NSString
        let raw = #"{"issues":[{"find":"go","replacement":"went"},{"find":"go","replacement":"goes"}]}"#
        #expect(AIGrammar.parse(raw, text: text).isEmpty)
    }

    @Test func overlappingMatchesAreAmbiguous() {
        let text = "It was very very very cold." as NSString
        let raw = #"{"issues":[{"find":"very very","replacement":"very"}]}"#
        #expect(AIGrammar.parse(raw, text: text).isEmpty)
    }

    // GUARD
    @Test func uniquePhraseKeepsItsDocumentRange() {
        let text = "🦉 We left then.\nIt was later then usual." as NSString
        let raw = #"{"issues":[{"find":"later then","replacement":"later than"}]}"#
        let issues = GrammarMap.issues(AIGrammar.parse(raw, text: text), text: text, offset: 10)
        let match = text.range(of: "later then")
        #expect(issues.map(\.range) == [NSRange(location: 10 + match.location, length: match.length)])
        #expect(issues.first?.corrections == ["later than"])
    }

    @Test func identicalReportsCoverAllWholeWords() {
        let text = "The logo. He go. She go." as NSString
        let raw = #"{"issues":[{"find":"go","replacement":"goes"},{"find":"go","replacement":"goes"}]}"#
        let issues = GrammarMap.issues(AIGrammar.parse(raw, text: text), text: text)
        #expect(issues.map(\.range.location) == [13, 21])
    }
}
