import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-297: the scheduler never starts an automatic request once its config says automatic is off,
/// even when the send gate still says yes and a timer was already past its sleep.
@Suite struct SchedulerAutomaticOffTests {
    private func rig() -> (OwlScheduler, FakeClock, FakeProvider) {
        let clock = FakeClock(), provider = FakeProvider()
        let s = OwlScheduler(provider: provider, config: .init(), clock: clock, power: FakePower(),
                             sendAllowed: { _ in true }, deliver: { _, _ in })
        return (s, clock, provider)
    }

    /// FIX: the timer's task was already past its sleep when automatic was turned off.
    @Test(.timeLimit(.minutes(1))) func aTimerAlreadyPastItsSleepSendsNothingOnceAutomaticIsOff() async {
        let (sched, clock, provider) = rig()
        let doc = UUID()
        await sched.contextChanged(context(gen: 1, doc: doc))
        _ = await eventually { clock.pendingSleepers >= 1 }
        await sched.updateConfig(.init(automatic: false))   // cancels the timer
        clock.advance(400)                                   // the wait is over
        let g = await sched.timerFired(doc)                  // a task that was past its sleep still calls this
        #expect(g != .fire, "gate said \(g)")
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(provider.calls.isEmpty, "an automatic request went out with automatic checks off: \(provider.calls)")
        #expect(await sched.requestCount == 0)
    }

    /// GUARD: asked for (Ask AI Now) still works with automatic off.
    @Test(.timeLimit(.minutes(1))) func anAskedForCheckStillRunsWithAutomaticOff() async {
        let (sched, _, provider) = rig()
        await sched.updateConfig(.init(automatic: false))
        #expect(await sched.checkNow(context(gen: 1)))
        #expect(await eventually { provider.calls == [1] })
    }

    /// GUARD: with automatic on the same sequence sends.
    @Test(.timeLimit(.minutes(1))) func theSameSequenceSendsWhenAutomaticIsOn() async {
        let (sched, clock, provider) = rig()
        let doc = UUID()
        await sched.contextChanged(context(gen: 1, doc: doc))
        _ = await eventually { clock.pendingSleepers >= 1 }
        clock.advance(400)
        #expect(await eventually { provider.calls == [1] })
        _ = sched
    }
}
