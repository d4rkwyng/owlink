import Foundation
import Testing
@testable import CedricAI
import CedricCore

@Suite struct OwlChunkedReviewPreflightTests {
    private typealias Runner = OwlChunkedReviewRunner
    private typealias Engine = OwlChunkedReviewTests.Engine

    private func setup(lines: Int = 500) throws -> (Engine, OwlChatRequest, OwlChunkedReview.Plan) {
        let engine = Engine(budget: 3_000)
        let req = OwlChunkedReviewTests.request(OwlChunkedReviewTests.snapshot(lines: lines), action: .findProblems)
        let plan = try #require(Runner.plan(req, engine: engine))
        if lines == 500 { try #require(plan.parts.count > 3) }
        return (engine, req, plan)
    }

    private func describe(_ error: Error) -> String { String(describing: error) }

    @Test("FIX - The confirmation states the pass count", .timeLimit(.minutes(1)))
    func fixConfirmationStatesPassCount() throws {
        let (_, _, plan) = try setup()
        let check = Runner.preflight(plan, maxParts: 3)
        #expect(check.parts == plan.parts.count)
        #expect(check.reviewed == 3)
        #expect(check.needsConfirmation)
        #expect(check.message.contains("about \(plan.parts.count) passes"))
        #expect(check.message.contains("the first 3 will be reviewed"))
    }

    @Test("FIX - Declining sends nothing", .timeLimit(.minutes(1)))
    func fixDecliningSendsNothing() async throws {
        let (engine, req, plan) = try setup()
        let confirmations = Runner.Counter()
        let result = await Runner.runConfirmed(req, plan: plan, engine: engine, maxParts: 3,
                                               describeError: describe, confirm: { _ in
            _ = confirmations.next()
            return false
        }) { _, _ in }
        #expect(result == nil)
        #expect(engine.calls == 0)
        #expect(confirmations.value == 1)
    }

    @Test("FIX - Accepting reviews only the first parts and says which lines were not", .timeLimit(.minutes(1)))
    func fixAcceptingReviewsOnlyFirstParts() async throws {
        let (engine, req, plan) = try setup()
        let first = plan.parts[2].last + 1
        #expect(Runner.preflight(plan, maxParts: 3).uncovered == first...500)
        let accepted = await Runner.runConfirmed(req, plan: plan, engine: engine, maxParts: 3,
                                                 describeError: describe, confirm: { _ in true }) { _, _ in }
        let result = try #require(accepted)
        #expect(result.reduceCalls > 0)
        #expect(engine.calls == 3 + result.reduceCalls)
        let note = OwlChunkedReview.capNote(first: first, last: 500, passes: 3)
        #expect(note == "Lines \(first)–500 were not reviewed (the review is limited to 3 passes).")
        #expect(result.outcome.answer.hasPrefix(note))
        #expect(result.published(cancelled: true).outcome.answer.hasPrefix(note))
    }

    @Test("GUARD - An over-cap answer carries the coverage note, an under-cap answer has none", .timeLimit(.minutes(1)))
    func guardCoverageNoteOnlyWhenCapped() async throws {
        let (engine, req, plan) = try setup()
        let first = plan.parts[2].last + 1
        let capped = await Runner.runConfirmed(req, plan: plan, engine: engine, maxParts: 3,
                                               describeError: describe, confirm: { _ in true }) { _, _ in }
        let answer = try #require(capped?.outcome.answer)
        #expect(answer.contains("Lines \(first)–500 were not reviewed (the review is limited to 3 passes)."))
        let count = plan.parts.count
        #expect(Runner.preflight(plan, maxParts: count).uncovered == nil)
        let full = await Runner.runConfirmed(req, plan: plan, engine: engine, maxParts: count,
                                             describeError: describe, confirm: { _ in true }) { _, _ in }
        let fullAnswer = try #require(full?.outcome.answer)
        #expect(!fullAnswer.contains("limited to"))
    }

    @Test("GUARD - A small document needs no new confirmation", .timeLimit(.minutes(1)))
    func guardSmallDocumentNeedsNoConfirmation() async throws {
        let (engine, req, plan) = try setup(lines: 100)
        #expect(!Runner.preflight(plan).needsConfirmation)
        let confirmations = Runner.Counter()
        let result = await Runner.runConfirmed(req, plan: plan, engine: engine, describeError: describe, confirm: { _ in
            _ = confirmations.next()
            return false
        }) { _, _ in }
        #expect(confirmations.value == 0)
        #expect(result != nil)
        #expect(engine.calls > 0)
    }

    @Test("GUARD - Accepting within the cap runs the same parts as before", .timeLimit(.minutes(1)))
    func guardWithinCapRunsSameParts() async throws {
        let (a, req, plan) = try setup()
        let b = Engine(budget: 3_000)
        let direct = await Runner.run(req, plan: plan, engine: a, describeError: describe) { _, _ in }
        let checked = await Runner.runConfirmed(req, plan: plan, engine: b, maxParts: plan.parts.count,
                                                describeError: describe, confirm: { _ in
            Issue.record("Unexpected confirmation within the cap")
            return true
        }) { _, _ in }
        #expect(a.calls == b.calls)
        #expect(direct.outcome.answer == checked?.outcome.answer)
        #expect(a.messages == b.messages)
    }

    @Test("GUARD - The default cap is 100 passes", .timeLimit(.minutes(1)))
    func guardDefaultCapIs100Passes() throws {
        #expect(Runner.maxParts == 100)
        let (_, _, plan) = try setup()
        #expect(Runner.limited(plan, maxParts: plan.parts.count).parts == plan.parts)
        let limited = Runner.limited(plan, maxParts: 2)
        #expect(limited.parts.count == 2)
        #expect(limited.parts == Array(plan.parts.prefix(2)))
        #expect(limited.totalLines == plan.totalLines)
        for first in [499, 5_000] {
            let note = OwlChunkedReview.capNote(first: first, last: 5_000, passes: 3)
            let blank = OwlChunkedReview.withoutStatusNotes(note)
            #expect(blank.utf16.count == note.utf16.count)
            #expect(blank.rangeOfCharacter(from: .decimalDigits) == nil)
        }
    }
}
