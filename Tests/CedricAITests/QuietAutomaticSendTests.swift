import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Quiet for 1 Hour (and Never, Not in This File, automatic off) must stop every
/// automatic send, checked when the request is about to go out. The paths:
/// the scheduler's hints (`OwlScheduler.start`, every provider), and the Mac's
/// automatic AI grammar (`AIGrammar.check` with `sendAllowed`). A request the
/// user asked for goes through.
@Suite struct QuietAutomaticSendTests {
    struct Rig {
        let clock = FakeClock()
        let power = FakePower()
        let provider = FakeProvider()
        let send = AutomaticSend()
        let scheduler: OwlScheduler

        init() {
            let send = self.send
            scheduler = OwlScheduler(provider: provider, config: .init(), clock: clock, power: power,
                                     sendAllowed: { send.allowed(for: $0) },
                                     deliver: { _, _ in })
        }

        func advance(_ dt: TimeInterval, sleepers: Int = 1) async {
            _ = await eventually { clock.pendingSleepers >= sleepers }
            clock.advance(dt)
            await Task.yield()
        }

        func quietHour() { send.setQuiet(until: Date().addingTimeInterval(3600)) }
    }

    // MARK: The scheduler (automatic hints, every provider)

    @Test func quietOnSendsNothingAutomatically() async {
        let rig = Rig()
        rig.quietHour()
        await rig.scheduler.contextChanged(context(gen: 1))
        await rig.advance(5)
        try? await Task.sleep(nanoseconds: 60_000_000)
        #expect(rig.provider.calls.isEmpty, "Quiet is on: the provider was asked \(rig.provider.calls)")
        #expect(await rig.scheduler.requestCount == 0)
    }

    /// HK-47 (PR #132 review): the one regression this gate could bring is Quiet ending
    /// and hints not coming back. A send refused during Quiet must leave nothing behind
    /// that stops the same document's next edit from sending once Quiet is over.
    @Test func afterAQuietRefusalTheSameDocumentsNextEditSendsOnceQuietEnds() async {
        let rig = Rig()
        let doc = UUID()
        rig.quietHour()
        await rig.scheduler.contextChanged(context(gen: 1, doc: doc))
        await rig.advance(5)
        try? await Task.sleep(nanoseconds: 60_000_000)
        #expect(rig.provider.calls.isEmpty, "Quiet is on: the provider was asked \(rig.provider.calls)")
        rig.send.setQuiet(until: nil)
        await rig.scheduler.contextChanged(context(gen: 2, doc: doc))
        await rig.advance(5)
        #expect(await eventually { rig.provider.calls == [2] }, "after Quiet: \(rig.provider.calls)")
    }

    @Test func quietOffSendsAutomatically() async {
        let rig = Rig()
        await rig.scheduler.contextChanged(context(gen: 1))
        await rig.advance(5)
        #expect(await eventually { rig.provider.calls == [1] })
    }

    @Test func aHintQueuedBeforeQuietStartsSendsNothingAfterIt() async {
        let rig = Rig()
        let doc = UUID()
        await rig.scheduler.contextChanged(context(gen: 1, doc: doc))
        #expect(await eventually { rig.clock.pendingSleepers == 1 }, "queued: the timer is waiting")
        rig.quietHour()   // Quiet for 1 Hour begins after the hint was queued
        await rig.advance(5)
        try? await Task.sleep(nanoseconds: 60_000_000)
        #expect(rig.provider.calls.isEmpty, "queued before Quiet, dispatched after it: asked \(rig.provider.calls)")
        #expect(await rig.scheduler.requestCount == 0)
    }

    @Test func endingQuietLetsTheNextEditSend() async {
        let rig = Rig()
        let doc = UUID()
        rig.quietHour()
        await rig.scheduler.contextChanged(context(gen: 1, doc: doc))
        await rig.advance(5)
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(rig.provider.calls.isEmpty)
        rig.send.setQuiet(until: nil)
        await rig.scheduler.contextChanged(context(gen: 2, doc: doc))
        await rig.advance(5)
        #expect(await eventually { rig.provider.calls == [2] })
    }

    @Test func neverAndHintsOffForTheFileStopTheSchedulerToo() async {
        let rig = Rig()
        let doc = UUID()
        rig.send.setHintsOff(doc, true)
        await rig.scheduler.contextChanged(context(gen: 1, doc: doc))
        await rig.advance(5)
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(rig.provider.calls.isEmpty, "Not in This File: \(rig.provider.calls)")
        let other = Rig()
        other.send.setAutomaticOn(false)
        await other.scheduler.contextChanged(context(gen: 1))
        await other.advance(5)
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(other.provider.calls.isEmpty, "automatic off: \(other.provider.calls)")
    }

    @Test func anExplicitAskDuringQuietStillSends() async {
        let rig = Rig()
        rig.quietHour()
        #expect(await rig.scheduler.checkNow(context(gen: 1)))
        #expect(await eventually { rig.provider.calls == [1] })
    }

    // MARK: The bridge the app uses (the coordinator's gate reaches the scheduler)

    /// Driven by a fake clock and fake power, never wall time: with real timers, a loaded
    /// runner (CI's macOS 15 job) could run the Quiet-time check only after `endQuiet`, so the
    /// first document sent too and the model was asked twice, never exactly once.
    @Test @MainActor func theCoordinatorsQuietReachesTheBridgesScheduler() async {
        let (defaults, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        let provider = SlowProvider(delay: 0.01)
        let clock = FakeClock()
        let registry = OwlProviderRegistry()
        let coordinator = OwlCoordinator(registry: registry, defaults: defaults)
        let bridge = LocalAIOwlBridge(registry: registry, automaticSend: coordinator.automaticSend,
                                      clock: clock, power: FakePower(), makeProvider: { _ in provider },
                                      serverConsent: { _ in true })
        await bridge.apply(LocalAISettings(enabled: true, backend: .lmStudio, model: "test-qwen", minInterval: 0.1,
                                           pauseDelay: 0.05, timeout: 0.5, minIdle: 0, automaticChecks: true))
        let doc = UUID()
        coordinator.quiet(for: 3600)
        bridge.contextChanged(context(gen: 1, doc: doc))
        #expect(await eventually { clock.pendingSleepers >= 1 }, "the scheduler never armed its timer")
        clock.advance(5)
        // The scheduler has looked at the document and Quiet refused it.
        let sched = bridge.scheduler!
        #expect(await eventually { await sched.gate(for: doc) == .sendNotAllowed })
        await Task.yield()
        #expect(provider.calls == 0, "Quiet: the model was asked \(provider.calls) time(s)")
        coordinator.endQuiet()
        bridge.contextChanged(context(gen: 2, doc: doc))
        #expect(await eventually { clock.pendingSleepers >= 1 }, "the next edit never armed the timer")
        clock.advance(5)
        #expect(await eventually { @MainActor in provider.calls == 1 })
    }

    // MARK: Item 1 and 3 of the review

    @Test @MainActor func aBridgeWhoseGateSaysNoSendsNothingAutomatically() async {
        // The bridge cannot be built without a gate; one that says no (automatic off) must stop its scheduler.
        let provider = SlowProvider(delay: 0.01)
        let gate = AutomaticSend()
        gate.setAutomaticOn(false)
        let bridge = LocalAIOwlBridge(registry: OwlProviderRegistry(), automaticSend: gate, makeProvider: { _ in provider },
                                      serverConsent: { _ in true })
        await bridge.apply(LocalAISettings(enabled: true, backend: .lmStudio, model: "test-qwen", minInterval: 0.1,
                                           pauseDelay: 0.05, timeout: 0.5, minIdle: 0, automaticChecks: true))
        bridge.contextChanged(context(gen: 1))
        try? await Task.sleep(nanoseconds: 400_000_000)
        #expect(provider.calls == 0, "gate closed: the model was asked \(provider.calls) time(s)")
    }

    @Test func grammarNeverDoesNotStopANonGrammarSchedulerHint() async {
        let rig = Rig()
        rig.send.setGrammarNever(true)
        await rig.scheduler.contextChanged(context(gen: 1))
        await rig.advance(5)
        #expect(await eventually { rig.provider.calls == [1] }, "Never on the grammar hint must not silence the other hints")
    }
}
