import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// The grounding check on the path an Ask answer takes (`OwlChatRunner.run`).
@Suite struct OwlGroundingRunnerTests {
    static func request(_ q: String, action: OwlQuickAction? = nil) -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: OwlAbsenceRetryTests.doc, generation: 1, fileName: "garden.md", language: "markdown")
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 50_000)!
        return OwlChatRequest(question: q, action: action, context: ctx, snapshot: s, useTools: true, prose: true)
    }

    @Test func aQuoteThatIsNotInTheDocumentIsListedAfterTheAnswer() async throws {
        let engine = OwlAbsenceRetryTests.Scripted(first: "It says \"Slugs ate the lettuce in May.\" and \"Aphids ate the roses in June.\"")
        let out = try await OwlChatRunner.run(Self.request("What does it say about pests?"), engine: engine) { _ in }
        #expect(out.modelAnswer.hasPrefix("It says \"Slugs ate the lettuce in May.\" and \"Aphids ate the roses in June.\""))
        #expect(out.modelAnswer.hasSuffix("(\(OwlGrounding.notePrefix) \"Aphids ate the roses in June.\".)"))
        // A typed question's numbers are not checked (they may be computed).
        let sum = OwlAbsenceRetryTests.Scripted(first: "There are 30 beds, so 4,200 minutes.")
        let o2 = try await OwlChatRunner.run(Self.request("How many beds, and how many minutes?"), engine: sum) { _ in }
        #expect(!o2.modelAnswer.contains(OwlGrounding.notePrefix))
    }

    @Test func aSummaryChecksItsNumbersAndNames() async throws {
        let engine = OwlAbsenceRetryTests.Scripted(first: "The garden notes cover 30 beds and 2,517 plants, tended by Hannah.")
        let out = try await OwlChatRunner.run(Self.request("Summarize.", action: .summarise), engine: engine) { _ in }
        #expect(out.modelAnswer.contains("(\(OwlGrounding.notePrefix) 2,517, \"Hannah\".)"), "\(out.modelAnswer)")
        // What is in the document passes without a note.
        let ok = OwlAbsenceRetryTests.Scripted(first: "Beds are watered weekly, and slugs ate the lettuce in May.")
        let o2 = try await OwlChatRunner.run(Self.request("Summarize.", action: .summarise), engine: ok) { _ in }
        #expect(!o2.modelAnswer.contains(OwlGrounding.notePrefix))
    }
}
