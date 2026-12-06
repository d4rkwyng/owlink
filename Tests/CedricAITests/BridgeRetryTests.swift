import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Z3: the first built-in model download. With no model the AI could not
/// start; applying the same settings again once a model exists must start it.
@Suite struct BridgeRetryTests {
    private final class Model: @unchecked Sendable { var provider: FakeProvider? }

    @MainActor @Test func applyingTheSameSettingsAgainAfterTheModelArrivesStartsTheAI() async {
        let registry = OwlProviderRegistry()
        let have = Model()
        var changes = 0
        let bridge = LocalAIOwlBridge(registry: registry, automaticSend: AutomaticSend(), engine: { _ in AppleIntelligenceEngine(status: .available) },
                                      makeProvider: { _ in have.provider })
        bridge.onStateChange = { changes += 1 }
        let s = LocalAISettings(enabled: true, backend: .apple, minInterval: 0.1, pauseDelay: 0.05, minIdle: 0)
        await bridge.apply(s)
        #expect(!bridge.isActive, "no model yet")
        #expect(bridge.lastProblem != nil)
        // The download finishes; the settings are applied again, unchanged.
        have.provider = FakeProvider()
        await bridge.apply(s)
        #expect(bridge.isActive, "the provider is registered without toggling AI off and on")
        #expect(bridge.lastProblem == nil)
        #expect(registry.hasAIProvider)
        // And a further identical apply keeps the running provider (no rebuild).
        let sched = bridge.scheduler
        await bridge.apply(s)
        #expect(bridge.scheduler === sched)
    }
}
