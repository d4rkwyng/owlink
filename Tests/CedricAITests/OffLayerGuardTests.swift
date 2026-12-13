import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// r1213-06 (privacy, defence in depth): "with automatic checks or AI off, no automatic POST is sent" rests on
/// several layers, and the end-to-end tests (`OffAlwaysAppliesTests`) still pass when any one of them is
/// removed, because the others stop the send. Each test here pins ONE layer, so removing any single layer
/// fails at least one test:
///
/// - the bridge declines an edit (`LocalAIOwlBridge.contextChanged` / `wantsContext`);
/// - the bridge's send gate closes (the `sendAllowed` it gives the scheduler);
/// - `OwlScheduler.updateConfig` cancels an armed timer;
/// - `OwlScheduler.gate` says `.automaticOff`;
/// - `OwlScheduler.start` re-checks `config.automatic`;
/// - `LocalAIOwlBridge.teardown` shuts the old scheduler down;
/// - the timer holds the scheduler weakly, so a dropped scheduler is freed and its timer cannot fire it.
///
/// GUARDs: they pass on the base too; the mutation table in the task report is the evidence.
@Suite(.serialized) struct OffLayerGuardTests {
    private func scheduler(automatic: Bool = true) -> (OwlScheduler, FakeClock, FakeProvider) {
        let clock = FakeClock(), provider = FakeProvider()
        let s = OwlScheduler(provider: provider, config: .init(automatic: automatic), clock: clock, power: FakePower(),
                             sendAllowed: { _ in true }, deliver: { _, _ in })
        return (s, clock, provider)
    }

    /// A context fed with automatic checks on, and its pause timer armed on the test clock (recorded, bounded).
    private func armed(_ s: OwlScheduler, _ clock: FakeClock, doc: UUID) async {
        await s.contextChanged(context(gen: 1, doc: doc))
        _ = await eventually(seconds: 30, observed: { "sleepers \(clock.pendingSleepers), armed \(await s.debugArmedTimerCount)" }) {
            await s.debugArmedTimerCount == 1 && clock.pendingSleepers >= 1
        }
    }

    // MARK: Scheduler layers

    /// GUARD (layer: `updateConfig` cancels armed timers): turning automatic off leaves no timer armed.
    @Test(.timeLimit(.minutes(1))) func turningAutomaticOffCancelsTheArmedTimer() async {
        let (sched, clock, _) = scheduler()
        let doc = UUID()
        await armed(sched, clock, doc: doc)
        await sched.updateConfig(.init(automatic: false))
        let timers = await sched.debugArmedTimerCount
        #expect(timers == 0, "automatic off: \(timers) pause timer(s) still armed")
    }

    /// GUARD (layer: the gate's `.automaticOff`): once off, the gate answers `.automaticOff` even after the
    /// whole pause and interval have passed, and a timer reaching it starts nothing.
    @Test(.timeLimit(.minutes(1))) func theGateSaysAutomaticOffOnceTurnedOff() async {
        let (sched, clock, provider) = scheduler()
        let doc = UUID()
        await armed(sched, clock, doc: doc)
        await sched.updateConfig(.init(automatic: false))
        clock.advance(400)
        let g = await sched.gate(for: doc)
        #expect(g == .automaticOff, "automatic off: the gate said \(g)")
        let fired = await sched.timerFired(doc)
        #expect(fired == .automaticOff, "automatic off: a timer reaching the gate got \(fired)")
        #expect(await sched.requestCount == 0, "automatic off: a request was started")
        #expect(provider.calls.isEmpty)
    }

    /// GUARD (layer: `start`'s re-check of `config.automatic`): with automatic off, an automatic start that got
    /// past the gate (a timer, or a gate bug) still starts nothing. The control on a second scheduler, with
    /// automatic on, shows the seam does start a request when allowed.
    @Test(.timeLimit(.minutes(1))) func startRefusesAnAutomaticRequestWithAutomaticOff() async {
        let (sched, clock, _) = scheduler()
        let doc = UUID()
        await armed(sched, clock, doc: doc)
        await sched.updateConfig(.init(automatic: false))
        clock.advance(400)
        await sched.debugStartAsIfTimerFired(doc)
        #expect(await sched.requestCount == 0, "automatic off: start sent an automatic request")
        #expect(await sched.debugInFlightCount == 0)

        let (control, controlClock, controlProvider) = scheduler()
        let other = UUID()
        await armed(control, controlClock, doc: other)
        controlClock.advance(400)
        _ = await eventually(seconds: 30, observed: { "requests \(await control.requestCount)" }) { await control.requestCount == 1 }
        #expect(await eventually(seconds: 30, observed: { "calls \(controlProvider.calls)" }) { controlProvider.calls == [1] },
                "control: automatic on, the armed timer must send")
    }

    /// GUARD (layer: the timer's `[weak self]`): a scheduler the bridge drops while a timer is armed is freed;
    /// the sleeping timer does not keep it alive, so it can never fire it.
    @Test(.timeLimit(.minutes(1))) func aDroppedSchedulerWithAnArmedTimerIsFreed() async {
        let clock = FakeClock()
        let weakRef = WeakScheduler()
        do {
            let s = OwlScheduler(provider: FakeProvider(), config: .init(), clock: clock, power: FakePower(),
                                 sendAllowed: { _ in true }, deliver: { _, _ in })
            await armed(s, clock, doc: UUID())
            weakRef.value = s
        }
        let freed = await eventually(seconds: 10, observed: { "the scheduler is still alive with \(clock.pendingSleepers) sleeper(s)" }) {
            weakRef.value == nil
        }
        #expect(freed, "a dropped scheduler with an armed timer must be freed")
    }

    // MARK: Bridge layers

    /// GUARD (layer: the bridge declines edits): with automatic off the bridge does not want the document's
    /// context and declines an edit instead of passing it to the scheduler.
    @MainActor @Test(.timeLimit(.minutes(2))) func theBridgeDeclinesEditsOnceAutomaticIsOff() async {
        let rig = OffAlwaysAppliesTests.Rig()
        await rig.start()
        let doc = UUID()
        #expect(rig.bridge.wantsContext(for: doc), "control: automatic on, the bridge wants the context")
        _ = await rig.change { $0.automaticChecks = false }
        #expect(rig.bridge.wantsContext(for: doc) == false, "automatic off: the bridge still wants the context")
        let decision = await rig.editExpectingNoSend()
        #expect(decision == .declined, "automatic off: the bridge must decline the edit, got \(String(describing: decision))")
    }

    /// GUARD (layer: the bridge's send gate): the `sendAllowed` the bridge gave the running scheduler says no
    /// once automatic checks are off (it was yes before, on the same scheduler).
    @MainActor @Test(.timeLimit(.minutes(2))) func theSchedulersSendGateClosesOnceAutomaticIsOff() async {
        let rig = OffAlwaysAppliesTests.Rig()
        await rig.start()
        let doc = UUID()
        guard let sched = rig.bridge.scheduler else { Issue.record("no scheduler after start"); return }
        let gate = await sched.sendAllowed
        #expect(gate(doc), "control: automatic on, the send gate must say yes")
        _ = await rig.change { $0.automaticChecks = false }
        #expect(rig.bridge.scheduler === sched, "a schedule-only change keeps the scheduler")
        #expect(gate(doc) == false, "automatic off: the scheduler's send gate still says yes")
    }

    /// GUARD (layer: teardown shuts the scheduler down): turning AI off with a timer armed leaves the old
    /// scheduler with no documents and no timer (the test holds it, so only `shutdown` can empty it).
    @MainActor @Test(.timeLimit(.minutes(2))) func turningAIOffShutsTheOldSchedulerDown() async {
        let rig = OffAlwaysAppliesTests.Rig()
        await rig.start()
        let doc = UUID()
        await rig.editAndArm(gen: 1, doc: doc)
        guard let old = rig.bridge.scheduler else { Issue.record("no scheduler after start"); return }
        #expect(await old.debugArmedTimerCount == 1, "control: the edit must have armed a timer")
        _ = await rig.change { $0.enabled = false }
        #expect(rig.bridge.scheduler == nil)
        let shut = await eventually(seconds: 10, observed: {
            "old scheduler: documents \(await old.debugDocumentCount), timers \(await old.debugArmedTimerCount)"
        }) {
            let documents = await old.debugDocumentCount, timers = await old.debugArmedTimerCount
            return documents == 0 && timers == 0
        }
        #expect(shut, "AI off: the old scheduler was not shut down")
    }

    /// GUARD (the hold's signal, `debugForwardsPending`): a forwarded edit counts as pending from the moment the
    /// bridge decides to forward it until its task has handed it to the scheduler, then the count is back to 0
    /// and `debugNothingPending` can turn true. Without it the hold could read "settled" before the scheduler
    /// has seen the edit.
    @MainActor @Test(.timeLimit(.minutes(2))) func aForwardedEditIsPendingUntilItsTaskHasRun() async {
        let rig = OffAlwaysAppliesTests.Rig()
        await rig.start()
        let bridge = rig.bridge
        #expect(bridge.debugForwardsPending == 0, "control: nothing forwarded yet")
        // Baseline: settled before the edit, so the `false` below can only come from the forward.
        let settled = await eventually(seconds: 30, observed: { await bridge.debugPendingSummary() }) {
            await bridge.debugNothingPending()
        }
        #expect(settled, "baseline: nothing pending before the edit")
        bridge.contextChanged(context(gen: 1, doc: UUID()))
        // Same main-actor turn: the forwarding task cannot have run yet.
        #expect(bridge.debugContextDecisions.last == .forwarded, "automatic on: the edit must be forwarded")
        #expect(bridge.debugForwardsPending == 1, "a forwarded edit must count as pending, got \(bridge.debugForwardsPending)")
        #expect(await bridge.debugNothingPending() == false, "a forwarded edit not yet run must not read as settled")
        let back = await eventually(seconds: 30, observed: { "forwards pending \(await bridge.debugForwardsPending)" }) {
            await bridge.debugForwardsPending == 0
        }
        #expect(back, "the forwarding task ran, so the count must be back to 0")
    }
}

/// Holds a scheduler weakly, readable from a `@Sendable` poll.
final class WeakScheduler: @unchecked Sendable {
    private let lock = NSLock()
    private weak var _value: OwlScheduler?
    var value: OwlScheduler? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
