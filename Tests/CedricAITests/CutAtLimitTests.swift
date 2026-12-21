import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// A length stop (and a cut-off, server-error or unreadable-tool-call stream) is an error now. Two places must treat it as
/// less than the end of the turn: the silent look-again retry (the first answer already stands) and a chunked review
/// (one section hitting the model's limit is ordinary for a long section).
@Suite struct CutAtLimitTests {
    // MARK: the look-again retry

    /// The first turn answers "not in the document"; the retry turn ends with `error` after its own text.
    private final class RetryEngine: OwlChatEngine, @unchecked Sendable {
        var title: String { "scripted" }; var scoreKey: String { "scripted" }; var contextBudget: Int { 5_000 }
        let error: Error
        private let lock = NSLock()
        private var _turns = 0
        var turns: Int { lock.withLock { _turns } }
        init(_ error: Error) { self.error = error }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            let n = lock.withLock { _turns += 1; return _turns }
            if n == 1 {
                let said = "No error happened in the log. There is no mention of an error."
                onText(said)
                return .answer(said)
            }
            onText("Line 200: a half")
            throw error
        }
    }

    private func ask(_ error: Error) async throws -> (OwlChatOutcome, Int) {
        let engine = RetryEngine(error)
        let out = try await OwlChatRunner.run(OwlAbsenceRetryTests.request("What error happened in this log, and for which order?",
                                                                       doc: OwlAbsenceRetryTests.logDoc), engine: engine) { _ in }
        return (out, engine.turns)
    }

    private static let first = "No error happened in the log. There is no mention of an error."

    @Test(.timeLimit(.minutes(1))) func aRetryStoppedAtTheLimitLeavesTheFirstAnswerStanding() async throws {
        let (out, turns) = try await ask(LocalAIError.cutAtLimit)
        #expect(turns == 2, "the retry did not run, so the test proves nothing")
        #expect(out.modelAnswer == Self.first)
    }

    @Test(.timeLimit(.minutes(1))) func aRetryThatWasCutOffLeavesTheFirstAnswerStanding() async throws {
        let (out, turns) = try await ask(LocalAIError.cutOff)
        #expect(turns == 2)
        #expect(out.modelAnswer == Self.first)
    }

    @Test(.timeLimit(.minutes(1))) func aRetryWithAServerErrorLeavesTheFirstAnswerStanding() async throws {
        let (out, turns) = try await ask(LocalAIError.serverError("out of memory"))
        #expect(turns == 2)
        #expect(out.modelAnswer == Self.first)
    }

    @Test(.timeLimit(.minutes(1))) func aRetryWithAnUnreadableToolCallLeavesTheFirstAnswerStanding() async throws {
        let (out, turns) = try await ask(LocalAIError.badToolCall)
        #expect(turns == 2)
        #expect(out.modelAnswer == Self.first)
    }

    @Test(.timeLimit(.minutes(1))) func guardACancelledRetryStillStopsTheTurn() async {
        await #expect(throws: LocalAIError.cancelled) { _ = try await ask(LocalAIError.cancelled) }
    }

    // MARK: a chunked review

    /// Every call answers "Section note N."; the calls in `limitAt` write a few words and then stop at the model's limit.
    private final class LimitEngine: OwlChatEngine, @unchecked Sendable {
        var title: String { "test" }; var scoreKey: String { "test" }; var contextBudget: Int { 3_000 }
        let limitAt: Set<Int>
        private let lock = NSLock()
        private var _calls = 0
        var calls: Int { lock.withLock { _calls } }
        init(limitAt: Set<Int>) { self.limitAt = limitAt }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            let n = lock.withLock { _calls += 1; return _calls }
            if limitAt.contains(n) { onText("Cut note \(n) that never end"); throw LocalAIError.cutAtLimit }
            let text = "Section note \(n)."
            onText(text)
            return .answer(text)
        }
    }

    private func review(_ limitAt: Set<Int>) throws -> (LimitEngine, OwlChatRequest, OwlChunkedReview.Plan) {
        let engine = LimitEngine(limitAt: limitAt)
        let req = try #require((80...400).lazy.map {
            OwlChunkedReviewTests.request(OwlChunkedReviewTests.snapshot(lines: $0), action: nil, question: "What does this file do?")
        }.first { OwlChunkedReviewRunner.plan($0, engine: LimitEngine(limitAt: [])).map { $0.parts.count == 3 } ?? false })
        let plan = try #require(OwlChunkedReviewRunner.plan(req, engine: engine))
        return (engine, req, plan)
    }

    /// One section stops at the limit: the others are still read and combined, and that section says it was cut off.
    @Test(.timeLimit(.minutes(1))) func oneSectionStoppedAtTheLimitMarksOnlyThatSection() async throws {
        let (engine, req, plan) = try review([2])
        let part = plan.parts[1]
        let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, describeError: { _ in "x" }) { _, _ in }
        #expect(engine.calls >= 4, "\(engine.calls) calls: the review ended at the section that hit the limit")
        let a = result.outcome.answer
        #expect(a.contains("cut off at the model’s length limit"), "\(a)")
        #expect(a.contains("\(part.first)–\(part.last)"), "the note names the section's lines: \(a)")
        #expect(!a.contains("Cut note 2"), "a cut section's text was used as its note: \(a)")
        #expect(!result.stopped)
        let sections = result.outcome.sections.map(\.text).joined(separator: " ")
        #expect(sections.contains("Section note 1.") && sections.contains("Section note 3."), "other sections' notes: \(sections)")
    }

    /// The combine call stops at the limit: the section notes are still shown, with the reason; the cut text is not the answer.
    @Test(.timeLimit(.minutes(1))) func aCombineCallStoppedAtTheLimitKeepsTheSectionNotes() async throws {
        let (engine, req, plan) = try review([4])
        let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine,
                                                      describeError: { ($0 as? LocalAIError) == .cutAtLimit ? "cut at the limit" : "other" }) { _, _ in }
        #expect(engine.calls == 4)
        let a = result.outcome.answer
        #expect(result.error?.contains("cut at the limit") == true, "\(result.error ?? "no error")")
        #expect(!a.contains("Cut note 4"), "a cut combine call was used as the answer: \(a)")
        let sections = result.outcome.sections.map(\.text).joined(separator: " ")
        #expect(sections.contains("Section note 1.") && sections.contains("Section note 3."), "\(sections)")
        #expect(a.contains("not combined"), "\(a)")
    }
}
