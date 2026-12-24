import Testing
@testable import CedricAI
import CedricCore

@Suite struct OwlChunkedReviewFenceTests {
    @Test func movesWholeFenceAndShrinksOverlap() {
        let s = OwlDocumentSnapshot(text: "a\nb\nc\n````swift\nx\n```\ny\n`````", generation: 1)
        let plan = OwlChunkedReview.plan(s, budget: s.numbered(lines: 3, 8).utf16.count)
        #expect(plan.parts.map { $0.first...$0.last } == [1...3, 3...8])
        #expect(plan.isComplete)
    }

    @Test func overlapCannotStartInsideFence() {
        let s = OwlDocumentSnapshot(text: "p\n```\nx\n```\nend", generation: 1)
        let plan = OwlChunkedReview.plan(s, budget: s.numbered(lines: 1, 4).utf16.count)
        #expect(plan.parts.map { $0.first...$0.last } == [1...4, 5...5])
        #expect(plan.isComplete)
    }

    /// Over the budget by itself: read in pieces, as before, never left out.
    @Test func aBlockOverTheBudgetIsCutBetweenLines() {
        let s = OwlDocumentSnapshot(text: "a\n```\nx\n```\nb", generation: 1)
        let plan = OwlChunkedReview.plan(s, budget: 12)
        #expect(plan.tooLong.isEmpty && plan.isComplete, "\(plan.parts)")
        // A listing far longer than a part, or a fence that is never closed.
        let long = "Intro.\n```\n" + String(repeating: "let value = 1\n", count: 400)
        for text in [long + "```\nEnd.", long] {
            let p = OwlChunkedReview.plan(OwlDocumentSnapshot(text: text, generation: 1), budget: 900)
            #expect(p.isComplete && p.tooLong.isEmpty && p.parts.count > 5)
        }
    }

    @Test func unclosedFenceExtendsThroughLastCountedLine() {
        let s = OwlDocumentSnapshot(text: "p\n```\nx\ny\n", generation: 1)
        let plan = OwlChunkedReview.plan(s, budget: s.numbered(lines: 2, 4).utf16.count)
        #expect(plan.parts.map { $0.first...$0.last } == [1...1, 2...4])
        #expect(plan.isComplete)
    }

    private func userTurn(_ text: String) -> OwlChatMessage? {
        let s = OwlDocumentSnapshot(text: text, generation: 1)
        return OwlPrompts.chatMessages(question: "Review", context: .reviewPart(s, first: 1, last: s.countedLines),
                                       language: "plain", fileName: nil, history: [], toolsOn: false, model: "").last
    }

    @Test func shownOutgrowsLongestRun() {
        let body = "x ````` y"
        #expect(userTurn("```swift\n\(body)\n```") == .user(
            "Language: plain\nShown: wholeDocument, lines 1-3\n``````\n1| ```swift\n2| \(body)\n3| ```\n``````\n\nReview"))
    }

    @Test func shownWithoutTripleBackticksPreservesFixedFenceBytes() {
        let text = "Café\nUse `x` and ``y``."
        let numbered = "1| Café\n2| Use `x` and ``y``."
        let expected = "Language: plain\nShown: wholeDocument, lines 1-2"
            + "\n```\n" + numbered + "\n```\n\n" + "Review"
        guard case .user(let actual)? = userTurn(text) else {
            Issue.record("Expected a final user message")
            return
        }
        #expect(actual.utf8.elementsEqual(expected.utf8))
    }

    @Test func plainLinesKeepTwoLinesOfOverlap() {
        let s = OwlDocumentSnapshot(text: "a\nb\nc\nd\ne", generation: 1)
        let plan = OwlChunkedReview.plan(s, budget: 14)
        #expect(plan.parts.map { $0.first...$0.last } == [1...3, 2...4, 3...5])
        #expect(plan.isComplete)
    }

    @Test func ordinaryShownAndLabeledDataKeepTheirFormat() {
        #expect(userTurn("a `` b") == .user("Language: plain\nShown: wholeDocument, lines 1-1\n```\n1| a `` b\n```\n\nReview"))
        #expect(OwlPrompts.dataBlock("Scan", "```") == "Scan:\n````text\n```\n````")
    }
}
