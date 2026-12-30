import Foundation
import Testing
@testable import CedricAI

/// r1213-05b: `eventually` must survive a process-wide stall (the cooperative pool frozen for tens of seconds
/// on a 3-core CI runner) AND still end a genuine hang within a hard wall cap that sits well inside the CI
/// job limit. A virtual clock makes every case instant and deterministic.
final class VirtualClock: EventuallyClock, @unchecked Sendable {
    private let lock = NSLock()
    private var t = 0.0
    private var sleeps = 0
    /// Every sleep advances `perSleep` virtual seconds; the sleep numbered `stallAt` also advances `stall` more.
    let perSleep: Double, stallAt: Int, stall: Double
    init(perSleep: Double = eventuallyPollInterval, stallAt: Int = -1, stall: Double = 0) {
        self.perSleep = perSleep; self.stallAt = stallAt; self.stall = stall
    }
    func now() -> Double { lock.withLock { t } }
    var sleepCount: Int { lock.withLock { sleeps } }
    func sleep(seconds: Double) async {
        lock.withLock {
            t += perSleep
            sleeps += 1
            if sleeps == stallAt { t += stall }
        }
    }
}

/// Blocks the calling thread (a stall); a sync func because `Thread.sleep` is unavailable in async code.
func blockThread(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

@Suite struct EventuallyHelperTests {
    @Test func capIsAtMost120UpToSixtySecondsAndNeverBelowTheBudgetPlus60() {
        for s in [0.05, 1, 2, 8, 10, 30, 60] as [Double] {
            #expect(eventuallyCap(seconds: s) <= 120, "seconds \(s)")
        }
        for s in [0.05, 1, 10, 30, 60, 100, 180, 1000] as [Double] {
            #expect(eventuallyCap(seconds: s) >= s + 60, "seconds \(s)")
        }
        #expect(eventuallyCap(seconds: 1) == 61)
        #expect(eventuallyCap(seconds: 10) == 70)
        #expect(eventuallyCap(seconds: 30) == 120)
        #expect(eventuallyCap(seconds: 60) == 120)
        #expect(eventuallyCap(seconds: 180) == 240)
    }

    @Test func aStallLongerThanTheBudgetStillPasses() async {
        let clock = VirtualClock(stallAt: 10, stall: 30)
        let r = await eventuallyRun(seconds: 2, clock: clock) { clock.now() >= 31 }
        #expect(r == .satisfied)
    }

    @Test func aStallLeavesTheFullPollBudgetForALateCondition() async {
        // The wall budget is gone after the stall, but only 10 of the 400 polls ran: keep polling.
        let clock = VirtualClock(stallAt: 10, stall: 30)
        let r = await eventuallyRun(seconds: 2, clock: clock) { clock.sleepCount >= 300 }
        #expect(r == .satisfied)
    }

    @Test func aHangFailsWithinTheCapWhenPollsAreSlow() async {
        // Each poll costs 1 s of wall (a starved pool): 2000 polls would be ~2000 s without a cap.
        let clock = VirtualClock(perSleep: 1)
        let r = await eventuallyRun(seconds: 10, clock: clock) { false }
        guard case .timedOut(_, let wall, _) = r else { Issue.record("a hang passed: \(r)"); return }
        #expect(wall <= eventuallyCap(seconds: 10) + 2, "wall \(wall)")
        #expect(eventuallyCap(seconds: 10) <= 120)
    }

    @Test func aHangFailsWithinTheCapForTheLongestCaller() async {
        // seconds: 180 (BuiltInTests' download waits) keeps its floor: it gives up at the 240 s wall cap.
        let clock = VirtualClock(perSleep: 1)
        let r = await eventuallyRun(seconds: 180, clock: clock) { false }
        guard case .timedOut(let m, let wall, _) = r else { Issue.record("a hang passed: \(r)"); return }
        #expect(wall >= 240 && wall <= 241, "wall \(wall)")
        #expect(m.contains("wall cap 240"), "\(m)")
    }

    @Test func aStarvedThirtySecondWaitGivesUpAtTheCapOf120() async {
        let clock = VirtualClock(perSleep: 1)
        let r = await eventuallyRun(seconds: 30, clock: clock) { false }
        guard case .timedOut(let m, let wall, _) = r else { Issue.record("a hang passed: \(r)"); return }
        #expect(wall >= 120 && wall <= 121, "wall \(wall)")
        #expect(m.contains("wall cap 120"), "\(m)")
    }

    @Test func aPlainHangEndsAtTheNominalBudget() async {
        let clock = VirtualClock()
        let r = await eventuallyRun(seconds: 10, clock: clock) { false }
        guard case .timedOut(_, let wall, let polls) = r else { Issue.record("a hang passed: \(r)"); return }
        #expect(polls == 2000, "polls \(polls)")
        #expect(wall >= 10 && wall <= 10.1, "wall \(wall)")
    }

    @Test func theMessageNamesThePollBudgetLimit() async {
        let r = await eventuallyRun(seconds: 10, clock: VirtualClock()) { false }
        guard case .timedOut(let m, _, _) = r else { Issue.record("a hang passed: \(r)"); return }
        #expect(m.contains("poll budget"), "\(m)")
        #expect(m.contains("2000 polls"), "\(m)")
        #expect(m.contains("wall"), "\(m)")
    }

    @Test func theMessageNamesTheWallCapLimit() async {
        let r = await eventuallyRun(seconds: 10, clock: VirtualClock(perSleep: 1)) { false }
        guard case .timedOut(let m, _, _) = r else { Issue.record("a hang passed: \(r)"); return }
        #expect(m.contains("wall cap"), "\(m)")
        #expect(m.contains("70"), "\(m)")
    }

    @Test func aRealHangEndsAndRecordsNothingWhenNotRecording() async {
        let t0 = ContinuousClock.now
        let ok = await eventually(seconds: 0.05, record: false) { false }
        #expect(!ok)
        // Wall cap for seconds: 0.05 is 60.05 s; a loaded 3-core CI runner can stall 30+ s at startup,
        // and one took 66.4 s here (flake-32). It must end; how late says nothing about the helper.
        #expect(ContinuousClock.now - t0 < .seconds(120))
    }

    // Blocks a thread on purpose: off the cooperative pool, so this test does not cause the stalls it guards against.
    @Test(.offPool) func aRealBlockedPollerStillPasses() async {
        // The first poll blocks the thread for longer than the whole budget (a stall), then the condition holds.
        let calls = Box(0)
        let ok = await eventually(seconds: 0.2, record: false) {
            let n = calls.value; calls.mutate { $0 += 1 }
            if n == 0 { blockThread(0.5); return false }
            return true
        }
        #expect(ok)
    }
}
