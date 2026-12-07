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
}
