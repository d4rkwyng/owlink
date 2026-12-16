import Foundation
import Testing

// flake-32. `BoundedReadPool` is one pool for the whole test process. `.serialized` only orders the tests
// of ONE suite, so `Flake31StressTests` (600 reads parked in the pool's queue) ran while
// `BoundedReadPoolTests` counted `BoundedReadPool.parked` (expected 1 then 0, saw 600 then 545), and
// while `MainThreadBlockingTests` started reads that queued behind the 600 (they waited their whole
// timeouts: CI run 49707316621). Every test that fills or inspects the pool takes it EXCLUSIVELY
// (`.poolExclusive`); every test that merely starts a `BoundedRead` takes it SHARED (`.poolShared`),
// so ordinary users run together but never while an exclusive holder has the pool full or is counting
// it. The wait for the pool is async: a test queued for it holds no thread, so the 3-thread
// cooperative pool of a CI runner is not used up by tests that are only waiting their turn.

/// Reader/writer lock with strict FIFO grants (a queued exclusive holder is not overtaken by later
/// shared ones, so the stress test cannot be starved by a stream of ordinary tests).
actor PoolAccessGate {
    static let shared = PoolAccessGate()

    private struct Waiter { let exclusive: Bool; let id: Int; let resume: CheckedContinuation<Void, Never> }
    private var sharedHolders = 0
    private var exclusiveHeld = false
    private var queue: [Waiter] = []
    private var nextID = 0

    /// Test seams: who holds the pool and who waits for it right now.
    var holders: (shared: Int, exclusive: Bool) { (sharedHolders, exclusiveHeld) }
    var waiting: Int { queue.count }

    private func canGrant(exclusive: Bool) -> Bool {
        exclusive ? (!exclusiveHeld && sharedHolders == 0) : !exclusiveHeld
    }

    func acquire(exclusive: Bool) async {
        if queue.isEmpty, canGrant(exclusive: exclusive) {
            if exclusive { exclusiveHeld = true } else { sharedHolders += 1 }
            return
        }
        nextID += 1
        let id = nextID
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.append(Waiter(exclusive: exclusive, id: id, resume: c))
        }
        // Granted by `release`, which already counted this holder.
    }

    func release(exclusive: Bool) {
        if exclusive { exclusiveHeld = false } else { sharedHolders -= 1 }
        while let head = queue.first, canGrant(exclusive: head.exclusive) {
            queue.removeFirst()
            if head.exclusive { exclusiveHeld = true } else { sharedHolders += 1 }
            head.resume.resume()
        }
    }

    func with<T: Sendable>(exclusive: Bool, _ body: @Sendable () async throws -> T) async rethrows -> T {
        await acquire(exclusive: exclusive)
        defer { release(exclusive: exclusive) }
        return try await body()
    }
}

/// Holds `PoolAccessGate` around each test it covers (on a suite: every test in it, each parameterized case).
struct PoolAccessTrait: TestTrait, SuiteTrait, TestScoping {
    let exclusive: Bool
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { try await function(); return }
        await PoolAccessGate.shared.acquire(exclusive: exclusive)
        do { try await function() } catch {
            await PoolAccessGate.shared.release(exclusive: exclusive)
            throw error
        }
        await PoolAccessGate.shared.release(exclusive: exclusive)
    }
}

extension Trait where Self == PoolAccessTrait {
    /// Fills or inspects `BoundedReadPool` (counts its queue or workers): alone in the process.
    static var poolExclusive: Self { .init(exclusive: true) }
    /// Starts a `BoundedRead`/`FileCompare` read and waits for it: may share the pool with other users, never with an exclusive holder.
    static var poolShared: Self { .init(exclusive: false) }
}
