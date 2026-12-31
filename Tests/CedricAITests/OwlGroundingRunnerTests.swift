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

    @Test func aQuoteTheAnswerSaysIsInTheDocumentLeadsTheAnswer() async throws {
        let engine = OwlAbsenceRetryTests.Scripted(first: "It says \"Slugs ate the lettuce in May.\" and \"Aphids ate the roses in June.\"")
        let out = try await OwlChatRunner.run(Self.request("What does it say about pests?"), engine: engine) { _ in }
        #expect(out.modelAnswer.hasPrefix("\(OwlGrounding.claimPrefix) \"Aphids ate the roses in June.\".\n\nIt says"), "\(out.modelAnswer)")
        #expect(out.modelAnswer.hasSuffix("It says \"Slugs ate the lettuce in May.\" and \"Aphids ate the roses in June.\""))
        // Advice is the model's own text: listed after the answer, as before.
        let advice = OwlAbsenceRetryTests.Scripted(first: "A title you could use: \"Slugs, Lettuce and a Wet May\".")
        let o3 = try await OwlChatRunner.run(Self.request("Suggest a title."), engine: advice) { _ in }
        #expect(o3.modelAnswer.hasPrefix("A title you could use"), "\(o3.modelAnswer)")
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

    /// A code document (the request is not prose): the run labels code the model suggests, and a prose one stays silent.
    @Test func codeDocumentsLabelSuggestedCodeAndProseDocumentsDoNot() async throws {
        let code = "let timeout = 30\nlet items = loadItems()\n"
        func request(prose: Bool) -> OwlChatRequest {
            let s = OwlDocumentSnapshot(text: code, generation: 1, fileName: "a.swift", language: "swift")
            let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 50_000)!
            return OwlChatRequest(question: "How do I retry?", context: ctx, snapshot: s, useTools: true, prose: prose)
        }
        let answer = "Add `max_retries = 3` near the top. Line 1 does `let timeout = 60` today."
        let asCode = try await OwlChatRunner.run(request(prose: false), engine: OwlAbsenceRetryTests.Scripted(first: answer)) { _ in }
        #expect(asCode.modelAnswer.hasPrefix("\(OwlGrounding.claimPrefix) \"let timeout = 60\"."), "\(asCode.modelAnswer)")
        #expect(asCode.modelAnswer.contains("(\(OwlGrounding.suggestedPrefix) \"max_retries = 3\".)"), "\(asCode.modelAnswer)")
        let asProse = try await OwlChatRunner.run(request(prose: true), engine: OwlAbsenceRetryTests.Scripted(first: answer)) { _ in }
        #expect(!asProse.modelAnswer.contains(OwlGrounding.notePrefix) && !asProse.modelAnswer.contains(OwlGrounding.suggestedPrefix))
    }
}
