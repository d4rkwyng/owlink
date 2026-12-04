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
        #expect(!OwlCitations.displayText(answer).contains("not among") && !OwlCitations.displayText(answer).contains("lines read"))
        #expect(!answer.contains("1–282"))
        #expect(OwlCitations.find(answer).count == 3)
        // The parts' own notes also show nothing internal.
        for s in result.outcome.sections { #expect(!OwlCitations.displayText(s.text).contains("not among")) }
        let md = OwlChatEntry.markdown([OwlChatEntry(role: .owl, text: answer, sections: result.outcome.sections)], fileName: nil)
        #expect(!md.contains("not among"))
    }

    // MARK: Bugs 1 and 2 for a typed question read in one go

    @Test func aTypedQuestionAnswerKeepsToSpecificCitations() async throws {
        let text = (1...12).map { "row \($0) of the notes" }.joined(separator: "\n") + "\n"
        let s = OwlDocumentSnapshot(text: text, generation: 1, fileName: "n.txt", language: "plain")
        let engine = Recorder(partReply: { _, _ in "It is all described in lines 1–12. Open (line 3), loop (line 4), exit (line 5), retry (line 6). Odd (line 99)." })
        let req = Self.request(s, action: nil, question: "What is this?", budget: 8_000)
        let outcome = try await OwlChatRunner.run(req, engine: engine, model: engine.scoreKey) { _ in }
        #expect(!OwlCitations.displayText(outcome.answer).contains("not among"))
        #expect(!outcome.answer.contains("1–12"))
        #expect(OwlCitations.find(outcome.answer).count == 3)
    }

    // MARK: A follow-up still treats an unread line as unverified

    @Test func aFollowUpStillTreatsAnUnreadLineAsUnverifiedAndNoTurnShowsTheMarker() async throws {
        let s = Self.doc282()
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: (s.numbered(lines: 1, 18) as NSString).length)!
        let engine = Recorder(partReply: { _, _ in "Line 31 matters most." })
        let first = try await OwlChatRunner.run(
            OwlChatRequest(question: "What matters?", context: ctx, snapshot: s, useTools: false, prose: true),
            engine: engine, model: engine.scoreKey) { _ in }
        // The stored answer keeps the marker; what is shown does not.
        #expect(first.answer.contains("line 31\(OwlCitations.flag)") || first.answer.contains("Line 31\(OwlCitations.flag)"))
        #expect(!OwlCitations.displayText(first.answer).contains("not among"))
        let history = [OwlChatEntry(role: .user, text: "What matters?"), OwlChatEntry(role: .owl, text: first.answer)]
        // The next turn's checks: line 31 is not vouched for by the history.
        #expect(!OwlPrompts.historyCitations(history).contains(31))
        let second = try await OwlChatRunner.run(
            OwlChatRequest(question: "Say more about it.", context: ctx, snapshot: s, history: history, useTools: false, prose: true),
            engine: Recorder(partReply: { _, _ in "Line 31 again, and line 3 too." }), model: "recorder") { _ in }
        #expect(second.answer.contains("ine 31\(OwlCitations.flag)"))
        #expect(!OwlCitations.displayText(second.answer).contains("not among"))
    }
}
