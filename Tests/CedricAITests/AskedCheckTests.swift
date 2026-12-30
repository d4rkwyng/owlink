import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-885: Ask AI Now that ran out of time or found nothing ended in silence.
@Suite struct AskedCheckTests {
    /// Someone who asked waits for the model to load too.
    @Test func anAskedCheckHasLongerThanAnAutomaticOne() async {
        let rig = SchedulerTests.Rig(hang: true)
        _ = await rig.scheduler.checkNow(context(gen: 1))
        await rig.advance(21)
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(rig.outcomes.value.isEmpty, "the automatic limit is 20 s")
        rig.clock.advance(40)
        #expect(await eventually { rig.outcomes.value == [.timedOut] })
    }

    /// GUARD: an automatic check still ends after its own limit.
    @Test func anAutomaticCheckKeepsItsLimit() async {
        let rig = SchedulerTests.Rig(hang: true)
        await rig.scheduler.contextChanged(context(gen: 1))
        await rig.advance(5)
        #expect(await eventually { rig.provider.calls == [1] })
        await rig.advance(21)
        #expect(await eventually { rig.outcomes.value == [.timedOut] })
    }

    @MainActor @Test func theAppHearsHowAnAskedCheckEnded() async {
        let bridge = LocalAIOwlBridge(registry: OwlProviderRegistry(), automaticSend: AutomaticSend(),
                                      engine: { _ in AppleIntelligenceEngine(status: .available) }, makeProvider: { _ in FakeProvider() })
        var ended: [UUID] = []
        bridge.onAskedCheckEnded = { id, _ in ended.append(id) }
        await bridge.apply(LocalAISettings(enabled: true, backend: .apple, automaticChecks: false))
        let doc = UUID()
        #expect(bridge.checkNow(context(gen: 1, doc: doc)))
        for _ in 0..<200 where ended.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(ended == [doc])
    }

    /// hunt30-26: the first check's end took the mark of the second, whose hints Quiet then dropped.
    @MainActor @Test func aSecondAskedCheckStaysAskedWhenTheFirstEnds() async {
        let provider = FakeProvider(hang: true)
        let bridge = LocalAIOwlBridge(registry: OwlProviderRegistry(), automaticSend: AutomaticSend(),
                                      engine: { _ in AppleIntelligenceEngine(status: .available) }, makeProvider: { _ in provider })
        await bridge.apply(LocalAISettings(enabled: true, backend: .apple, automaticChecks: false))
        let doc = UUID()
        #expect(bridge.checkNow(context(gen: 1, doc: doc)))
        #expect(await eventually { provider.calls == [1] })
        #expect(bridge.checkNow(context(gen: 2, doc: doc)))
        // The same text again starts nothing, and must not leave a mark behind.
        #expect(bridge.checkNow(context(gen: 2, doc: doc)))
        #expect(await eventually { provider.calls == [1, 2] && provider.cancellations == 1 })
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(bridge.isAsked(doc))
        // An edit ends it: nothing is asked any more.
        bridge.contextChanged(context(gen: 3, doc: doc))
        for _ in 0..<200 where bridge.isAsked(doc) { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!bridge.isAsked(doc))
    }

    @Test func everyEndingWithoutAHintIsExplained() {
        #expect(LocalAIOwlBridge.askedCheckNote(.delivered(count: 0)) == "Cedric found nothing to point out.")
        #expect(LocalAIOwlBridge.askedCheckNote(.timedOut)?.contains("took too long") == true)
        #expect(LocalAIOwlBridge.askedCheckNote(.failed)?.contains("didn’t answer") == true)
        // The person's own edit, or a newer check, ended it.
        #expect(LocalAIOwlBridge.askedCheckNote(.stale) == nil)
        #expect(LocalAIOwlBridge.askedCheckNote(.cancelled) == nil)
    }
}
