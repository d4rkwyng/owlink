import Foundation
import Testing

/// flake-10-slow: `eventually` must be bounded by a monotonic deadline, not by an iteration count. The old loop ran
/// `seconds * 200` iterations of (cond + 5 ms sleep), so a slow `cond` (a loaded runner) stretched a "10 s" wait to 50 s+.
@Suite struct EventuallyDeadlineTests {
    @Test func slowConditionStillEndsAtTheDeadline() async {
        // Load-monotone measure (no wall-clock upper bound): count the polls. Each poll takes ~20 ms, so a 0.2 s
        // deadline allows ~8 polls and load can only lower that. The old iteration-bound loop always made 41 polls.
        let polls = Box<Int>(0)
        let ok = await eventually(seconds: 0.2, record: false) {
            polls.mutate { $0 += 1 }
            try? await Task.sleep(nanoseconds: 20_000_000)
            return false
        }
        #expect(ok == false)
        #expect(polls.value >= 1 && polls.value < 20, "0.2 s budget made \(polls.value) polls")
    }

    @Test func conditionTrueInsideTheBudgetPasses() async {
        let start = ContinuousClock.now
        // Becomes true ~150 ms in, inside the 0.2 s budget.
        let ok = await eventually(seconds: 0.2, record: false) { start.duration(to: .now) >= .milliseconds(150) }
        #expect(ok)
    }

    @Test func returnsAtOnceWhenTheConditionHolds() async {
        let polls = Box<Int>(0)
        let ok = await eventually(seconds: 5, record: false) { polls.mutate { $0 += 1 }; return true }
        #expect(ok)
        #expect(polls.value == 1)
    }

    @Test func aFinalCheckIsMadeAfterTheDeadline() async {
        // A zero budget never enters the loop: the one final check must still run and may succeed (no timing involved).
        let polls = Box<Int>(0)
        let ok = await eventually(seconds: 0, record: false) { polls.mutate { $0 += 1 }; return true }
        #expect(ok)
        #expect(polls.value == 1)
    }

    @Test func aCancelledWaitStopsAtOnce() async {
        let polls = Box<Int>(0)
        let t = Task { await eventually(seconds: 30, record: false) { polls.mutate { $0 += 1 }; return false } }
        t.cancel()
        let ok = await t.value
        #expect(ok == false)
        #expect(polls.value < 50, "a cancelled 30 s wait polled \(polls.value) times")
    }
}
