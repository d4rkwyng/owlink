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

    /// Two corrections of the one "go" there is: the first one was offered.
    @Test func differentCorrectionsOfOneOccurrenceAreNotOffered() {
        let text = "He go today. She left." as NSString
        let raw = #"{"issues":[{"find":"go","replacement":"went"},{"find":"She left","replacement":"She has left"},{"find":"go","replacement":"goes"}]}"#
        let issues = GrammarMap.issues(AIGrammar.parse(raw, text: text), text: text)
        #expect(issues.map(\.range) == [text.range(of: "She left")])
    }

    /// Every occurrence reported with the same correction, each with its own reason: all are offered.
    @Test func reportsThatDifferOnlyInTheReasonAgree() {
        let text = "He go today. She go too." as NSString
        let raw = #"{"issues":[{"find":"go","replacement":"goes","why":"He goes"},{"find":"go","replacement":"goes","why":"She goes"}]}"#
        let found = AIGrammar.parse(raw, text: text)
        #expect(found.flatMap(\.details).flatMap(\.corrections) == ["goes", "goes"])
        let issues = GrammarMap.issues(found, text: text)
        #expect(issues.map(\.range.location) == [3, 17])
    }

    /// A report that isn't a usable change says nothing about the others.
    @Test func aReportThatChangesNothingDoesNotCount() {
        let text = "He go today." as NSString
        let raw = #"{"issues":[{"find":"go","replacement":"go"},{"find":"go","replacement":"goes"}]}"#
        #expect(AIGrammar.parse(raw, text: text).flatMap(\.details).flatMap(\.corrections) == ["goes"])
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

    /// Qwen4 with thinking off leaves out the {"issues": …} around the list, and fences it.
    @Test func aBareListOfIssuesIsRead() {
        let text = "Last week the builders finished they're part of the the roof. The gutter is longer then the old one." as NSString
        let list = """
        [
          {"find":"they're part","replacement":"their part","why":"The possessive 'their' is needed."},
          {"find":"the the roof","replacement":"the roof","why":"'the' is doubled."},
          {"find":"longer then","replacement":"longer than","why":"'Than' is for comparisons."}
        ]
        """
        for raw in [list, "```json\n\(list)\n```", "{\"issues\":\(list)}"] {
            #expect(AIGrammar.parse(raw, text: text).flatMap(\.details).flatMap { $0.corrections } == ["their part", "the roof", "longer than"], "\(raw)")
        }
        #expect(AIGrammar.parse("[]", text: text).isEmpty)
        #expect(AIGrammar.parse("I found [nothing] to fix.", text: text).isEmpty)
    }
}
