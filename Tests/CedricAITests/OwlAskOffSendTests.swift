import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// AO-03 (astra-229): nothing is sent while Ask Cedric is off, whichever
/// panel entry (typed question, quick action, script check) asks.
@Suite struct OwlAskOffSendTests {
    @Test func askOffHandsNothingToTheEngine() async throws {
        for scope in OwlChatScope.allCases {
            let d = OwlAskGate.decide(askEnabled: false, scope: scope, hasSelection: true, inline: false, wideningConfirmed: false)
            let engine = try await OwlAskGateTestSupport.attempt(d, snapshot: OwlSendScopeTests.snapshot(), question: "What is this?")
            #expect(engine.sent.isEmpty, "scope \(scope) sent text with Ask Cedric off")
        }
    }

    @Test func askOffRefusesWithoutAScopeChange() {
        let d = OwlAskGate.decide(askEnabled: false, scope: .wholeDocument, hasSelection: false, inline: false, wideningConfirmed: true)
        #expect(d == .refuseAskOff)
    }

    @Test func askOnStillSends() async throws {
        let d = OwlAskGate.decide(askEnabled: true, scope: .selection, hasSelection: true, inline: false, wideningConfirmed: false)
        #expect(d == .send(.selection))
        let engine = try await OwlAskGateTestSupport.attempt(d, snapshot: OwlSendScopeTests.snapshot(), question: "What is this?")
        #expect(engine.wire.contains("alpha item 2"))
    }
}

enum OwlAskGateTestSupport {
    /// What the panel does with a decision: send on `.send` only.
    static func attempt(_ d: OwlAskGate.Decision, snapshot s: OwlDocumentSnapshot, question: String) async throws -> OwlSendScopeTests.Recorder {
        let engine = OwlSendScopeTests.Recorder()
        guard case .send(let scope) = d, let ctx = OwlChatContext.build(s, scope: scope, budget: 5_000) else { return engine }
        let req = OwlChatRequest(question: question, context: ctx, snapshot: s, useTools: false, prose: true)
        _ = try await OwlChatRunner.run(req, engine: engine, onEvent: { _ in })
        return engine
    }
}
