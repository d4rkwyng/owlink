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
}
