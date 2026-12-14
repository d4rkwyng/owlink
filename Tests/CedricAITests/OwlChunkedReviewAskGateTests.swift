import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// 0.7.4 privacy package (HK-47 B): Ask Cedric turned off, or the saved server moved, in the middle of a chunked review.
/// Part 1 was sent; part 2 (and any combine call) must not be, and the answer says why.
@Suite struct OwlChunkedReviewAskGateTests {
    private func setup(action: OwlQuickAction = .findProblems) throws -> (OwlChunkedReviewTests.Engine, OwlChatRequest, OwlChunkedReview.Plan) {
        let engine = OwlChunkedReviewTests.Engine(budget: 3_000)
        let req = OwlChunkedReviewTests.request(OwlChunkedReviewTests.snapshot(lines: 500), action: action)
        let plan = try #require(OwlChunkedReviewRunner.plan(req, engine: engine))
        #expect(plan.parts.count > 2)
        return (engine, req, plan)
    }

    private func describe(_ e: Error) -> String { (e as? OwlAskStopped)?.reason ?? String(describing: e) }

    /// Ask Cedric is unticked after part 1 was sent: part 2 is not sent, and the stop note is in the answer.
    @Test(.timeLimit(.minutes(1))) func turningAskOffAfterPartOneSendsNoFurtherPart() async throws {
        var (engine, req, plan) = try setup()
        let e = engine
        req.askGate = OwlAskTurnGate { e.calls >= 1 ? "Stopped: Ask Cedric was turned off." : nil }
        let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, describeError: describe) { _, _ in }
        #expect(engine.calls == 1, "\(engine.calls) request(s) were sent; only part 1 was before the off")
        #expect(result.error?.contains("Stopped: Ask Cedric was turned off.") == true, "\(result.error ?? "no error")")
        #expect(result.outcome.answer.contains("Stopped: Ask Cedric was turned off."), "\(result.outcome.answer)")
    }

    /// The saved server moves to one never confirmed after part 1: nothing more is sent to either server.
    @Test(.timeLimit(.minutes(1))) func movingTheServerAfterPartOneSendsNoFurtherPart() async throws {
        var (engine, req, plan) = try setup(action: .scriptSafety)
        let e = engine
        let a = URL(string: "http://192.168.1.5:1234/v1")!, b = URL(string: "http://192.168.1.6:1234/v1")!
        @Sendable func s(_ u: URL) -> LocalAISettings {
            LocalAISettings(enabled: true, backend: .custom, baseURL: u, model: "m", minInterval: 90, pauseDelay: 5, timeout: 30,
                            minIdle: 0, automaticChecks: false)
        }
        req.askGate = OwlAskTurnGate.forAsk(started: s(a), askAllowed: { true }, current: { e.calls >= 1 ? s(b) : s(a) },
                                        hasConsent: { _ in false })
        let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, describeError: describe) { _, _ in }
        #expect(engine.calls == 1, "\(engine.calls) request(s) were sent")
        #expect(result.error?.contains("waiting for you to allow 192.168.1.6") == true, "\(result.error ?? "no error")")
    }

    /// Ask Cedric is unticked after the last part: the combine call is not sent, and the parts' notes are what is shown.
    @Test(.timeLimit(.minutes(1))) func turningAskOffBeforeTheCombineCallSendsNoCombineCall() async throws {
        var (engine, req, plan) = try setup()
        let e = engine, parts = plan.parts.count
        req.askGate = OwlAskTurnGate { e.calls >= parts ? "Stopped: Ask Cedric was turned off." : nil }
        let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, describeError: describe) { _, _ in }
        #expect(engine.calls == parts, "\(engine.calls) request(s) for \(parts) parts: a combine call was sent after the off")
        #expect(result.outcome.answer.contains("Stopped: Ask Cedric was turned off."), "\(result.outcome.answer)")
    }

    /// GUARD: with nothing changed every part and the combine call are sent.
    @Test(.timeLimit(.minutes(1))) func anUnchangedReviewSendsEveryPart() async throws {
        var (engine, req, plan) = try setup()
        req.askGate = OwlAskTurnGate { nil }
        let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, describeError: describe) { _, _ in }
        #expect(result.error == nil && !result.stopped)
        #expect(engine.calls >= plan.parts.count, "\(engine.calls) calls for \(plan.parts.count) parts")
    }
}
