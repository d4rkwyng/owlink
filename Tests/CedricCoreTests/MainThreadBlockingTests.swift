import Foundation
import Testing
@testable import CedricCore

/// The hang batch of 2026-12-06 (astra-566, 582, 583, 590): work that waited
/// on a file or a lock while the main thread waited on it. Slow readers are
/// injected; nothing here sleeps longer than 2 s.
@Suite(.offPool, .poolShared) struct MainThreadBlockingTests {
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

    /// The text a tail's events add up to: a reset replaces, an append adds.
    static func text(_ events: [FileTail.Event]) -> String {
        var t = ""
        for e in events {
            switch e {
            case .reset(let s): t = s
            case .appended(let s): t += s
            default: break
            }
        }
        return t
    }

    // MARK: astra-590: Stop Follow waited for a reset read
    //
    // The blocked reader waits on a semaphore the TEST holds (timed, 5 s, so a
    // deadlock fails instead of hanging). "Does not block" is event-ordered:
    // the call must have returned while the reader is still blocked, shown by
    // a flag the reader sets only after the semaphore is signalled.

    #if DEBUG
    @Test(.offPool) func stopFollowDoesNotWaitForAReset_FIX590() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent("a.log")
        try "one\n".write(to: url, atomically: false, encoding: .utf8)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }   // flake-25: never leave the reader parked
        let readerDone = Box(false)
        let events = Box<[FileTail.Event]>([])
        let tail = FileTail(url: url, offset: 4, callbackQueue: DispatchQueue(label: "t590")) { events.value.append($0) }
        tail.resetReadHook = { entered.signal(); _ = release.wait(timeout: .now() + 5); readerDone.value = true }
        tail.start()
        Thread.sleep(forTimeInterval: 0.1)
        // Truncated: the next check is a reset, whose read is slow.
        try "".write(to: url, atomically: false, encoding: .utf8)
        tail.poll()
        Waits.signal(entered, "the reset read started", observed: { "readerDone=\(readerDone.value) events=\(events.value)" })
        let t0 = Date()
        tail.stop()
        let took = Date().timeIntervalSince(t0)
        #expect(!readerDone.value, "stop() returned only after the blocked reset read finished")
        #expect(took < 2, "blow-up guard: stop() took \(took) s")
        release.signal()
        Waits.poll("the reader was released", observed: { "readerDone=\(readerDone.value)" }) { readerDone.value }
        Thread.sleep(forTimeInterval: 0.2)
        #expect(events.value.isEmpty, "the reset read finished after Stop shows nothing")
        #expect(!tail.isWatching)
    }

    /// FIX: a file cut and written anew between the look at its size and the read: what came was taken for an append.
    @Test(.offPool) func aFileCutDuringTheReadIsReadAgainNotAppended() throws {
        let d = try Self.dir(); defer { try? FileManager.default.removeItem(at: d) }
        let url = d.appendingPathComponent("a.log")
        try "one\n".write(to: url, atomically: false, encoding: .utf8)
        let events = Box<[FileTail.Event]>([]), cut = Box(false)
        let tail = FileTail(url: url, offset: 4, callbackQueue: DispatchQueue(label: "tcut")) { events.value.append($0) }
        tail.appendReadHook = {
            guard !cut.value else { return }
            cut.value = true
            try? "new log\n".write(to: url, atomically: false, encoding: .utf8)
        }
        tail.start()
        Thread.sleep(forTimeInterval: 0.1)
        let fh = try FileHandle(forWritingTo: url)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data("two, a long line\n".utf8))
        try fh.close()
        tail.poll()
        Waits.poll("the new text arrived", observed: { "events=\(events.value)" }) { Self.text(events.value) == "new log\n" }
        tail.stop()
        #expect(cut.value)
        #expect(!events.value.contains { if case .appended = $0 { return true } else { return false } }, "\(events.value)")
    }

    @Test(.offPool) func resetStillDeliveredWithoutStop_GUARD590() throws {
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
        // write(atomically: false) truncates, then writes. The tail can see the empty file
        // first (reset("")) and then "x\n" as an append, so wait (bounded) for the combined
        // text, not the first event (flake-16).
        Waits.poll("the combined text arrived", observed: { "events=\(events.value)" }) { Self.text(events.value) == "x\n" }
        tail.stop()
        let seen = events.value
        #expect(Self.text(seen) == "x\n", "\(seen)")
        #expect(seen.contains { if case .reset = $0 { return true } else { return false } }, "a reset was delivered without stop: \(seen)")
        #expect(!tail.isWatching)
    }
    #endif

    // MARK: astra-566: a read that waits on another app

    @Test(.offPool) func boundedReadFreesCallerAndTimesOut_FIX566() throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }   // flake-25: never leave the worker parked on the global pool
        let workDone = Box(false)
        let gaveUp = Box(false)
        let outcomes = Box<[String]>([])
        let done = DispatchSemaphore(value: 0)
        let read = BoundedRead<Data>(timeout: 0.15, completionQueue: DispatchQueue(label: "t566"),
                                     onGiveUp: { gaveUp.value = true },
                                     work: { _ = gate.wait(timeout: .now() + 5); workDone.value = true; return Data("late".utf8) },
                                     completion: { o in
            switch o { case .value: outcomes.value.append("value"); case .failed: outcomes.value.append("failed")
                       case .timedOut: outcomes.value.append("timedOut"); case .cancelled: outcomes.value.append("cancelled") }
            done.signal()
        })
        let t0 = Date()
        read.start()
        let took = Date().timeIntervalSince(t0)
        #expect(!workDone.value, "start() returned only after the blocked read finished")
        #expect(took < 2, "blow-up guard: start() took \(took) s")
        // The wait ends by timeout while the read is still blocked.
        Waits.signal(done, "the wait ended", observed: { "outcomes=\(outcomes.value) workDone=\(workDone.value) gaveUp=\(gaveUp.value)" })
        #expect(outcomes.value == ["timedOut"], "\(outcomes.value)")
        #expect(!workDone.value, "the timeout came only after the read finished")
        // Told just after the completion is queued, so maybe a moment later than `done`.
        Waits.poll("the worker was told to let go", observed: { "gaveUp=\(gaveUp.value)" }) { gaveUp.value }
        // The late bytes are never delivered after the timeout.
        gate.signal()
        Waits.poll("the released read finished", observed: { "workDone=\(workDone.value) outcomes=\(outcomes.value)" }) { workDone.value }
        Thread.sleep(forTimeInterval: 0.2)
        #expect(outcomes.value == ["timedOut"], "\(outcomes.value)")
    }

    @Test(.offPool) func boundedReadCancel_FIX566() throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }   // flake-25: never leave the worker parked on the global pool
        let workDone = Box(false)
        let outcomes = Box<[String]>([])
        let done = DispatchSemaphore(value: 0)
        let read = BoundedRead<Data>(timeout: 30, completionQueue: DispatchQueue(label: "t566c"),
                                     work: { _ = gate.wait(timeout: .now() + 5); workDone.value = true; return Data("x".utf8) },
                                     completion: { o in
            if case .cancelled = o { outcomes.value.append("cancelled") } else { outcomes.value.append("other") }
            done.signal()
        })
        read.start()
        read.cancel()
        #expect(!workDone.value, "start() or cancel() waited for the blocked read")
        Waits.signal(done, "the cancel was reported", observed: { "outcomes=\(outcomes.value) workDone=\(workDone.value)" })
        #expect(outcomes.value == ["cancelled"])
        #expect(!workDone.value, "the cancel was reported only after the read finished")
        gate.signal()
    }

    @Test(.offPool) func boundedReadDeliversTheBytes_GUARD566() throws {
        let bytes = Data((0..<1000).map { UInt8($0 % 251) })
        let out = Box<Data?>(nil)
        let failed = Box(false)
        let done = DispatchSemaphore(value: 0)
        BoundedRead<Data>(timeout: 2, completionQueue: DispatchQueue(label: "t566g"), work: { bytes },
                          completion: { o in if case .value(let d) = o { out.value = d }; done.signal() }).start()
        Waits.signal(done, "the bytes were delivered", observed: { "out=\(out.value?.count ?? -1) bytes" })
        #expect(out.value == bytes, "the bytes shared are the bytes read")
        BoundedRead<Data>(timeout: 2, completionQueue: DispatchQueue(label: "t566f"), work: { nil },
                          completion: { o in if case .failed = o { failed.value = true }; done.signal() }).start()
        Waits.signal(done, "the failure was delivered", observed: { "failed=\(failed.value)" })
        #expect(failed.value, "an unreadable file is a failure, not an empty share")
    }

    // MARK: astra-583: Compare With > Choose File

    @MainActor @Test func compareReadsAndDiffsOffMain_FIX583() throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }   // flake-25: never leave the reader parked on the global pool
        let readOnMain = Box<Bool?>(nil)
        let readerDone = Box(false)
        let done = DispatchSemaphore(value: 0)
        let t0 = Date()
        FileCompare.prepareInBackground(leftText: "a\nb\nc\n", read: {
            readOnMain.value = Thread.isMainThread
            _ = gate.wait(timeout: .now() + 5)
            readerDone.value = true
            return DecodedText(text: "a\nB\nc\n", encoding: .utf8, lineEnding: .lf, mixedLineEndings: false)
        }, completionQueue: DispatchQueue(label: "t583")) { _ in done.signal() }
        let took = Date().timeIntervalSince(t0)
        #expect(!readerDone.value, "prepareInBackground returned only after the blocked read finished")
        #expect(took < 2, "blow-up guard: the call took \(took) s")
        gate.signal()
        Waits.signal(done, "prepareInBackground completed", observed: { "readOnMain=\(String(describing: readOnMain.value)) readerDone=\(readerDone.value)" })
        #expect(readOnMain.value == false, "the chosen file was read on the main thread")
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

    @Test(.offPool) func compareCancelDropsResult_GUARD583() throws {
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

/// astra-582: a selected, changed hex (held-binary) tab now holds "" instead of
/// the decoded text (DiskReloadPolicy.refreshHeld). Writing an empty file over
/// the binary would be the worst outcome, so the three ways that could happen
/// are pinned for exactly that state. `BinaryHeldPolicy.checkBeforeWrite` (batch
/// D, fix/gates-11) is not in this tree: (c) is pinned against the refusal paths
/// EditorDocument.write uses today, `guardSave` then `guardOverwrite`.
@Suite struct HeldHexEmptyTextGuardTests {
    static let binary = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x00, 0x0D] + Array(repeating: 0, count: 64))

    /// A binary file, held in a hex source, then changed and refreshed as selecting the tab does.
    static func refreshed() throws -> (url: URL, dir: URL, held: String, onDisk: Data) {
        let dir = try MainThreadBlockingTests.dir()
        let url = dir.appendingPathComponent("blob.bin")
        try Data([0x00, 0x01, 0x02]).write(to: url)
        let src = try HexSource(url: url)
        try binary.write(to: url)
        let (_, held) = try DiskReloadPolicy.refreshHeld(src)
        return (url, dir, held, binary)
    }

    @Test func emptyHeldTextNeverMakesASessionBuffer_GUARD582a() throws {
        let r = try Self.refreshed(); defer { try? FileManager.default.removeItem(at: r.dir) }
        // The editor text of a held tab is "" whatever the held text is. Every combination the tab can be in:
        for dirty in [false, true] { for missing in [false, true] {
            #expect(!SessionBufferPolicy.needsBuffer(isDirty: dirty, hasFile: true, isEmpty: true, fileMissing: missing, binaryBlocksSave: true),
                    "dirty \\(dirty) missing \\(missing)")
            #expect(!SessionBufferPolicy.keepsTextWhenClosing(isDirty: dirty, hasFile: true, isEmpty: true, fileMissing: missing, binaryBlocksSave: true))
        } }
    }

    @Test func emptyHeldTextIsNeverDirty_GUARD582b() throws {
        let r = try Self.refreshed(); defer { try? FileManager.default.removeItem(at: r.dir) }
        // The tab's editor text stays "" and is not touched by the refresh: nothing differs from the saved "".
        var edited = EditedState(savedText: "")
        #expect(!edited.isDirty)
        edited.textChanged(to: "" as NSString)
        #expect(!edited.isDirty, "the tab was made unsaved by a refresh to an empty text")
        // And the line-ending conversion, the other way to dirty it, is off for a held tab.
        #expect(!BinaryHeldPolicy.allowsLineEndingConversion(binaryBlocksSave: true))
    }

    @Test func saveOnAnEmptyHeldTabIsRefusedAndTheBytesStay_GUARD582c() throws {
        let r = try Self.refreshed(); defer { try? FileManager.default.removeItem(at: r.dir) }
        // What EditorDocument.write does: guardSave (the tab knows it is held), then the content backstop.
        func save(blocked: Bool) throws {
            try BinaryHeldPolicy.guardSave(binaryBlocksSave: blocked)
            try BinaryHeldPolicy.guardOverwrite(of: r.url, tabFile: r.url, confirmedReplace: false, editingAllowed: false, tabIsBinaryPlist: false)
            try DocumentWrite.write(Data(), to: r.url)   // the editor's ""
        }
        #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save(blocked: true) }
        #expect(try Data(contentsOf: r.url) == r.onDisk, "the held tab's save wrote over the binary")
        // Even a tab that did not know it was held is refused by the file's own bytes.
        #expect(throws: BinaryHeldPolicy.SaveRefused.self) { try save(blocked: false) }
        #expect(try Data(contentsOf: r.url) == r.onDisk, "the backstop let an empty text over the binary")
    }
}
