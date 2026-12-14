import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Turning automatic checks on or off while a provider runs (Settings, or
/// Confirm on the re-consent prompt) must reach the automatic-send gate at
/// once. 0.7.0 kept the provider on that path without firing onStateChange,
/// so the gate stayed off until the next launch.
@MainActor
@Suite(.serialized) struct RuntimeAutomaticToggleTests {
    @MainActor final class Rig {
        let send = AutomaticSend()
        let bridge: LocalAIOwlBridge
        let made = Box(0)
        init() {
            let made = made
            let provider = SlowProvider()
            bridge = LocalAIOwlBridge(registry: OwlProviderRegistry(), automaticSend: send,
                                      makeProvider: { _ in made.mutate { $0 += 1 }; return provider },
                                      serverConsent: { _ in true })
            // As OwlHub.applySource does.
            bridge.onStateChange = { [unowned self] in send.setAutomaticOn(bridge.sendsAutomatically) }
        }
    }

    private func settings(automatic: Bool) -> LocalAISettings {
        var s = BridgeTests.fast
        s.automaticChecks = automatic
        return s
    }

    @Test func turningAutomaticOnAtRuntimeOpensTheSendGate() async {
        let rig = Rig()
        await rig.bridge.apply(settings(automatic: false))
        #expect(rig.bridge.isActive)
        #expect(!rig.send.allowed())
        await rig.bridge.apply(settings(automatic: true))
        #expect(rig.send.allowed())
    }

    @Test func turningAutomaticOffAtRuntimeClosesTheSendGate() async {
        let rig = Rig()
        await rig.bridge.apply(settings(automatic: true))
        #expect(rig.send.allowed())
        await rig.bridge.apply(settings(automatic: false))
        #expect(!rig.send.allowed())
    }

    @Test func aScheduleOnlyChangeKeepsTheProvider() async {
        let rig = Rig()
        await rig.bridge.apply(settings(automatic: false))
        #expect(rig.made.value == 1)
        await rig.bridge.apply(settings(automatic: true))
        var slower = settings(automatic: true)
        slower.pauseDelay = 0.2
        await rig.bridge.apply(slower)
        #expect(rig.made.value == 1)
        #expect(rig.bridge.isActive)
    }
}
