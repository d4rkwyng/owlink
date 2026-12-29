import Foundation
import Testing
@testable import CedricCore

/// 0.6.5: the per-document file watch and its event coalescing.
@Suite struct ChangeCoalescerTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1000)

    @Test func singleEventFiresAfterTheQuietPeriod() {
        var c = ChangeCoalescer(debounce: 0.25, maxWait: 1.0)
        #expect(!c.isPending)
        #expect(c.event(at: t0) == t0.addingTimeInterval(0.25))
        #expect(c.isPending)
    }

    @Test func aBurstKeepsPushingTheFireTimeBack() {
        var c = ChangeCoalescer(debounce: 0.25, maxWait: 1.0)
        _ = c.event(at: t0)
        #expect(c.event(at: t0.addingTimeInterval(0.2)) == t0.addingTimeInterval(0.45))
        #expect(c.event(at: t0.addingTimeInterval(0.4)) == t0.addingTimeInterval(0.65))
    }

    @Test func aNeverQuietFileIsStillCheckedAtMaxWait() {
        var c = ChangeCoalescer(debounce: 0.25, maxWait: 1.0)
        var last = t0
        var at = t0
        for i in 0..<20 { at = t0.addingTimeInterval(Double(i) * 0.1); last = c.event(at: at) }
        #expect(last == t0.addingTimeInterval(1.0))
        // Past the cap: act now, never in the past of the burst's start + maxWait.
        #expect(c.event(at: t0.addingTimeInterval(1.5)) == t0.addingTimeInterval(1.0))
    }

    @Test func afterFiringTheNextBurstStartsFresh() {
        var c = ChangeCoalescer(debounce: 0.25, maxWait: 1.0)
        _ = c.event(at: t0)
        c.fired()
        #expect(!c.isPending)
        let later = t0.addingTimeInterval(5)
        #expect(c.event(at: later) == later.addingTimeInterval(0.25))
    }

    @Test func maxWaitNeverBelowDebounce() {
        var c = ChangeCoalescer(debounce: 0.5, maxWait: 0.1)
        #expect(c.event(at: t0) == t0.addingTimeInterval(0.5))
    }
}

@MainActor
@Suite(.serialized) struct FileChangeWatchTests {
    func tempFile(_ text: String = "a\n") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fcw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent("f.txt")
        try text.write(to: u, atomically: false, encoding: .utf8)
        return u
    }

    func wait(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// The open finishes off the main thread a moment after `init`.
    /// Waits up to 10 s (a loaded CI runner stalled this for 3 s); records an issue with what it saw if it never arms.
    func untilArmed(_ w: FileChangeWatch, timeout: TimeInterval = 10) async {
        let end = Date().addingTimeInterval(timeout)
        while !w.isArmed && Date() < end { await wait(0.01) }
        if !w.isArmed {
            Issue.record("untilArmed timed out after \(Int(timeout)) s: isArmed=\(w.isArmed) openDescriptors=\(FileChangeWatch.openDescriptors) liveWatches=\(FileChangeWatch.liveWatches) pendingCloses=\(FileChangeWatch.pendingCloses)")
        }
    }

    func append(_ u: URL, _ s: String) throws {
        let h = try FileHandle(forWritingTo: u)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(s.utf8))
    }

    @Test func anAppendFiresOnceDebounced() async throws {
        let u = try tempFile()
        var fired = 0
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        defer { w.stop() }
        await untilArmed(w)
        for _ in 0..<5 { try append(u, "x\n") }
        #expect(await until { fired >= 1 })
        await wait(0.3)   // settle: a second callback for the same burst would land here
        #expect(fired == 1)
    }

    @Test func anAtomicReplaceFiresAndKeepsWatchingThePath() async throws {
        let u = try tempFile()
        var fired = 0
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        defer { w.stop() }
        await untilArmed(w)
        let tmp = u.deletingLastPathComponent().appendingPathComponent("f.tmp")
        try "new\n".write(to: tmp, atomically: false, encoding: .utf8)
        _ = rename(tmp.path, u.path)
        #expect(await until { fired >= 1 })
        #expect(await until { w.isArmed })
        // The new inode is watched: a plain append afterwards fires again.
        let before = fired
        try append(u, "more\n")
        #expect(await until { fired > before })
    }

    /// Polls (on the main actor, so the watch's timers run) until `condition` holds or `timeout` passes.
    /// Wall-clock sleeps proved too tight on a loaded runner (flake-02): the re-arm backs off to 2 s
    /// while the file is missing, so how soon a re-created file is noticed depends on when it came back.
    /// Only for conditions that guard completion (never a negative check). On timeout it records an issue with the
    /// global counters, unless `record` is false (the caller reports it itself).
    func until(_ timeout: TimeInterval = 10, record: Bool = true, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { await wait(0.01) }
        let ok = condition()
        if !ok && record {
            Issue.record("until timed out after \(Int(timeout)) s: openDescriptors=\(FileChangeWatch.openDescriptors) liveWatches=\(FileChangeWatch.liveWatches) pendingCloses=\(FileChangeWatch.pendingCloses)")
        }
        return ok
    }

    /// Waits (at most 10 s) until every cancelled source's cancel handler has run, so the global counters
    /// are settled. A watch stopped by an earlier test (or earlier in this one) closes its descriptor on a
    /// later main-queue turn; a baseline sampled before that lowers `openDescriptors` by one (flake seen on CI).
    /// Records an issue and returns false if a close never lands; callers stop then.
    func quiesce(timeout: TimeInterval = 10) async -> Bool {
        // QUIESCE-BODY
        if await until(timeout, record: false, { FileChangeWatch.pendingCloses == 0 }) { return true }
        Issue.record("quiesce: \(FileChangeWatch.pendingCloses) close(s) never landed within \(Int(timeout)) s")
        return false
    }

    /// Guard: a close that never lands is reported (not waited on forever, not ignored).
    @Test func quiesceFailsWhenACloseNeverLands() async {
        FileChangeWatch.adjustPendingClosesForTesting(1)   // no source: nothing real is held
        var result = true
        await withKnownIssue { result = await quiesce(timeout: 0.3) }
        FileChangeWatch.adjustPendingClosesForTesting(-1)
        #expect(!result)
        #expect(FileChangeWatch.pendingCloses == 0)
    }

    @Test func aDeletedFileFiresThenFiresAgainWhenItComesBack() async throws {
        let u = try tempFile()
        var fired = 0
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        defer { w.stop() }
        await untilArmed(w)
        try FileManager.default.removeItem(at: u)
        #expect(await until { fired >= 1 && !w.isArmed })
        await wait(0.3)   // settle: a duplicate callback would land here
        #expect(fired == 1)
        let afterDelete = fired
        try "back\n".write(to: u, atomically: false, encoding: .utf8)
        // Re-armed (the retry may be up to 2 s away) and the callback ran for the new file.
        #expect(await until { w.isArmed && fired > afterDelete })
    }

    /// The re-arm retry backs off while the file is missing (0.1 s, 0.2 s, ... capped at 2 s); a file that
    /// comes back late, inside a long gap, is still picked up within the cap (this failed on CI when the
    /// first wait overshot, because the test only waited 1 s).
    @Test func aFileThatComesBackLateIsStillRearmed() async throws {
        let u = try tempFile()
        var fired = 0
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        defer { w.stop() }
        await untilArmed(w)
        try FileManager.default.removeItem(at: u)
        #expect(await until { fired >= 1 })
        await wait(2.5)   // the backoff is at its longest gaps by now
        #expect(!w.isArmed)
        let afterDelete = fired
        try "back\n".write(to: u, atomically: false, encoding: .utf8)
        #expect(await until { w.isArmed && fired > afterDelete })
    }

    /// Every 2 s for the first minute, then every 15: it was every 2 s for as long as the tab was open.
    @Test func aFileGoneForGoodIsLookedAtLessAndLess() {
        var delay = 0.1, at = 0.0, looks: [Double] = []
        while at < 3_600 {
            delay = FileChangeWatch.nextRearmDelay(after: delay, missingFor: at)
            at += delay
            looks.append(at)
        }
        #expect(zip(looks, looks.dropFirst()).allSatisfy { $1 - $0 <= ($0 < 60 ? 2 : 15) + 0.001 })
        #expect(looks.filter { $0 <= 60 }.count >= 30)
        #expect(looks.count < 300, "an hour took \(looks.count) looks")
    }

    @Test func retargetWatchesTheNewPathOnly() async throws {
        let a = try tempFile(), b = try tempFile()
        var fired = 0
        let w = FileChangeWatch(url: a, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        defer { w.stop() }
        await untilArmed(w)
        w.retarget(b)
        await untilArmed(w)
        try append(a, "x\n")
        await wait(0.8)   // negative: longer than debounce 0.1 + maxWait 0.5, so a stray fire would have landed
        #expect(fired == 0)
        try append(b, "x\n")
        #expect(await until { fired >= 1 })
        await wait(0.3)   // settle: exactly once
        #expect(fired == 1)
    }

    @Test func stopClosesTheDescriptorAndSilencesTheWatch() async throws {
        let u = try tempFile()
        guard await quiesce() else { return }
        let openBefore = FileChangeWatch.openDescriptors, liveBefore = FileChangeWatch.liveWatches
        var fired = 0
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        await untilArmed(w)
        #expect(await until { FileChangeWatch.openDescriptors == openBefore + 1 && FileChangeWatch.liveWatches == liveBefore + 1 })
        try append(u, "x\n")
        w.stop()
        await wait(0.8)   // negative: longer than debounce 0.1 + maxWait 0.5, so a stray fire would have landed
        #expect(fired == 0)
        #expect(await until { FileChangeWatch.openDescriptors == openBefore && FileChangeWatch.liveWatches == liveBefore })
        w.stop()   // twice is harmless
        #expect(FileChangeWatch.liveWatches == liveBefore)
    }

    /// The race itself, made deterministic: a watch stopped just before the baseline is read has not
    /// closed its descriptor yet (the cancel handler needs a main-queue turn). Without `quiesce()` the
    /// baseline is one too high and the count after arming a new watch is off by one.
    @Test func aBaselineTakenRightAfterAStopWaitsForTheCloseToLand() async throws {
        let u = try tempFile()
        let early = FileChangeWatch(url: u) {}
        await untilArmed(early)
        early.stop()
        guard await quiesce() else { return }
        let openBefore = FileChangeWatch.openDescriptors, liveBefore = FileChangeWatch.liveWatches
        let w = FileChangeWatch(url: u) {}
        defer { w.stop() }
        await untilArmed(w)
        #expect(await until { FileChangeWatch.openDescriptors == openBefore + 1 && FileChangeWatch.liveWatches == liveBefore + 1 })
    }

    @Test func twentyWatchesOpenedAndStoppedLeaveNoDescriptors() async throws {
        let u = try tempFile()
        guard await quiesce() else { return }
        let openBefore = FileChangeWatch.openDescriptors
        var ws: [FileChangeWatch] = []
        for _ in 0..<20 { ws.append(FileChangeWatch(url: u) {}) }
        for w in ws { await untilArmed(w) }
        #expect(await until { FileChangeWatch.openDescriptors == openBefore + 20 })
        ws.forEach { $0.stop() }
        #expect(await until { FileChangeWatch.openDescriptors == openBefore })
    }

    @Test func aPipeInTheFilesPlaceIsNotOpenedOrWatched() async throws {
        let u = try tempFile()
        try FileManager.default.removeItem(at: u)
        #expect(mkfifo(u.path, 0o644) == 0)
        var fired = 0
        // Would block forever on an open that waits for a writer.
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        defer { w.stop() }
        await wait(0.8)   // negative: ample time for the off-main open to have returned (and, wrongly, armed)
        #expect(!w.isArmed)
        // Replaced by a regular file: watched from then on.
        try FileManager.default.removeItem(at: u)
        try "file\n".write(to: u, atomically: false, encoding: .utf8)
        #expect(await until { w.isArmed })   // the re-arm retry may be up to 2 s away
    }

    /// The open runs off the main thread: `init` returns before it is armed.
    @Test func theOpenHappensOffTheMainThreadAndArmsAfterInit() async throws {
        let u = try tempFile()
        let w = FileChangeWatch(url: u) {}
        defer { w.stop() }
        #expect(!w.isArmed)   // nothing has run on main since init: the open is not done inline
        await untilArmed(w)
        #expect(w.isArmed)
    }

    @Test func stoppedBeforeTheOpenReturnsLeavesNoDescriptor() async throws {
        let u = try tempFile()
        guard await quiesce() else { return }
        let openBefore = FileChangeWatch.openDescriptors
        for _ in 0..<20 { FileChangeWatch(url: u) {}.stop() }
        await wait(0.5)   // settle: lets any in-flight open return so a leaked descriptor would show
        #expect(await until { FileChangeWatch.openDescriptors == openBefore })
    }

    @Test func retargetedBeforeTheOpenReturnsWatchesOnlyTheNewPath() async throws {
        let a = try tempFile(), b = try tempFile()
        guard await quiesce() else { return }
        let openBefore = FileChangeWatch.openDescriptors
        var fired = 0
        let w = FileChangeWatch(url: a, debounce: 0.1, maxWait: 0.5) { fired += 1 }
        defer { w.stop() }
        w.retarget(b)   // the open of `a` is still in flight
        await untilArmed(w)
        #expect(await until { FileChangeWatch.openDescriptors == openBefore + 1 })   // `a`'s descriptor was closed
        try append(a, "x\n")
        await wait(0.8)   // negative: longer than debounce 0.1 + maxWait 0.5, so a stray fire would have landed
        #expect(fired == 0)
        try append(b, "x\n")
        #expect(await until { fired >= 1 })
        await wait(0.3)   // settle: exactly once
        #expect(fired == 1)
    }

    /// A write that lands after init but before the off-main open completes
    /// is reported once arming finishes (the open is held on a suspended queue).
    @Test func aWriteBeforeArmingCompletesIsReportedOnceArmed() async throws {
        let u = try tempFile()
        let known = DiskStamp.of(u)
        let q = DispatchQueue(label: "test.hold")
        q.suspend()
        var fired = 0
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5, openQueue: q, knownStamp: { known }) { fired += 1 }
        defer { w.stop() }
        try append(u, "while the open was held\n")
        #expect(!w.isArmed)
        q.resume()
        await untilArmed(w)
        #expect(await until { fired >= 1 })
        await wait(0.3)   // settle: exactly once
        #expect(fired == 1)
    }

    @Test func aRetargetWithAWriteBeforeArmingIsReportedOnceArmed() async throws {
        let a = try tempFile(), b = try tempFile()
        let known = DiskStamp.of(b)
        let q = DispatchQueue(label: "test.hold2")
        var fired = 0
        let w = FileChangeWatch(url: a, debounce: 0.1, maxWait: 0.5, openQueue: q, knownStamp: { known }) { fired += 1 }
        defer { w.stop() }
        await untilArmed(w)
        await wait(0.2)
        fired = 0
        q.suspend()
        w.retarget(b)
        try append(b, "x\n")
        q.resume()
        await untilArmed(w)
        #expect(await until { fired >= 1 })
        await wait(0.3)   // settle: exactly once
        #expect(fired == 1)
    }

    @Test func anUntouchedFileReportsNoChangeWhenArmed() async throws {
        let u = try tempFile()
        let known = DiskStamp.of(u)
        var fired = 0
        let w = FileChangeWatch(url: u, debounce: 0.1, maxWait: 0.5, knownStamp: { known }) { fired += 1 }
        defer { w.stop() }
        await untilArmed(w)
        await wait(0.8)   // negative: longer than debounce 0.1 + maxWait 0.5
        #expect(fired == 0)
    }
}
