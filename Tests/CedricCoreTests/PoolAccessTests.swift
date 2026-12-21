import Foundation
import Testing
@testable import CedricCore

/// flake-32: the pool access gate and its wiring. Order is forced by the gate's own state (who holds it,
/// who waits), never by a sleep.
@Suite(.serialized) struct PoolAccessTests {
    actor Log {
        var events: [String] = []
        func add(_ e: String) { events.append(e) }
    }

    /// Waits (async, bounded 30 s: a failure, not a hang) until `cond` holds.
    static func until(_ what: String, _ cond: () async -> Bool) async {
        let end = Date().addingTimeInterval(30)
        while !(await cond()) {
            if Date() > end { Issue.record("timed out waiting for: \(what)"); return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    @Test func anExclusiveHolderKeepsEveryUserOutUntilItLetsGo_FIX() async {
        let gate = PoolAccessGate()
        let log = Log()
        try? await gate.acquire(exclusive: true)
        // Queue the shared user first, then the exclusive one, so FIFO order is fixed.
        let user = Task { try await gate.with(exclusive: false) { await log.add("shared ran") } }
        await Self.until("the shared user queued behind the exclusive holder") { await gate.waiting == 1 }
        let counter = Task { try await gate.with(exclusive: true) { await log.add("exclusive ran") } }
        await Self.until("both queued behind the exclusive holder") { await gate.waiting == 2 }
        let events = await log.events
        #expect(events.isEmpty, "a user ran while the pool was held exclusively: \(events)")
        await gate.release(exclusive: true)
        _ = try? await user.value; _ = try? await counter.value
        let after = await log.events
        #expect(after == ["shared ran", "exclusive ran"], "FIFO after release: \(after)")
        let h = await gate.holders
        let waiting = await gate.waiting
        #expect(h.shared == 0 && !h.exclusive && waiting == 0)
    }

    @Test func sharedUsersRunTogetherAndKeepAnExclusiveHolderWaiting_FIX() async {
        let gate = PoolAccessGate()
        let log = Log()
        try? await gate.acquire(exclusive: false)
        try? await gate.acquire(exclusive: false)
        #expect(await gate.holders.shared == 2, "two ordinary users share the pool")
        let exclusive = Task { try await gate.with(exclusive: true) { await log.add("exclusive ran") } }
        await Self.until("the exclusive holder is queued") { await gate.waiting == 1 }
        // A later ordinary user does not overtake the queued exclusive holder (no starvation of the stress test).
        let late = Task { try await gate.with(exclusive: false) { await log.add("late shared ran") } }
        await Self.until("the late user is queued behind it") { await gate.waiting == 2 }
        #expect(await log.events.isEmpty)
        await gate.release(exclusive: false)
        #expect(await log.events.isEmpty, "one shared user left: the exclusive holder still waits")
        await gate.release(exclusive: false)
        _ = try? await exclusive.value; _ = try? await late.value
        #expect(await log.events == ["exclusive ran", "late shared ran"])
    }

    @Test func aThrowingBodyStillReleasesThePool() async {
        struct Boom: Error {}
        let gate = PoolAccessGate()
        do { try await gate.with(exclusive: true) { throw Boom() } as Void } catch { #expect(error is Boom) }
        let h = await gate.holders
        #expect(!h.exclusive && h.shared == 0)
    }

    /// A body that fails gives the pool back: the next user is not stuck behind a dead holder.
    @Test func aBodyThatThrowsWhileHoldingThePoolReleasesItForTheNextUser_FIX() async throws {
        struct Boom: Error {}
        let gate = PoolAccessGate()
        let first = Task { try await gate.with(exclusive: true) { throw Boom() } as Void }
        _ = await first.result
        try await gate.with(exclusive: true) {}   // would wait forever if the failed holder had kept it
        #expect(await gate.holders == (0, false))
    }

    /// A task cancelled while it WAITS for the pool leaves the queue, never runs its body, and does not hold the pool.
    @Test func aTaskCancelledWhileWaitingLeavesTheQueueAndNeverHolds_FIX() async throws {
        let gate = PoolAccessGate()
        let log = Log()
        try await gate.acquire(exclusive: true)
        let waiter = Task { try await gate.with(exclusive: true) { await log.add("cancelled waiter ran") } }
        let behind = Task { try await gate.with(exclusive: false) { await log.add("shared behind ran") } }
        await Self.until("both queued") { await gate.waiting == 2 }
        waiter.cancel()
        await Self.until("the cancelled waiter left the queue") { await gate.waiting == 1 }
        #expect(await log.events.isEmpty)
        switch await waiter.result {
        case .success: Issue.record("a cancelled waiter ran its body")
        case .failure(let e): #expect(e is CancellationError, "\(e)")
        }
        await gate.release(exclusive: true)
        try await behind.value
        let events = await log.events
        #expect(events == ["shared behind ran"], "\(events)")
        let holders = await gate.holders
        let waiting = await gate.waiting
        #expect(holders == (0, false) && waiting == 0)
    }

    /// A task that is already cancelled never takes the pool at all.
    @Test func aTaskCancelledBeforeItAsksNeverTakesThePool_FIX() async {
        let gate = PoolAccessGate()
        let t = Task {
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
            try await gate.with(exclusive: true) {}
        }
        t.cancel()
        _ = await t.result
        let holders = await gate.holders
        let waiting = await gate.waiting
        #expect(holders == (0, false) && waiting == 0)
    }

    /// A task cancelled while it HOLDS the pool gives it back when its body ends.
    @Test func aTaskCancelledWhileHoldingReleasesWhenItsBodyEnds_FIX() async throws {
        let gate = PoolAccessGate()
        let inside = Log()
        let holder = Task { try await gate.with(exclusive: true) {
            await inside.add("in")
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
        } }
        await Self.until("the holder is inside") { await inside.events == ["in"] }
        #expect(await gate.holders == (0, true))
        let next = Task { try await gate.with(exclusive: false) {} }
        await Self.until("the next user waits") { await gate.waiting == 1 }
        holder.cancel()
        try await holder.value
        try await next.value
        let holders = await gate.holders
        let waiting = await gate.waiting
        #expect(holders == (0, false) && waiting == 0)
    }

    #if os(macOS)
    /// The class, not one assertion: a suite that touches `BoundedReadPool` or starts a `BoundedRead`
    /// must carry a pool trait, or it can overlap the 600-read stress test (or be counted by it).
    @Test func everyTestFileThatUsesTheReadPoolDeclaresItsPoolAccess_FIX() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var users = 0
        var missing: [String] = []
        for f in files where f.lastPathComponent != "PoolAccess.swift" && f.lastPathComponent != "PoolAccessTests.swift" {
            let text = try String(contentsOf: f, encoding: .utf8)
            let code = String(decoding: PoolBlockingLintTests.mask(text), as: UTF8.self)
            guard code.contains("BoundedRead") else { continue }
            users += 1
            if !text.contains(".poolExclusive") && !text.contains(".poolShared") { missing.append(f.lastPathComponent) }
        }
        #expect(users >= 3, "found only \(users) files that use the pool: the scan is broken")
        #expect(missing.isEmpty, "uses BoundedRead/BoundedReadPool without .poolExclusive or .poolShared: \(missing)")
    }
    #endif
}
