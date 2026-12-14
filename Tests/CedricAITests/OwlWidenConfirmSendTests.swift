import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// AO-02 (astra-228): the selection was cleared after the chip said
/// Selection. The request is not widened silently: nothing is sent until the
/// user confirms "Ask about the whole document?", and Cancel sends nothing.
@Suite struct OwlWidenConfirmSendTests {
    /// OwlSendScopeTests.snapshot() with the selection cleared.
    static func cleared() -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: OwlSendScopeTests.doc, generation: 1, fileName: "plans.md", language: "markdown")
    }

    @Test func clearedSelectionSendsNothingUntilConfirmed() async throws {
        let d = OwlAskGate.decide(askEnabled: true, scope: .selection, hasSelection: false, inline: false, wideningConfirmed: false)
        #expect(d == .confirmWiden)
        let engine = try await OwlAskGateTestSupport.attempt(d, snapshot: Self.cleared(), question: "What is the quarterly budget?")
        #expect(engine.sent.isEmpty)
    }

    @Test func cancelSendsNothing() async throws {
        // Cancel = the panel never asks again with wideningConfirmed: the only decision is .confirmWiden.
        let d = OwlAskGate.decide(askEnabled: true, scope: .selection, hasSelection: false, inline: false, wideningConfirmed: false)
        let engine = try await OwlAskGateTestSupport.attempt(d, snapshot: Self.cleared(), question: "Summarize")
        #expect(engine.wire.isEmpty)
    }

    @Test func confirmedSendsTheWholeDocument() async throws {
        let d = OwlAskGate.decide(askEnabled: true, scope: .selection, hasSelection: false, inline: false, wideningConfirmed: true)
        #expect(d == .send(.wholeDocument))
        let engine = try await OwlAskGateTestSupport.attempt(d, snapshot: Self.cleared(), question: "Summarize")
        #expect(engine.wire.contains(OwlSendScopeTests.outsideMarker))
    }

    @Test func aKeptSelectionIsNotWidenedAndNeedsNoConfirmation() async throws {
        let d = OwlAskGate.decide(askEnabled: true, scope: .selection, hasSelection: true, inline: false, wideningConfirmed: false)
        #expect(d == .send(.selection))
        let engine = try await OwlAskGateTestSupport.attempt(d, snapshot: OwlSendScopeTests.snapshot(), question: "Summarize")
        #expect(!engine.wire.contains(OwlSendScopeTests.outsideMarker))
    }

    @Test func inlineCommandsAreNeverWidened() async throws {
        let d = OwlAskGate.decide(askEnabled: true, scope: .selection, hasSelection: false, inline: true, wideningConfirmed: true)
        #expect(d == .send(.selection))
        let engine = try await OwlAskGateTestSupport.attempt(d, snapshot: Self.cleared(), question: "Explain Selection")
        #expect(engine.sent.isEmpty)   // no selection: no context, nothing sent
    }
}
