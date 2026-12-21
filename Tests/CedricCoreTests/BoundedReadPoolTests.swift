import Foundation
import Testing
@testable import CedricCore

/// core-pool-01: a read that hangs (a stalled network volume, a dead FUSE
/// mount) must not consume the shared global pool, and a read that waits for a
/// free slot must not start after its wait was abandoned. BoundedRead runs its
/// work on its own bounded pool (4 slots). Every blocked wait here has a ~10 s
/// timeout and every blocker is released in teardown, so a deadlock fails
/// instead of hanging.
@Suite(.serialized, .offPool, .poolExclusive) struct BoundedReadPoolTests {
    static let slots = 4

    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var v: T
        init(_ v: T) { self.v = v }
        var value: T { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
    }

    /// Four reads that block until `release` is signalled (or 10 s pass).
    /// Condition-variable gate so userInitiated worker threads do not wait on a
    /// DispatchSemaphore signalled by a default-QoS test thread (which triggers iOS
    /// Thread Performance Checker priority-inversion symbolication stalls on CI).
    final class Gate: @unchecked Sendable {
        private let cond = NSCondition()
        private var open = false
        func wait(timeout: TimeInterval) {
            let deadline = Date(timeIntervalSinceNow: timeout)
            cond.lock()
            while !open && cond.wait(until: deadline) {}
            cond.unlock()
        }
        func signal() {
            cond.lock()
            open = true
            cond.broadcast()
            cond.unlock()
        }
    }

    final class Blockers: @unchecked Sendable {
        let release = Gate()
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        private var reads: [BoundedRead<Data>] = []
        private var drained = false

        init() {
            for i in 0..<BoundedReadPoolTests.slots {
                let r = BoundedRead<Data>(timeout: 30, completionQueue: DispatchQueue(label: "pool-blocker-\(i)"),
                                          work: { [self] in
                    started.signal()
                    release.wait(timeout: 10)
                    finished.signal()
                    return Data()
                }, completion: { _ in })
                reads.append(r)
                r.start()
            }
        }

        /// Teardown: let every blocked read go, cancel waits, and drain workers so the next test starts clean.
        func releaseAll() {
            release.signal()
            for r in reads { r.cancel() }
            if !drained {
                drained = true
                for _ in 0..<BoundedReadPoolTests.slots { _ = finished.wait(timeout: .now() + 10) }
            }
        }

        func waitAllStarted() -> Bool {
            var all = true
            for i in 0..<BoundedReadPoolTests.slots {
                all = Waits.signal(started, "blocked read \(i) started") && all
            }
            return all
        }

        func waitAllFinished() -> Bool {
            drained = true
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

    /// FIX583, always on and cheap: the compare's `read` runs on its own thread, so it is neither a shared GCD worker
    /// (starvable by other work, flake-25 / flake-31) nor a `BoundedReadPool` worker (held by hung reads).
    @Test func prepareInBackgroundRunsItsReadOnItsOwnThread_FIX583() throws {
        let name = Box("none")
        let done = DispatchSemaphore(value: 0)
        FileCompare.prepareInBackground(leftText: "a", read: {
            name.value = Thread.current.name ?? "nil"
            return DecodedText(text: "b", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
        }, completionQueue: DispatchQueue(label: "pool-thread-name")) { _ in done.signal() }
        Waits.signal(done, "the compare completed")
        #expect(name.value == "owlink.compare.work", "the read ran on thread \(name.value)")
    }

    /// FIX583 / flake-31 remainder: `FileCompare.prepareInBackground` must need neither a thread from the shared
    /// global pool nor a free `BoundedReadPool` worker. Every global userInitiated thread is parked (as many blockers
    /// as `Flake31StressTests` uses, default 600, above this host's kern.wq_max_threads of 512) and all four read
    /// workers are held by blocked reads. On the old code (`DispatchQueue.global(...).async`) the compare queues behind
    /// the blockers and its read never runs; a compare that shared `BoundedReadPool` would wait for a read worker.
    /// The signal is the compare's own `read` (it runs on the compare worker, no GCD hop); the completion, which hops
    /// to a queue, is checked only after the pools are released, and no `#expect` runs while they are saturated.
    ///
    /// Opt-in (`FLAKE31_SATURATE=1`): parking 600 threads on the process-wide global pool for a second or more starves
    /// every other suite running in parallel, so the default run uses `prepareInBackgroundRunsItsReadOnItsOwnThread_FIX583`
    /// for the same property. The RED/GREEN evidence runs set the variable.
    @Test(.offPool, .enabled(if: ProcessInfo.processInfo.environment["FLAKE31_SATURATE"] == "1"))
    func prepareInBackgroundRunsWhileTheGlobalAndReadPoolsAreSaturated_FIX583() throws {
        let release = DispatchSemaphore(value: 0)
        let blockers = Int(ProcessInfo.processInfo.environment["FLAKE31_READERS"] ?? "") ?? 600
        let reads = Blockers()
        defer { reads.releaseAll(); for _ in 0..<blockers { release.signal() } }
        let readsStarted = reads.waitAllStarted()
        for _ in 0..<blockers {
            DispatchQueue.global(qos: .userInitiated).async { _ = release.wait(timeout: .now() + 10) }
        }
        // Harness precondition: the global pool really is saturated (a probe block does not get a thread).
        let probe = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { probe.signal() }
        let probeStarved = probe.wait(timeout: .now() + 1) == .timedOut
        let readRan = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let result = Box("none")
        FileCompare.prepareInBackground(leftText: "a\nb\n", read: {
            readRan.signal()
            return DecodedText(text: "a\nB\n", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
        }, completionQueue: DispatchQueue(label: "pool-compare")) { o in
            if case .ready = o { result.value = "ready" } else { result.value = "other" }
            done.signal()
        }
        let ranWhileSaturated = readRan.wait(timeout: .now() + 3) == .success
        // Release everything before any expectation is recorded.
        reads.releaseAll()
        for _ in 0..<blockers { release.signal() }
        #expect(readsStarted)
        #expect(probeStarved, "harness: the global pool was not saturated")
        #expect(ranWhileSaturated, "prepareInBackground's read never ran while the global and read pools were saturated")
        Waits.signal(done, "the compare completed after the pools were released")
        #expect(result.value == "ready", "\(result.value)")
    }

    /// FIX583: compares are not capped. Four compares hung in their own `read` (a dead mount; cancel cannot unblock a
    /// running read) must not stop a fifth from completing. The hung reads are released at the end (10 s backstop),
    /// and no `#expect` runs before they are.
    @Test func aFifthCompareCompletesWhileFourAreHungInTheirRead_FIX583() throws {
        let release = DispatchSemaphore(value: 0)
        let hung = 4
        let hungStarted = DispatchSemaphore(value: 0)
        defer { for _ in 0..<hung { release.signal() } }
        for i in 0..<hung {
            FileCompare.prepareInBackground(leftText: "a", read: {
                hungStarted.signal()
                _ = release.wait(timeout: .now() + 10)
                return DecodedText(text: "b", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
            }, completionQueue: DispatchQueue(label: "pool-hung-\(i)")) { _ in }
        }
        var allHung = true
        for _ in 0..<hung { allHung = (hungStarted.wait(timeout: .now() + 10) == .success) && allHung }
        let fifthRan = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let result = Box("none")
        FileCompare.prepareInBackground(leftText: "a\nb\n", read: {
            fifthRan.signal()
            return DecodedText(text: "a\nB\n", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
        }, completionQueue: DispatchQueue(label: "pool-fifth")) { o in
            if case .ready = o { result.value = "ready" } else { result.value = "other" }
            done.signal()
        }
        // The signal is the fifth compare's own `read` (no GCD hop); the completion is checked after the release.
        let ran = fifthRan.wait(timeout: .now() + 5) == .success
        for _ in 0..<hung { release.signal() }
        #expect(allHung, "the four hung compares did not all reach their read")
        #expect(ran, "a fifth compare's read never ran while four were hung")
        Waits.signal(done, "the fifth compare completed after the hung ones were released")
        #expect(result.value == "ready", "\(result.value)")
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

    /// flake-31 review: a read cancelled before start() does nothing and is not kept alive by the
    /// timer or the queued job.
    @Test func cancelBeforeStartRunsNothingAndLeaksNothing_FIX31() throws {
        let ran = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let outcome = Box("none")
        weak var weakRead: BoundedRead<Int>?
        do {
            let read = BoundedRead<Int>(timeout: 30, completionQueue: DispatchQueue(label: "pool-cancel-first"),
                                        work: { ran.signal(); return 1 },
                                        completion: { o in if case .cancelled = o { outcome.value = "cancelled" }; done.signal() })
            weakRead = read
            read.cancel()
            read.start()
        }
        Waits.signal(done, "the cancelled read completed")
        #expect(outcome.value == "cancelled")
        #expect(ran.wait(timeout: .now() + 0.3) == .timedOut, "a cancelled read ran its work")
        Waits.poll("the cancelled read was released", timeout: 3, observed: { "alive=\(weakRead != nil)" }) { weakRead == nil }
        #expect(weakRead == nil, "a read cancelled before start is still retained")
    }

    #if DEBUG
    /// Live threads in this process named like a BoundedRead worker (mach task_threads plus the pthread name),
    /// independent of the pool's own counter and unaffected by threads other suites create in parallel.
    static func workerThreadCount() -> Int {
        var list: thread_act_array_t?
        var n: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &n) == KERN_SUCCESS, let list else { return -1 }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(n) * MemoryLayout<thread_t>.size)) }
        var count = 0
        for i in 0..<Int(n) {
            guard let pt = pthread_from_mach_thread_np(list[i]) else { continue }
            var name = [CChar](repeating: 0, count: 64)
            if pthread_getname_np(pt, &name, 64) == 0, String(cString: name) == "owlink.boundedread.work" { count += 1 }
        }
        return count
    }

    /// flake-31: 50 concurrent hung reads never hold more than the pool's bound in live
    /// threads, and the queued ones hold none. Checked by the pool's own counter and by counting
    /// live threads with the worker name in the process.
    @Test func fiftyHungReadsNeverExceedTheThreadBound_FIX31() throws {
        let release = Gate()
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let sink = DispatchQueue(label: "pool-fifty")
        var reads: [BoundedRead<Int>] = []
        for _ in 0..<50 {
            reads.append(BoundedRead<Int>(timeout: 30, completionQueue: sink, work: {
                started.signal()
                release.wait(timeout: 20)
                finished.signal()
                return 0
            }, completion: { _ in }))
        }
        defer {
            for r in reads { r.cancel() }
            release.signal()
            for _ in 0..<Self.slots { _ = finished.wait(timeout: .now() + 10) }
            Waits.poll("pool drained after fiftyHungReads", timeout: 5) {
                BoundedReadPool.liveWorkers == 0 && BoundedReadPool.parked.count == 0
            }
        }
        for r in reads { r.start() }
        for i in 0..<Self.slots { Waits.signal(started, "hung read \(i) started") }
        // The other 46 must stay queued, running nothing and holding no thread.
        Thread.sleep(forTimeInterval: 0.5)
        #expect(started.wait(timeout: .now()) == .timedOut, "a fifth read started while four were hung")
        #expect(BoundedReadPool.liveWorkers <= Self.slots, "liveWorkers=\(BoundedReadPool.liveWorkers)")
        #expect(BoundedReadPool.parked.count == 46, "queued=\(BoundedReadPool.parked.count)")
        let named = Self.workerThreadCount()
        #expect(named >= 1 && named <= Self.slots, "threads named owlink.boundedread.work: \(named) for 50 hung reads")
    }

    /// flake-31: when the hung reads' timeouts fire, the queued ones leave the queue and never start;
    /// the four hung workers stay (a blocking call cannot be interrupted) but nothing is replaced.
    @Test func timedOutHungReadsLeaveNoQueueAndNoExtraThreads_FIX31() throws {
        let release = Gate()
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let sink = DispatchQueue(label: "pool-fifty-timeout")
        var reads: [BoundedRead<Int>] = []
        for _ in 0..<50 {
            reads.append(BoundedRead<Int>(timeout: 2.5, completionQueue: sink, work: {
                started.signal()
                release.wait(timeout: 10)
                finished.signal()
                return 0
            }, completion: { _ in }))
        }
        defer {
            for r in reads { r.cancel() }
            release.signal()
            for _ in 0..<Self.slots { _ = finished.wait(timeout: .now() + 10) }
            Waits.poll("pool drained after timedOutHungReads", timeout: 5) {
                BoundedReadPool.liveWorkers == 0 && BoundedReadPool.parked.count == 0
            }
        }
        for r in reads { r.start() }
        for i in 0..<Self.slots { Waits.signal(started, "hung read \(i) started") }
        Waits.poll("the queued reads left the queue at their timeout", timeout: 10,
                   observed: { "queued=\(BoundedReadPool.parked.count)" }) { BoundedReadPool.parked.count == 0 }
        #expect(BoundedReadPool.parked.count == 0)
        #expect(BoundedReadPool.liveWorkers <= Self.slots, "liveWorkers=\(BoundedReadPool.liveWorkers)")
        release.signal()
        Thread.sleep(forTimeInterval: 0.5)
        #expect(started.wait(timeout: .now()) == .timedOut, "an expired queued read ran its work")
    }
    #endif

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
