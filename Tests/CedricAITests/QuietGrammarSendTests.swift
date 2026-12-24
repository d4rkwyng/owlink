import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Automatic AI grammar (`Grammar.checkWithAI(userAsked: false)` on the Mac)
/// must send nothing during Quiet for 1 Hour; a check the user asked for does.
@Suite struct QuietGrammarSendTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func hit() { lock.withLock { n += 1 } }
        var count: Int { lock.withLock { n } }
    }

    private struct CountingEngine: OwlChatEngine {
        let counter: Counter
        var contextBudget: Int { 100_000 }
        var title: String { "Counting" }
        var scoreKey: String { "counting" }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            counter.hit()
            return .answer(#"{"issues":[]}"#)
        }
    }

    @Test func automaticGrammarDuringQuietSendsNothing() async throws {
        let send = AutomaticSend()
        send.setQuiet(until: Date().addingTimeInterval(3600))
        let c = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c),
                                      sendAllowed: { send.allowed() })
        #expect(c.count == 0, "Quiet: the engine was called \(c.count) time(s)")
    }

    @Test func automaticGrammarOutsideQuietSends() async throws {
        let send = AutomaticSend()
        let c = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c),
                                      sendAllowed: { send.allowed() })
        #expect(c.count == 1)
    }

    @Test func grammarAskedForDuringQuietStillSends() async throws {
        let c = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c))
        #expect(c.count == 1)
    }

    @Test func quietBeginningWhileTheRequestIsBeingPreparedStopsIt() async throws {
        // The gate is read at the last moment, not when the pass was queued.
        let send = AutomaticSend()
        let c = Counter()
        let allowedAtQueueTime = send.allowed()
        send.setQuiet(until: Date().addingTimeInterval(3600))
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c),
                                      sendAllowed: { send.allowed() })
        #expect(allowedAtQueueTime)
        #expect(c.count == 0)
    }

    // The closure and the start check Grammar.checkWithAI uses (CedricApp has no test target,
    // so Grammar builds both here, from the coordinator's gate).

    @Test @MainActor func theGateGrammarBuildsStopsAnAutomaticPassDuringQuietAndNotAnAskedOne() async throws {
        let (defaults, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let coordinator = OwlCoordinator(registry: OwlProviderRegistry(), defaults: defaults)
        let send = coordinator.automaticSend
        send.setGrammarProseOn { true }   // wired explicitly: the default is fail-closed
        let doc = UUID()
        let engineCalls = Counter()
        func pass(userAsked: Bool) async throws {
            guard send.mayStart(userAsked: userAsked, document: doc) else { return }
            _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: engineCalls),
                                          sendAllowed: send.sendGate(userAsked: userAsked, document: doc))
        }
        coordinator.quiet(for: 3600)
        try await pass(userAsked: false)
        #expect(engineCalls.count == 0, "Quiet on: an automatic pass called the engine \(engineCalls.count) time(s)")
        try await pass(userAsked: true)
        #expect(engineCalls.count == 1, "Quiet on: a pass the user asked for must still run")
        coordinator.endQuiet()
        try await pass(userAsked: false)
        #expect(engineCalls.count == 2, "Quiet off: an automatic pass calls the engine")
        #expect(send.sendGate(userAsked: true, document: doc) == nil)
        send.setHintsOff(doc, true)
        try await pass(userAsked: false)
        #expect(engineCalls.count == 2, "Not in This File: an automatic pass sends nothing")
    }

    @Test @MainActor func grammarNeverStopsTheAutomaticGrammarPassButNotAnAskedOne() async throws {
        let (defaults, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let coordinator = OwlCoordinator(registry: OwlProviderRegistry(), defaults: defaults)
        let send = coordinator.automaticSend
        send.setGrammarProseOn { true }   // wired explicitly: the default is fail-closed
        let doc = UUID()
        let engineCalls = Counter()
        func pass(userAsked: Bool) async throws {
            guard send.mayStart(userAsked: userAsked, document: doc) else { return }
            _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: engineCalls),
                                          sendAllowed: send.sendGate(userAsked: userAsked, document: doc))
        }
        coordinator.neverShowAgain(GrammarMap.globalID)
        try await pass(userAsked: false)
        #expect(engineCalls.count == 0, "grammar Never on: an automatic grammar pass called the engine")
        try await pass(userAsked: true)
        #expect(engineCalls.count == 1, "grammar Never on: a pass the user asked for must still run")
    }

    // astra-645: the automatic grammar pass builds its gate, then awaits masking and model discovery.

    private func wiredSend() -> (AutomaticSend, UUID) {
        let send = AutomaticSend()
        send.setGrammarProseOn { true }
        return (send, UUID())
    }

    /// FIX (astra-645): Quiet begins AND ends (Resume Hints) after the gate was built, before it is called.
    @Test func gateBuiltBeforeAQuietThatBeganAndEndedRefuses() async throws {
        let (send, doc) = wiredSend()
        let gate = try #require(send.sendGate(userAsked: false, document: doc))
        send.setQuiet(until: Date().addingTimeInterval(3600))
        send.setQuiet(until: nil)   // Resume Hints
        #expect(send.grammarAllowed(for: doc), "Resume Hints: the plain gate says yes again")
        #expect(!gate(), "Quiet began and ended since the gate was built: the pre-Quiet prose must not go out")
    }

    /// GUARD: Quiet begins after the gate was built and is still on when it is called.
    @Test func gateBuiltBeforeAQuietThatIsStillOnRefuses() async throws {
        let (send, doc) = wiredSend()
        let gate = try #require(send.sendGate(userAsked: false, document: doc))
        send.setQuiet(until: Date().addingTimeInterval(3600))
        #expect(!gate())
    }

    /// GUARD (must-not): prose typed after Resume gets a gate built after the Quiet; it sends.
    @Test func gateBuiltAfterAQuietThatEndedSends() async throws {
        let (send, doc) = wiredSend()
        send.setQuiet(until: Date().addingTimeInterval(3600))
        send.setQuiet(until: nil)
        let gate = try #require(send.sendGate(userAsked: false, document: doc))
        #expect(gate())
        let c = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c), sendAllowed: gate)
        #expect(c.count == 1)
    }

    /// GUARD: no Quiet at all.
    @Test func gateWithNoQuietSends() async throws {
        let (send, doc) = wiredSend()
        let gate = try #require(send.sendGate(userAsked: false, document: doc))
        #expect(gate())
    }

    /// astra-626: Ask Cedric went off while a pass the user asked for was still looking for its model.
    @Test func anAskedForPassSendsNothingOnceAskCedricIsOff() async throws {
        let (send, doc) = wiredSend()
        let c = Counter()
        for on in [true, false] {
            let gate = send.sendGate(userAsked: true, document: doc, askAllows: { on })
            _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c), sendAllowed: gate)
            #expect(c.count == 1, "Ask Cedric \(on ? "on" : "off")")
        }
        // GUARD: an automatic pass is still held to its own rules.
        send.setQuiet(until: Date().addingTimeInterval(3600))
        #expect(send.sendGate(userAsked: false, document: doc, askAllows: { true })?() == false)
    }

    /// astra-802: the tab closed (`Grammar.stop` cancels the pass) before the request went out.
    @Test func aPassWhoseTabClosedSendsNothing() async throws {
        let c = Counter()
        let pass = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: c))
        }
        pass.cancel()
        await #expect(throws: CancellationError.self) { try await pass.value }
        #expect(c.count == 0)
    }

    /// CedricApp has no test target: that closing a tab reaches the pass is read from the source.
    @Test func closingATabCancelsThePass() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/Grammar.swift"), encoding: .utf8)
        let stop = try #require(source.components(separatedBy: "    func stop() {").last?.components(separatedBy: "\n    }").first)
        #expect(stop.contains("aiPass?.cancel()") && source.contains("{ aiPass = Task { @MainActor"))
        #expect(source.contains("askAllows: {"))
    }
}
