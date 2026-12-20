import Foundation
import Testing
@testable import CedricCore

/// flake-31 regression: pool exhaustion through BoundedRead's public API only. Hundreds of reads
/// whose work blocks are started, so four hold the pool's workers and the rest are queued; then the
/// body of `CompareJobsTests.twoTabsBothComplete_FIX` (two `prepareInBackground` compares, each
/// completion on a private serial queue, same 10 s bound) must still finish. On the old BoundedRead
/// every queued read parked a GCD worker until its deadline, so past ~64 reads both compares timed out.
/// Every blocker is released on the way out.
@Suite(.serialized, .offPool, .poolExclusive) struct Flake31StressTests {
    /// Same bound `twoTabsBothComplete_FIX` passes to `Waits.signal`.
    static let bound: TimeInterval = 10
    /// Backstop if a release is skipped. Long enough to outlast saturation plus both waits.
    static let hold: TimeInterval = 40

    struct TwoTabWait: Sendable {
        var j1Cancelled: Bool
        var j2Cancelled: Bool
        var firstTimedOut: Bool
        var secondTimedOut: Bool
        var observed: String
    }

    /// `twoTabsBothComplete_FIX`, returning the timeouts instead of recording them
    /// while a saturated pool could stall the runner. The gate is signalled again
    /// on the way out so a reader that did start is not left parked.
    static func twoTabsBothComplete() -> TwoTabWait {
        let reg = CompareJobs<Int>()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal(); gate.signal() }
        let s = DispatchSemaphore(value: 0)
        let (j1, _) = CompareJobsTests.start(reg, tab: 1, subtitle: "one", gate: gate) { _ in s.signal() }
        let (j2, _) = CompareJobsTests.start(reg, tab: 2, subtitle: "two", gate: gate) { _ in s.signal() }
        let j1Cancelled = j1.isCancelled
        let j2Cancelled = j2.isCancelled
        gate.signal(); gate.signal()
        let firstTimedOut = s.wait(timeout: .now() + bound) != .success
        let secondTimedOut = s.wait(timeout: .now() + bound) != .success
        let observed = "j1.isCancelled=\(j1.isCancelled) j2.isCancelled=\(j2.isCancelled)"
        return TwoTabWait(j1Cancelled: j1Cancelled, j2Cancelled: j2Cancelled,
                          firstTimedOut: firstTimedOut, secondTimedOut: secondTimedOut,
                          observed: observed)
    }

    static func record(_ w: TwoTabWait, extra: String = "") {
        #expect(!w.j1Cancelled, "starting a compare in tab 2 cancelled tab 1's compare")
        #expect(!w.j2Cancelled)
        let observed = w.observed + extra
        if w.firstTimedOut {
            Issue.record("the first tab's compare completed timed out after \(Int(bound)) s: \(observed) [\(#fileID):\(#line)]")
        }
        if w.secondTimedOut {
            Issue.record("the second tab's compare completed (only one of two finished) timed out after \(Int(bound)) s: \(observed) [\(#fileID):\(#line)]")
        }
    }

    static func parkedCount() -> Int {
        #if DEBUG
        BoundedReadPool.parked.count
        #else
        -1
        #endif
    }

    /// Hypothesis 1, GCD global pool exhaustion. Many `BoundedRead`s park on
    /// `BoundedReadPool` (4 hold the slots in `work`, the rest sit in `slots.wait`),
    /// each holding a worker from the shared pool. The two-tab compare is started
    /// only after that park has settled. This is a stress reproducer for flake-31.
    @Test func flake31_poolExhaustion() {
        // Above the ~64-thread cap the flake was reported against, and above this
        // host's kern.wq_max_threads (512), so the parked waits take every worker.
        let readers = Int(ProcessInfo.processInfo.environment["FLAKE31_READERS"] ?? "") ?? 600
        let pool = PoolLoad(count: readers, hold: Self.hold)
        defer { pool.releaseAllAndDrain() }
        let parkedAtStart = pool.waitUntilSettled(timeout: 5)
        let wait = Self.twoTabsBothComplete()
        let parkedAtEnd = Self.parkedCount()
        pool.releaseAllAndDrain()
        Self.record(wait, extra: " readers=\(readers) parkedAtStart=\(parkedAtStart) parkedAtEnd=\(parkedAtEnd)")
    }
}

/// BoundedReads whose `work` blocks on `release`. Four take the pool slots; the
/// rest park in `slots.wait` until that deadline, each on a GCD worker.
private final class PoolLoad: @unchecked Sendable {
    let count: Int
    let release = DispatchSemaphore(value: 0)
    private var reads: [BoundedRead<Int>] = []
    private let lock = NSLock()
    private var released = false

    init(count: Int, hold: TimeInterval) {
        self.count = count
        let release = self.release
        let sink = DispatchQueue(label: "flake31.pool.sink")
        var made: [BoundedRead<Int>] = []
        made.reserveCapacity(count)
        for _ in 0..<count {
            let read = BoundedRead<Int>(timeout: hold, completionQueue: sink, work: {
                _ = release.wait(timeout: .now() + hold)
                return 0
            }, completion: { _ in })
            read.start()
            made.append(read)
        }
        reads = made
    }

    /// Parked-count high-water once it stops climbing, or the count at `timeout`.
    func waitUntilSettled(timeout: TimeInterval) -> Int {
        let end = Date().addingTimeInterval(timeout)
        var last = -1
        var stableSince = Date()
        var seen = 0
        while Date() < end {
            let n = Flake31StressTests.parkedCount()
            seen = n
            if n >= count - 4 { return n }
            if n == last {
                if n > 0, Date().timeIntervalSince(stableSince) >= 0.5 { return n }
            } else {
                last = n
                stableSince = Date()
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return seen
    }

    func releaseAllAndDrain() {
        lock.lock()
        if released { lock.unlock(); return }
        released = true
        lock.unlock()
        for r in reads { r.cancel() }
        for _ in 0..<count { release.signal() }
        let end = Date().addingTimeInterval(8)
        while Date() < end, Flake31StressTests.parkedCount() > 0 {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
}
