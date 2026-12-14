import Foundation
import Testing
@testable import CedricCore

/// core-pool-01: a read that hangs (a stalled network volume, a dead FUSE
/// mount) must not consume the shared global pool, and a read that waits for a
/// free slot must not start after its wait was abandoned. BoundedRead runs its
/// work on its own bounded pool (4 slots). Every blocked wait here has a ~10 s
/// timeout and every blocker is released in teardown, so a deadlock fails
/// instead of hanging.
@Suite(.serialized) struct BoundedReadPoolTests {
    static let slots = 4

    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var v: T
        init(_ v: T) { self.v = v }
        var value: T { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
    }

    /// Four reads that block until `release` is signalled (or 10 s pass).
    final class Blockers: @unchecked Sendable {
        let release = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        private var reads: [BoundedRead<Data>] = []

        init() {
            for i in 0..<BoundedReadPoolTests.slots {
                let r = BoundedRead<Data>(timeout: 30, completionQueue: DispatchQueue(label: "pool-blocker-\(i)"),
                                          work: { [self] in
                    started.signal()
                    _ = release.wait(timeout: .now() + 10)
                    finished.signal()
                    return Data()
                }, completion: { _ in })
                reads.append(r)
                r.start()
            }
        }

        /// Teardown: let every blocked read go and drop the waits.
        func releaseAll() {
            for _ in 0..<(BoundedReadPoolTests.slots * 2) { release.signal() }
            for r in reads { r.cancel() }
        }

        func waitAllStarted() -> Bool {
            var all = true
            for i in 0..<BoundedReadPoolTests.slots {
                all = Waits.signal(started, "blocked read \(i) started") && all
            }
            return all
        }

        func waitAllFinished() -> Bool {
            var all = true
            for i in 0..<BoundedReadPoolTests.slots {
                all = Waits.signal(finished, "blocked read \(i) released") && all
            }
            return all
        }
    }

    /// (1) With every read slot held by a blocked read, unrelated work on the
    /// global queue still runs.
    @Test func blockedReadsDoNotStarveTheGlobalPool_GUARD() throws {
        let blockers = Blockers()
        defer { blockers.releaseAll() }
        #expect(blockers.waitAllStarted())
        let ran = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { ran.signal() }
        Waits.signal(ran, "unrelated global-queue block ran while 4 reads were blocked")
    }

    /// (2) A read queued behind four blocked reads whose timeout fires first
    /// never calls its work.
    @Test func expiredQueuedReadNeverRuns_FIX() throws {
        let blockers = Blockers()
        defer { blockers.releaseAll() }
        #expect(blockers.waitAllStarted())
        let calls = Box(0)
        let outcome = Box("none")
        let done = DispatchSemaphore(value: 0)
        BoundedRead<Data>(timeout: 0.3, completionQueue: DispatchQueue(label: "pool-queued"),
                          work: { calls.value += 1; return Data("late".utf8) },
                          completion: { o in
            switch o { case .value: outcome.value = "value"; case .failed: outcome.value = "failed"
                       case .timedOut: outcome.value = "timedOut"; case .cancelled: outcome.value = "cancelled" }
            done.signal()
        }).start()
        Waits.signal(done, "the queued read's wait ended", observed: { "outcome=\(outcome.value) calls=\(calls.value)" })
        #expect(outcome.value == "timedOut", "\(outcome.value)")
        // Free the slots; the expired read must be skipped, not run.
        for _ in 0..<(Self.slots * 2) { blockers.release.signal() }
        #expect(blockers.waitAllFinished())
        Thread.sleep(forTimeInterval: 0.5)
        #expect(calls.value == 0, "work() was called \(calls.value) time(s) for a read that had already timed out")
    }

    /// (3) After the blockers release, a new read runs normally.
    @Test func newReadRunsAfterBlockersRelease_GUARD() throws {
        let blockers = Blockers()
        defer { blockers.releaseAll() }
        #expect(blockers.waitAllStarted())
        for _ in 0..<(Self.slots * 2) { blockers.release.signal() }
        #expect(blockers.waitAllFinished())
        let out = Box<Data?>(nil)
        let done = DispatchSemaphore(value: 0)
        BoundedRead<Data>(timeout: 5, completionQueue: DispatchQueue(label: "pool-after"),
                          work: { Data("ok".utf8) },
                          completion: { o in if case .value(let d) = o { out.value = d }; done.signal() }).start()
        Waits.signal(done, "a new read was delivered after the blockers released")
        #expect(out.value == Data("ok".utf8))
    }

    #if DEBUG
    /// (4) A read queued behind four hung reads gives up its slot wait at its
    /// own deadline: its queued block returns while the four are still
    /// blocked, so it does not park a thread for as long as they hang.
    /// Uses the `BoundedReadPool.parked` seam (queued reads in the slot wait).
    @Test func expiredQueuedReadLeavesTheSlotWait_FIX() throws {
        let blockers = Blockers()
        defer { blockers.releaseAll() }
        #expect(blockers.waitAllStarted())
        let done = DispatchSemaphore(value: 0)
        let outcome = Box("none")
        BoundedRead<Data>(timeout: 1.5, completionQueue: DispatchQueue(label: "pool-parked"),
                          work: { Data() },
                          completion: { o in if case .timedOut = o { outcome.value = "timedOut" }; done.signal() }).start()
        // The read is in the slot wait before its timeout fires.
        Waits.poll("the queued read entered the slot wait", timeout: 1,
                   observed: { "parked=\(BoundedReadPool.parked.count)" }) { BoundedReadPool.parked.count == 1 }
        #expect(BoundedReadPool.parked.count == 1, "parked=\(BoundedReadPool.parked.count)")
        Waits.signal(done, "the queued read timed out", observed: { "outcome=\(outcome.value)" })
        #expect(outcome.value == "timedOut")
        // Within 2 s, with the four still blocked (their own wait is 10 s).
        Waits.poll("the expired queued read left the slot wait", timeout: 2,
                   observed: { "parked=\(BoundedReadPool.parked.count)" }) { BoundedReadPool.parked.count == 0 }
        #expect(BoundedReadPool.parked.count == 0, "parked=\(BoundedReadPool.parked.count)")
        #expect(blockers.finished.wait(timeout: .now()) == .timedOut, "the blockers were released early; the check proved nothing")
    }
    #endif

    /// GUARD A: a read whose slot wait timed out never runs its work later,
    /// even when a slot frees up afterwards.
    @Test func timedOutQueuedReadNeverRunsWhenASlotFrees_GUARD() throws {
        let blockers = Blockers()
        defer { blockers.releaseAll() }
        #expect(blockers.waitAllStarted())
        let calls = Box(0)
        let timedOut = DispatchSemaphore(value: 0)
        BoundedRead<Data>(timeout: 0.3, completionQueue: DispatchQueue(label: "pool-ga"),
                          work: { calls.value += 1; return Data() },
                          completion: { _ in timedOut.signal() }).start()
        Waits.signal(timedOut, "the queued read timed out")
        // Free exactly one of the four slots.
        blockers.release.signal()
        Waits.signal(blockers.finished, "one blocked read was released")
        // A probe read takes the freed slot: the slot was usable and idle.
        let probed = DispatchSemaphore(value: 0)
        let probeOut = Box<Data?>(nil)
        BoundedRead<Data>(timeout: 5, completionQueue: DispatchQueue(label: "pool-ga-probe"),
                          work: { Data("p".utf8) },
                          completion: { o in if case .value(let d) = o { probeOut.value = d }; probed.signal() }).start()
        Waits.signal(probed, "the probe read ran in the freed slot")
        #expect(probeOut.value == Data("p".utf8))
        #expect(calls.value == 0, "work() ran \(calls.value) time(s) for a read whose slot wait had timed out")
    }

    /// GUARD B: one slot release per acquired slot on every path (work
    /// returning nil, a cancel after the slot was taken). After both, four
    /// reads that block must all hold a slot at the same time.
    @Test func everySlotIsReleasedOnEveryPath_GUARD() throws {
        // Path 1: work returns nil (.failed).
        let failedDone = DispatchSemaphore(value: 0)
        let failedOut = Box("none")
        BoundedRead<Data>(timeout: 5, completionQueue: DispatchQueue(label: "pool-gb-nil"),
                          work: { nil },
                          completion: { o in if case .failed = o { failedOut.value = "failed" }; failedDone.signal() }).start()
        Waits.signal(failedDone, "the nil read completed")
        #expect(failedOut.value == "failed")
        // Path 2: cancelled after the slot was acquired.
        let started = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let workEnded = DispatchSemaphore(value: 0)
        let cancelDone = DispatchSemaphore(value: 0)
        let cancelOut = Box("none")
        let r = BoundedRead<Data>(timeout: 30, completionQueue: DispatchQueue(label: "pool-gb-cancel"),
                                  work: { started.signal(); _ = gate.wait(timeout: .now() + 10); workEnded.signal(); return Data() },
                                  completion: { o in if case .cancelled = o { cancelOut.value = "cancelled" }; cancelDone.signal() })
        r.start()
        defer { gate.signal() }
        Waits.signal(started, "the read to cancel acquired a slot")
        r.cancel()
        Waits.signal(cancelDone, "the cancel was reported")
        #expect(cancelOut.value == "cancelled")
        gate.signal()
        Waits.signal(workEnded, "the cancelled read's work returned")
        // No slot leaked: four blocking reads all hold a slot at once.
        let blockers = Blockers()
        defer { blockers.releaseAll() }
        #expect(blockers.waitAllStarted(), "four reads did not all get a slot: a slot leaked")
    }
}
