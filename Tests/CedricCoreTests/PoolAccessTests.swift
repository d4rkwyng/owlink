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
        await gate.acquire(exclusive: true)
        let user = Task { await gate.with(exclusive: false) { await log.add("shared ran") } }
        let counter = Task { await gate.with(exclusive: true) { await log.add("exclusive ran") } }
        await Self.until("both queued behind the exclusive holder") { await gate.waiting == 2 }
        #expect(await log.events.isEmpty, "a user ran while the pool was held exclusively: \(await log.events)")
        await gate.release(exclusive: true)
        await user.value; await counter.value
        #expect(await log.events == ["shared ran", "exclusive ran"], "FIFO after release: \(await log.events)")
        let h = await gate.holders
        #expect(h.shared == 0 && !h.exclusive && await gate.waiting == 0)
    }

    @Test func sharedUsersRunTogetherAndKeepAnExclusiveHolderWaiting_FIX() async {
        let gate = PoolAccessGate()
        let log = Log()
        await gate.acquire(exclusive: false)
        await gate.acquire(exclusive: false)
        #expect(await gate.holders.shared == 2, "two ordinary users share the pool")
        let exclusive = Task { await gate.with(exclusive: true) { await log.add("exclusive ran") } }
        await Self.until("the exclusive holder is queued") { await gate.waiting == 1 }
        // A later ordinary user does not overtake the queued exclusive holder (no starvation of the stress test).
        let late = Task { await gate.with(exclusive: false) { await log.add("late shared ran") } }
        await Self.until("the late user is queued behind it") { await gate.waiting == 2 }
        #expect(await log.events.isEmpty)
        await gate.release(exclusive: false)
        #expect(await log.events.isEmpty, "one shared user left: the exclusive holder still waits")
        await gate.release(exclusive: false)
        await exclusive.value; await late.value
        #expect(await log.events == ["exclusive ran", "late shared ran"])
    }

    @Test func aThrowingBodyStillReleasesThePool() async {
        struct Boom: Error {}
        let gate = PoolAccessGate()
        _ = try? await gate.with(exclusive: true) { throw Boom() } as Void
        let h = await gate.holders
        #expect(!h.exclusive && h.shared == 0)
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
            guard text.contains("BoundedRead") else { continue }
            users += 1
            if !text.contains(".poolExclusive") && !text.contains(".poolShared") { missing.append(f.lastPathComponent) }
        }
        #expect(users >= 3, "found only \(users) files that use the pool: the scan is broken")
        #expect(missing.isEmpty, "uses BoundedRead/BoundedReadPool without .poolExclusive or .poolShared: \(missing)")
    }
    #endif
}
