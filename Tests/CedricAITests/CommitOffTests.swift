import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-294/295/296/297: a send-reducing change (Check automatically off) is saved and closes the
/// automatic-send gate the moment it is made, not after the engine switch that is still running.
@MainActor
@Suite(.serialized) struct CommitOffTests {
    /// Holds `makeProvider` (server model discovery) until released.
    final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var held = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var _entered = 0
        var entered: Int { lock.withLock { _entered } }
        func hold() { lock.withLock { held = true } }
        func wait() async {
            lock.withLock { _entered += 1 }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let now = lock.withLock { () -> Bool in if held { waiters.append(c); return false }; return true }
                if now { c.resume() }
            }
        }
        func release() {
            let w = lock.withLock { () -> [CheckedContinuation<Void, Never>] in held = false; let w = waiters; waiters = []; return w }
            for c in w { c.resume() }
        }
    }

    final class Disk: @unchecked Sendable {
        private let lock = NSLock()
        private var v: LocalAISettings = .default
        var value: LocalAISettings { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
    }

    @MainActor final class Rig {
        let send = AutomaticSend()
        let hold = Hold()
        let disk = Disk()
        let provider = FakeProvider()
        let bridge: LocalAIOwlBridge
        let runner: LatestOnlyRunner<LocalAISettings>
        init() {
            let hold = hold, provider = provider, disk = disk
            send.setGrammarProseOn { true }
            bridge = LocalAIOwlBridge(registry: OwlProviderRegistry(), automaticSend: send,
                                      makeProvider: { _ in await hold.wait(); return provider },
                                      serverConsent: { _ in true })
            let bridge = bridge, send = send
            bridge.onStateChange = { send.setAutomaticOn(bridge.sendsAutomatically) }
            // As OwlHub.applyAISettings: save, then the engine switch.
            runner = LatestOnlyRunner { s in disk.value = s; await bridge.apply(s) }
        }
        func commit(_ s: LocalAISettings) {
            bridge.commitSettings(s, save: { [disk] in disk.value = $0 }, runner: runner)
        }
        /// An engine running with automatic checks on, then a model change whose discovery is held,
        /// then Check automatically turned off while it is held.
        func offWhileDiscoveryIsHeld() async -> LocalAISettings {
            var s0 = BridgeTests.fast
            s0.automaticChecks = true
            commit(s0)
            await runner.idle()
            var s1 = s0
            s1.model = "other"
            hold.hold()
            commit(s1)
            let hold = self.hold
            _ = await eventually { hold.entered >= 2 }
            var s2 = s1
            s2.automaticChecks = false
            commit(s2)
            return s2
        }
    }

    private struct CountingEngine: OwlChatEngine {
        let counter: Box<Int>
        var contextBudget: Int { 100_000 }
        var title: String { "Counting" }
        var scoreKey: String { "counting" }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            counter.mutate { $0 += 1 }
            return .answer(#"{"issues":[]}"#)
        }
    }

    /// GUARD: the rig itself: before the off, the gate is open.
    @Test(.timeLimit(.minutes(1))) func theGateIsOpenBeforeTheOff() async {
        let rig = Rig()
        var s0 = BridgeTests.fast
        s0.automaticChecks = true
        rig.commit(s0)
        await rig.runner.idle()
        #expect(rig.send.allowed(), "an engine running with automatic checks on")
    }

    /// FIX astra-295: the off is on disk while the engine switch is still held.
    @Test(.timeLimit(.minutes(1))) func anOffIsSavedAtOnceWhileDiscoveryIsHeld() async {
        let rig = Rig()
        _ = await rig.offWhileDiscoveryIsHeld()
        #expect(rig.disk.value.automaticChecks == false, "saved settings still read automatic checks ON")
        rig.hold.release()
        await rig.runner.idle()
    }

    /// FIX astra-295b: discovery never returns: the quit wait hits its bound, and the saved settings still read off.
    @Test(.timeLimit(.minutes(1))) func theQuitWaitIsBoundedAndTheOffIsAlreadySaved() async {
        let rig = Rig()
        _ = await rig.offWhileDiscoveryIsHeld()
        let idle = await rig.runner.idle(timeout: 0.3)
        #expect(!idle, "discovery is held: the wait must give up")
        #expect(rig.disk.value.automaticChecks == false, "quit after the bound: saved settings must read off")
        rig.hold.release()
        await rig.runner.idle()
    }

    /// FIX astra-294: the automatic grammar pass sends nothing while the off waits behind discovery.
    @Test(.timeLimit(.minutes(1))) func theAutomaticGrammarPassSendsNothingWhileDiscoveryIsHeld() async throws {
        let rig = Rig()
        _ = await rig.offWhileDiscoveryIsHeld()
        let doc = UUID()
        let n = Box(0)
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: CountingEngine(counter: n),
                                      sendAllowed: rig.send.sendGate(userAsked: false, document: doc))
        #expect(n.value == 0, "automatic checks are off: \(n.value) grammar request(s) went out")
        #expect(!rig.send.allowed(for: doc))
        rig.hold.release()
        await rig.runner.idle()
    }

    /// GUARD astra-296: once the held apply and the queued one have run, the scheduler is not automatic.
    @Test(.timeLimit(.minutes(1))) func afterTheHeldApplyTheSchedulerIsNotAutomatic() async {
        let rig = Rig()
        _ = await rig.offWhileDiscoveryIsHeld()
        rig.hold.release()
        await rig.runner.idle()
        #expect(!rig.bridge.isAutomatic)
        #expect(!rig.send.allowed())
        #expect(rig.disk.value.automaticChecks == false)
    }

    /// GUARD: turning it back on after an off opens the gate again once the engine is ready.
    @Test(.timeLimit(.minutes(1))) func turningAutomaticBackOnReopensTheGate() async {
        let rig = Rig()
        let s2 = await rig.offWhileDiscoveryIsHeld()
        var back = s2
        back.automaticChecks = true
        rig.commit(back)
        rig.hold.release()
        await rig.runner.idle()
        #expect(rig.send.allowed())
        #expect(rig.disk.value.automaticChecks)
    }
}
