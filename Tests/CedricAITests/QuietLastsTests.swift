import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Quiet for 1 Hour lasts its hour: over a relaunch (astra-469) and whatever the Mac's clock is set to (astra-646).
@Suite @MainActor struct QuietLastsTests {
    private final class Time: @unchecked Sendable {
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        var up: TimeInterval = 5_000
        func pass(_ s: TimeInterval) { date += s; up += s }
    }
    private let suite = TestDefaults.make("cedric-tests-")
    private let time = Time()

    /// The app started (again), with what the last run saved.
    private func launch(boot: String? = "one") -> OwlCoordinator {
        let time = self.time
        return OwlCoordinator(registry: OwlProviderRegistry(), defaults: suite.defaults, clock: { time.date }, uptime: { time.up }, bootSession: boot)
    }

    /// FIX (astra-469)
    @Test func quietGoesOnAfterARelaunch() {
        launch().quiet(for: 3600)
        time.pass(600)
        let again = launch()
        #expect(again.isQuiet)
        #expect(!again.automaticSend.allowed() && !again.automaticSend.mayStart(userAsked: false, document: UUID()))
        #expect(again.automaticSend.mayStart(userAsked: true, document: UUID()))
        time.pass(2_999)
        #expect(again.isQuiet && launch().isQuiet)
        time.pass(2)
        #expect(!again.isQuiet && !launch().isQuiet, "an hour from when it began, not from the relaunch")
        #expect(again.automaticSend.allowed())
    }

    /// FIX (astra-584): the app is told when the time is up, also for a Quiet from before a relaunch, and only then.
    @Test func theEndOfQuietIsReported() async throws {
        let c = OwlCoordinator(registry: OwlProviderRegistry(), defaults: suite.defaults)
        var ends = 0
        c.onQuietEnd = { ends += 1 }
        c.quiet(for: 0.2)
        c.endQuiet()
        c.quiet(for: 3600)
        try await Task.sleep(for: .milliseconds(400))
        #expect(ends == 0 && c.isQuiet, "ended by the user, and begun again")
        c.quiet(for: 1)
        let again = OwlCoordinator(registry: OwlProviderRegistry(), defaults: suite.defaults)
        again.onQuietEnd = { ends += 1 }
        let deadline = ContinuousClock.now + .seconds(60)
        while ends < 2, .now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ends == 2 && !c.isQuiet && !again.isQuiet)
    }

    /// GUARD: Resume Hints ends the saved one too.
    @Test func endingQuietIsKeptOverARelaunch() {
        let first = launch()
        first.quiet(for: 3600)
        first.endQuiet()
        #expect(!first.isQuiet && !launch().isQuiet)
    }

    /// FIX (astra-646): a clock set forward doesn't end it, one set back doesn't make it longer.
    @Test(arguments: [7_200.0, -7_200.0]) func settingTheClockDoesNotChangeQuiet(by change: TimeInterval) {
        let c = launch()
        c.quiet(for: 3600)
        time.pass(60)
        time.date += change
        #expect(c.isQuiet && !c.automaticSend.allowed())
        #expect(c.quietUntil.map { abs($0.timeIntervalSince(time.date) - 3_540) < 1 } == true, "shown by the clock as it is now")
        // Also when it was set while the app was closed, or before a relaunch.
        #expect(launch().isQuiet)
        time.pass(3_541)
        #expect(!c.isQuiet && !launch().isQuiet && c.automaticSend.allowed())
    }

    /// After a restart of the Mac only the clock tells the time, and Quiet is never longer than was asked for.
    @Test func afterARestartTheClockDecides() {
        launch().quiet(for: 3600)
        time.date += 1_800; time.up = 30
        #expect(launch(boot: "two").isQuiet)
        #expect(launch(boot: nil).isQuiet)
        time.date += 1_801
        #expect(!launch(boot: "two").isQuiet)
        time.date -= 500_000
        let left = launch(boot: "two").automaticSend.quietRemaining
        #expect(left.map { $0 <= 3_600 } == true)
    }

    /// GUARD: damaged settings are no Quiet, and no crash.
    @Test func damagedSettingsAreIgnored() {
        for bad in [["end": "soon"], ["end": Date(), "length": Double.nan, "deadline": 1.0], [:]] as [[String: Any]] {
            suite.defaults.set(bad, forKey: OwlCoordinator.quietKey)
            #expect(!launch().isQuiet)
        }
    }

    @Test func theSystemsUptimeMovesForward() {
        let a = AutomaticSend.systemUptime()
        #expect(a > 0 && AutomaticSend.systemUptime() >= a)
        let real = AutomaticSend()
        real.setQuiet(until: Date().addingTimeInterval(3600))
        #expect(real.isQuiet() && real.quietRemaining.map { abs($0 - 3600) < 5 } == true)
    }
}

/// astra-699: text the scheduler was only given so that an edit cancels an asked-for check is never sent by a timer.
@Suite struct KeptTextIsNotSentTests {
    private final class Allowed: @unchecked Sendable { var yes = true }
    private struct Rig {
        let clock = FakeClock(), provider = FakeProvider(hang: true), allowed = Allowed(), doc = UUID()
        let scheduler: OwlScheduler
        init(automatic: Bool = true) {
            let allowed = self.allowed
            scheduler = OwlScheduler(provider: provider, config: .init(automatic: automatic), clock: clock, power: FakePower(),
                                     sendAllowed: { _ in allowed.yes }, deliver: { _, _ in })
        }
        func on(_ automatic: Bool) async { await scheduler.updateConfig(.init(automatic: automatic)) }
        /// A long time passes, whether or not a timer waits for it.
        func later() async {
            for _ in 0..<3 {
                try? await Task.sleep(nanoseconds: 60_000_000)
                clock.advance(1_000)
                _ = await scheduler.timerFired(doc)
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
    }

    /// FIX: Ask AI Now with automatic checks off, an edit during it, the text deleted after it, automatic checks on.
    @Test(.timeLimit(.minutes(1))) func anEditDuringAnAskedCheckIsNotSentWhenAutomaticIsTurnedOn() async {
        let rig = Rig(automatic: false)
        #expect(await rig.scheduler.checkNow(context(gen: 1, doc: rig.doc)))
        #expect(await eventually { rig.provider.calls == [1] })
        await rig.scheduler.contextChanged(context(gen: 2, doc: rig.doc))
        await rig.on(true)
        await rig.later()
        #expect(rig.provider.calls == [1], "text from before the deletion was sent: \(rig.provider.calls)")
        // The text as it is, fed by the next edit or scroll, is checked.
        await rig.scheduler.contextChanged(context(gen: 3, doc: rig.doc))
        await rig.later()
        #expect(rig.provider.calls == [1, 3])
    }

    /// FIX: text held when automatic checks were turned off (its timer still waiting) and deleted meanwhile.
    @Test(.timeLimit(.minutes(1))) func textHeldWhenAutomaticWentOffIsNotSentWhenItIsBackOn() async {
        let rig = Rig()
        await rig.scheduler.contextChanged(context(gen: 1, doc: rig.doc))
        await rig.on(false)
        await rig.on(true)
        await rig.later()
        #expect(rig.provider.calls.isEmpty, "\(rig.provider.calls)")
    }

    /// FIX: the same with Quiet (or Not in This File), which ends by itself.
    @Test(.timeLimit(.minutes(1))) func anEditDuringAnAskedCheckInQuietIsNotSentWhenQuietEnds() async {
        let rig = Rig()
        rig.allowed.yes = false
        #expect(await rig.scheduler.checkNow(context(gen: 1, doc: rig.doc)))
        #expect(await eventually { rig.provider.calls == [1] })
        await rig.scheduler.contextChanged(context(gen: 2, doc: rig.doc))
        rig.allowed.yes = true
        await rig.later()
        #expect(rig.provider.calls == [1], "\(rig.provider.calls)")
    }
}
