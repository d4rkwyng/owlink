import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Cedric answers (Derek, iPad, 2026-12-01): the scope chip says what was read,
/// no verifier text, and specific citations only, through the real runners.
extension OwlWholeDocSynthesisTests {
    // MARK: Bug 3: the chip

    @Test func theChipAfterAWholeDocumentReadSaysWhatWasRead() throws {
        let s = Self.doc282()
        let engine = Recorder(budget: 5_000)
        let req = Self.request(s, action: .explain)
        let plan = try #require(OwlChunkedReviewRunner.plan(req, engine: engine))
        #expect(plan.parts.count > 8 && plan.isComplete)
        let label = OwlChunkedReview.readLabel(plan)
        #expect(label == "Whole document, read in \(plan.parts.count) parts")
        #expect(!label.contains("Lines") && !label.contains("trimmed"))
        // The label a trimmed preview would have shown, and the old chip.
        let preview = OwlChatRequest.documentContext(s, scope: .wholeDocument, engineBudget: 400, history: [], question: "",
                                                     action: nil, tools: false, server: false, prose: true, preview: true)!
        #expect(OwlChunkedReviewRunner.previewLabel(preview) == "Whole document (282 lines)")
    }

    @Test func aPartTooLongToReadIsNamedInTheChip() {
        let lines = (1...30).map { $0 == 15 ? String(repeating: "x", count: 600) : "short row \($0)" }
        let s = OwlDocumentSnapshot(text: lines.joined(separator: "\n"), generation: 1, fileName: "w.txt", language: "plain")
        let plan = OwlChunkedReview.plan(s, budget: 200)
        #expect(!plan.tooLong.isEmpty)
        #expect(OwlChunkedReview.readLabel(plan).contains("too long to read"))
    }

    // MARK: Bug 1 and 2 through the whole-document runner

    @Test func aWholeDocumentAnswerShowsNoVerifierNoteAndCitesAtMostThreeSpots() async throws {
        let engine = Recorder(
            partReply: { a, _ in "Line \(a) opens this part. Line 999 is odd." },
            reduceReply: { _ in "It is set out in lines 1–282. Odd (line 999), setup (line 3), loop (line 5), exit (line 7), retry (line 9), cleanup (line 11)." })
        let req = Self.request(Self.doc282(), action: nil, question: "What is this about?")
        let plan = try #require(OwlChunkedReviewRunner.plan(req, engine: engine))
        let result = await Self.run(req, plan, engine)
        let answer = result.outcome.answer
        #expect(result.error == nil)
        #expect(!answer.contains("not among") && !answer.contains("lines read"))
        #expect(!answer.contains("1–282"))
        #expect(OwlCitations.find(answer).count == 3)
        // The parts' own notes also show nothing internal.
        for s in result.outcome.sections { #expect(!s.text.contains("not among")) }
    }

    // MARK: Bugs 1 and 2 for a typed question read in one go

    @Test func aTypedQuestionAnswerKeepsToSpecificCitations() async throws {
        let text = (1...12).map { "row \($0) of the notes" }.joined(separator: "\n") + "\n"
        let s = OwlDocumentSnapshot(text: text, generation: 1, fileName: "n.txt", language: "plain")
        let engine = Recorder(partReply: { _, _ in "It is all described in lines 1–12. Open (line 3), loop (line 4), exit (line 5), retry (line 6). Odd (line 99)." })
        let req = Self.request(s, action: nil, question: "What is this?", budget: 8_000)
        let outcome = try await OwlChatRunner.run(req, engine: engine, model: engine.scoreKey) { _ in }
        #expect(!outcome.answer.contains("not among") && !outcome.answer.contains("lines read"))
        #expect(!outcome.answer.contains("1–12"))
        #expect(OwlCitations.find(outcome.answer).count == 3)
    }
}
