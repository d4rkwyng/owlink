import Foundation
import Testing
@testable import CedricCore

/// The hang batch of 2026-12-06 (astra-566, 582, 583, 590): work that waited
/// on a file or a lock while the main thread waited on it. Slow readers are
/// injected; nothing here sleeps longer than 2 s.
@Suite struct MainThreadBlockingTests {
    static func dir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("hang12-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var v: T
        init(_ v: T) { self.v = v }
        var value: T { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
    }

    // MARK: astra-590: Stop Follow waited for a reset read

    @Test func stopFollowDoesNotWaitForAReset_FIX590() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent("a.log")
        try "one\n".write(to: url, atomically: false, encoding: .utf8)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let events = Box<[FileTail.Event]>([])
        let tail = FileTail(url: url, offset: 4, callbackQueue: DispatchQueue(label: "t590")) { events.value.append($0) }
        tail.resetReadHook = { entered.signal(); _ = release.wait(timeout: .now() + 1.5) }
        tail.start()
        Thread.sleep(forTimeInterval: 0.1)
        // Truncated: the next check is a reset, whose read is slow.
        try "".write(to: url, atomically: false, encoding: .utf8)
        tail.poll()
        #expect(entered.wait(timeout: .now() + 2) == .success, "the reset read started")
        let t0 = Date()
        tail.stop()
        let took = Date().timeIntervalSince(t0)
        #expect(took < 0.5, "Stop Follow returned in \(took) s; it waited for the reset read")
        release.signal()
        Thread.sleep(forTimeInterval: 0.3)
        #expect(events.value.isEmpty, "the reset read finished after Stop shows nothing")
        #expect(!tail.isWatching)
    }

    @Test func resetStillDeliveredWithoutStop_GUARD590() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent("a.log")
        try "one\n".write(to: url, atomically: false, encoding: .utf8)
        let events = Box<[FileTail.Event]>([])
        let tail = FileTail(url: url, offset: 4, callbackQueue: DispatchQueue(label: "t590g")) { events.value.append($0) }
        tail.resetReadHook = {}
        tail.start()
        Thread.sleep(forTimeInterval: 0.1)
        try "x\n".write(to: url, atomically: false, encoding: .utf8)
        tail.poll()
        for _ in 0..<100 where events.value.isEmpty { Thread.sleep(forTimeInterval: 0.02) }
        tail.stop()
        #expect(events.value == [.reset("x\n")], "\(events.value)")
        #expect(!tail.isWatching)
    }

    // MARK: astra-566: a read that waits on another app

    @Test func boundedReadFreesCallerAndTimesOut_FIX566() throws {
        let gate = DispatchSemaphore(value: 0)
        let gaveUp = Box(false)
        let outcome = Box<String?>(nil)
        let done = DispatchSemaphore(value: 0)
        let q = DispatchQueue(label: "t566")
        let read = BoundedRead<Data>(timeout: 0.15, completionQueue: q, onGiveUp: { gaveUp.value = true; gate.signal() },
                                     work: { _ = gate.wait(timeout: .now() + 2); return Data("late".utf8) },
                                     completion: { o in
            switch o { case .value: outcome.value = "value"; case .failed: outcome.value = "failed"
                       case .timedOut: outcome.value = "timedOut"; case .cancelled: outcome.value = "cancelled" }
            done.signal()
        })
        let t0 = Date()
        read.start()
        let took = Date().timeIntervalSince(t0)
        #expect(took < 0.1, "start() took \(took) s: the caller waited for the read")
        #expect(done.wait(timeout: .now() + 1.5) == .success, "the wait ended")
        #expect(outcome.value == "timedOut", "\(outcome.value ?? "nil")")
        #expect(gaveUp.value, "the worker was told to let go")
        // The late bytes are never delivered after the timeout.
        Thread.sleep(forTimeInterval: 0.15)
        #expect(outcome.value == "timedOut")
    }

    @Test func boundedReadCancel_FIX566() throws {
        let gate = DispatchSemaphore(value: 0)
        let outcome = Box<String?>(nil)
        let done = DispatchSemaphore(value: 0)
        let read = BoundedRead<Data>(timeout: 5, completionQueue: DispatchQueue(label: "t566c"), onGiveUp: { gate.signal() },
                                     work: { _ = gate.wait(timeout: .now() + 2); return Data("x".utf8) },
                                     completion: { o in
            if case .cancelled = o { outcome.value = "cancelled" } else { outcome.value = "other" }
            done.signal()
        })
        read.start()
        read.cancel()
        #expect(done.wait(timeout: .now() + 1) == .success)
        #expect(outcome.value == "cancelled")
    }

    @Test func boundedReadDeliversTheBytes_GUARD566() throws {
        let bytes = Data((0..<1000).map { UInt8($0 % 251) })
        let out = Box<Data?>(nil)
        let failed = Box(false)
        let done = DispatchSemaphore(value: 0)
        BoundedRead<Data>(timeout: 2, completionQueue: DispatchQueue(label: "t566g"), work: { bytes },
                          completion: { o in if case .value(let d) = o { out.value = d }; done.signal() }).start()
        #expect(done.wait(timeout: .now() + 2) == .success)
        #expect(out.value == bytes, "the bytes shared are the bytes read")
        BoundedRead<Data>(timeout: 2, completionQueue: DispatchQueue(label: "t566f"), work: { nil },
                          completion: { o in if case .failed = o { failed.value = true }; done.signal() }).start()
        #expect(done.wait(timeout: .now() + 2) == .success)
        #expect(failed.value, "an unreadable file is a failure, not an empty share")
    }

    // MARK: astra-583: Compare With > Choose File

    @MainActor @Test func compareReadsAndDiffsOffMain_FIX583() throws {
        let gate = DispatchSemaphore(value: 0)
        let readOnMain = Box<Bool?>(nil)
        let unblockedByCaller = Box(false)
        let outcome = Box<FileCompare.Outcome?>(nil)
        let done = DispatchSemaphore(value: 0)
        FileCompare.prepareInBackground(leftText: "a\nb\nc\n", read: {
            readOnMain.value = Thread.isMainThread
            // Waits for the caller to come back from prepareInBackground.
            unblockedByCaller.value = gate.wait(timeout: .now() + 1.5) == .success
            return DecodedText(text: "a\nB\nc\n", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
        }, completionQueue: DispatchQueue(label: "t583")) { o in outcome.value = o; done.signal() }
        gate.signal()
        #expect(readOnMain.value != true, "the chosen file was read on the main thread")
        #expect(done.wait(timeout: .now() + 3) == .success)
        #expect(unblockedByCaller.value, "the caller was blocked until the read finished")
    }

    @Test func compareResultMatchesLineDiff_GUARD583() throws {
        let left = "a\nb\nc\n", right = "a\nB\nc\nd\n"
        let o = FileCompare.prepare(leftText: left, read: { DecodedText(text: right, encoding: .utf8, lineEnding: .lf, mixedLineEndings: false) })
        guard case .ready(let p) = o else { Issue.record("not ready"); return }
        let a = LineDiff.lines(left), b = LineDiff.lines(right)
        #expect(p.left == a && p.right == b)
        #expect(p.rows == LineDiff.rows(LineDiff.diff(a, b)))
        var bin = DecodedText(text: "x", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
        bin.looksBinary = true
        if case .binary = FileCompare.prepare(leftText: left, read: { bin }) {} else { Issue.record("binary not refused") }
        struct E: Error {}
        if case .failed = FileCompare.prepare(leftText: left, read: { throw E() }) {} else { Issue.record("error not reported") }
    }

    @Test func compareCancelDropsResult_GUARD583() throws {
        let gate = DispatchSemaphore(value: 0)
        let called = Box(false)
        let job = FileCompare.prepareInBackground(leftText: "a", read: {
            _ = gate.wait(timeout: .now() + 1)
            return DecodedText(text: "b", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
        }, completionQueue: DispatchQueue(label: "t583c")) { _ in called.value = true }
        job.cancel()
        gate.signal()
        Thread.sleep(forTimeInterval: 0.3)
        #expect(!called.value)
    }

    // MARK: astra-582: selecting a changed hex tab

    @Test func heldRefreshReadsNoBytes_FIX582() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent("x.bin")
        try Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: url)
        let src = try HexSource(url: url)
        let bigger = Data((0..<(2 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) })
        try bigger.write(to: url)
        let (stamp, held) = try DiskReloadPolicy.refreshHeld(src)
        #expect(src.length == Int64(bigger.count))
        #expect(stamp.size == bigger.count)
        #expect(held.isEmpty, "the whole file was decoded again (\(held.count) characters held)")
        #expect(src.bytesRead == 0, "\(src.bytesRead) bytes read")
        // GUARD: the pages shown are the new file's.
        #expect(src.bytes(offset: 0, count: 16) == Array(bigger[0..<16]))
        #expect(src.bytes(offset: 1_500_000, count: 16) == Array(bigger[1_500_000..<1_500_016]))
    }

    @Test func bigCleanTextReloadsInBackground_FIX582() {
        #expect(DiskReloadPolicy.readsInBackground(fileSize: 512 << 20))
        #expect(DiskReloadPolicy.readsInBackground(fileSize: DiskReloadPolicy.backgroundThreshold))
    }

    @Test func smallTextReloadsAtOnce_GUARD582() {
        #expect(!DiskReloadPolicy.readsInBackground(fileSize: 10_000))
        #expect(!DiskReloadPolicy.readsInBackground(fileSize: nil))
    }
}
