import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// "Quiet for 1 hour" must stop text going to the engine (a LAN server),
/// not just drop the answer (astra-151).
@Suite struct QuietGateTests {
    private final class Now: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_000_000) }

    /// Quiet is saved: never in the test process's own defaults.
    private let suite = TestDefaults.make("cedric-tests-")

    @MainActor private func rig() -> (LocalAIOwlBridge, FakeProvider, OwlCoordinator, Now) {
        let registry = OwlProviderRegistry()
        let provider = FakeProvider()
        let now = Now()
        let coordinator = OwlCoordinator(registry: registry, defaults: suite.defaults, clock: { now.date })
        let bridge = LocalAIOwlBridge(registry: registry, automaticSend: AutomaticSend(), engine: { _ in AppleIntelligenceEngine(status: .available) },
                                      makeProvider: { _ in provider })
        bridge.isQuiet = { coordinator.isQuiet }
        return (bridge, provider, coordinator, now)
    }

    private let settings = LocalAISettings(enabled: true, backend: .apple, minInterval: 0.1, pauseDelay: 0.05, minIdle: 0)

    @MainActor @Test func nothingIsSentDuringQuiet() async {
        let (bridge, provider, coordinator, _) = rig()
        await bridge.apply(settings)
        coordinator.quiet(for: 3600)
        bridge.contextChanged(context(gen: 1))
        bridge.contextChanged(context(gen: 2))
        try? await Task.sleep(nanoseconds: 400_000_000)
        #expect(provider.calls.isEmpty)
    }

    @MainActor @Test func sendsResumeWhenQuietEnds() async {
        let (bridge, provider, coordinator, now) = rig()
        await bridge.apply(settings)
        coordinator.quiet(for: 3600)
        bridge.contextChanged(context(gen: 1))
        try? await Task.sleep(nanoseconds: 200_000_000)
        #expect(provider.calls.isEmpty)
        now.date = now.date.addingTimeInterval(3601)
        #expect(!coordinator.isQuiet)
        bridge.contextChanged(context(gen: 2))
        #expect(await eventually { provider.calls == [2] })
    }
}
