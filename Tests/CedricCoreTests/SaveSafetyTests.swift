import Foundation
import Testing
@testable import CedricCore

/// The iOS app's data safety: the recovery store (crash-safe copies of
/// unsaved text), the revert store (the bytes as opened) and the
/// "Save automatically" decisions.
@Suite(.offPool) struct SaveSafetyTests {
    let fm = FileManager.default

    func temp() throws -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory() + "owlink-save-safety-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// One writer for every record these tests make: only the writer that wrote a draft replaces it in place (astra-829).
    func record(_ path: String = "/docs/a.txt", text: String = "hello", at date: Date = Date()) -> RecoveryRecord {
        RecoveryRecord(documentPath: path, displayName: (path as NSString).lastPathComponent, bookmark: Data([1, 2, 3]),
                       savedAt: date, text: text, encoding: .utf16LE, lineEnding: .crlf, writerToken: "test-writer")
    }

    func mode(_ u: URL) -> Int? {
        (try? fm.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    // MARK: Recovery store

    @Test func recoveryWriteAndReadBack() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t.appendingPathComponent("Recovery"))
        let r = record(text: "unsaved ✓\nsecond line")
        try store.write(r)
        #expect(store.read(documentPath: r.documentPath) == r)
        #expect(mode(store.directory) == 0o700)
        #expect(mode(store.fileURL(forDocumentPath: r.documentPath)) == 0o600)
        let excluded = try store.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }

    @Test func recoveryWriteReplacesAtomicallyWithNoTempLeft() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "one"))
        try store.write(record(text: "two"))
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "two")
        #expect(try fm.contentsOfDirectory(atPath: t.path).count == 1)
    }

    @Test func recoveryIsPerDocument() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record("/docs/a.txt", text: "A"))
        try store.write(record("/docs/b.txt", text: "B", at: Date().addingTimeInterval(5)))
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "A")
        #expect(store.read(documentPath: "/docs/b.txt")?.text == "B")
        #expect(store.read(documentPath: "/docs/c.txt") == nil)
        #expect(store.all().map(\.text) == ["B", "A"])
    }

    @Test func newerThanTheDocument() {
        let now = Date()
        let r = record(at: now)
        #expect(r.isNewer(thanDocumentModified: now.addingTimeInterval(-10)))
        #expect(!r.isNewer(thanDocumentModified: now.addingTimeInterval(10)))
        #expect(!r.isNewer(thanDocumentModified: now))
        // The document is gone or has no date: still offered.
        #expect(r.isNewer(thanDocumentModified: nil))
    }

    @Test func pendingOnlyWhenNewer() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let now = Date()
        try store.write(record(at: now))
        #expect(store.pending(documentPath: "/docs/a.txt", documentModified: now.addingTimeInterval(-60)) != nil)
        #expect(store.pending(documentPath: "/docs/a.txt", documentModified: now.addingTimeInterval(60)) == nil)
    }

    @Test func recoveryClear() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record("/docs/a.txt"))
        try store.write(record("/docs/b.txt"))
        store.clear(documentPath: "/docs/a.txt")
        #expect(store.read(documentPath: "/docs/a.txt") == nil)
        #expect(store.read(documentPath: "/docs/b.txt") != nil)
        // Clearing what isn't there is fine.
        store.clear(documentPath: "/docs/a.txt")
        #expect(store.all().count == 1)
    }

    func setAside(in dir: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("unreadable-") }
    }

    @Test func recoveryIgnoresMissingFolder() {
        let t = URL(fileURLWithPath: NSTemporaryDirectory() + "owlink-save-safety-none-\(UUID().uuidString)")
        #expect(RecoveryStore(directory: t).all().isEmpty)
        #expect(RecoveryStore(directory: t).read(documentPath: "/docs/a.txt") == nil)
    }

    @Test func readSetsJunkAside() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let junk = store.fileURL(forDocumentPath: "/docs/a.txt")
        try Data("not a plist".utf8).write(to: junk)
        #expect(store.read(documentPath: "/docs/a.txt") == nil)
        // Damaged bytes are set aside by read itself, not deleted and not left under the live name.
        #expect(!fm.fileExists(atPath: junk.path))
        let aside = try setAside(in: t)
        #expect(aside.count == 1)
        #expect(try Data(contentsOf: aside[0]) == Data("not a plist".utf8))
    }

    @Test func allSetsJunkAside() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let junk = store.fileURL(forDocumentPath: "/docs/b.txt")
        try Data("also not a plist".utf8).write(to: junk)
        #expect(store.all().isEmpty)
        #expect(!fm.fileExists(atPath: junk.path))
        let aside = try setAside(in: t)
        #expect(aside.count == 1)
        #expect(try Data(contentsOf: aside[0]) == Data("also not a plist".utf8))
    }

    /// A write that arrives while a read is about to set junk aside waits
    /// for it (another store value on the same folder too): the junk goes
    /// aside, and the new copy stays live and readable.
    ///
    /// The writer runs on a thread of its own, not DispatchQueue.global().
    /// On the 3-core CI runners the block dispatched there didn't start
    /// within 20 s (run 46301848600). The leading explanation, and the one
    /// the controlled local repro matches, is how the process's worker pool
    /// admits blocks: with 28 CPU-bound blocks or Tasks running in this
    /// process (as other tests in parallel do) the block stays queued the
    /// same way, while sleeping blocks, or CPU load from other processes,
    /// don't hold it back. The read waits for the writer's first step,
    /// whichever it is: held at the lock, or (a lock that doesn't hold it)
    /// already written, which fails the check. The bounds on the waits
    /// are deadlock guards, not scheduling assumptions: a writer that
    /// signals no step, or never finishes, fails the test instead of
    /// hanging the run.
    @Test func aWriteDuringSetAsideStaysLive() throws {
        // The lock hook exists only in check builds; without it the read
        // would wait for a signal that never comes.
        try #require(DevEnvironment.checksEnabled, "this test needs a check build (CEDRIC_CHECKS)")
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let arrived = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        // Signaled at each step the writer takes; the read waits for the first.
        let step = DispatchSemaphore(value: 0)
        let steps = Synced()
        var w = RecoveryStore(directory: t)
        // Fires only when the writer finds the folder locked and is about to wait.
        w.checkLockContended = { steps.add("held at the lock"); arrived.signal(); step.signal() }
        let writer = w
        var reader = RecoveryStore(directory: t)
        let junk = reader.fileURL(forDocumentPath: "/docs/a.txt")
        try Data("not a plist".utf8).write(to: junk)
        let fresh = record(text: "new")
        let tookAStep = Flag()
        let blocked = Flag()
        reader.checkBeforeSetAside = { _ in
            Thread.detachNewThread {
                try? writer.write(fresh)
                steps.add("written")
                done.signal()
                step.signal()
            }
            // This read holds the folder lock here, so a writer that waits
            // for it without saying so would never signal: on a timeout the
            // read goes on and lets the lock go, and the test fails below.
            guard step.wait(timeout: .now() + 60) == .success else { return }
            tookAStep.set(true)
            // The writer has reached the lock this read holds and waits there.
            blocked.set(steps.paths == ["held at the lock"] && arrived.wait(timeout: .now()) == .success
                        && done.wait(timeout: .now()) == .timedOut)
        }
        #expect(reader.read(documentPath: "/docs/a.txt") == nil)
        #expect(tookAStep.value, "the writer reached the folder lock, or wrote, within 60 s")
        #expect(blocked.value, "the writer arrived and was held at the folder lock")
        // Released, the writer only has to take the lock and write. A
        // writer that doesn't finish may still hold the lock, so nothing
        // below (it takes the same lock) runs without it.
        try #require(done.wait(timeout: .now() + 60) == .success, "the writer finished once the read let the lock go")
        #expect(writer.read(documentPath: "/docs/a.txt") == fresh)
        let aside = try setAside(in: t)
        try #require(aside.count == 1)
        #expect(try Data(contentsOf: aside[0]) == Data("not a plist".utf8))
    }

    /// A live file that opens but fails on read (EIO): a write keeps its
    /// bytes (set aside, as a read does) or fails and leaves them live.
    @Test func writeOverALiveFileThatFailsOnReadKeepsItsBytes() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "old"))
        let live = store.fileURL(forDocumentPath: "/docs/a.txt")
        let bytes = try Data(contentsOf: live)
        var failing = store
        failing.checkFailRead = true
        do {
            try failing.write(record(text: "new"))
            let aside = try setAside(in: t)
            #expect(aside.count == 1)
            #expect(try aside.first.map { try Data(contentsOf: $0) } == bytes, "the old bytes were set aside")
            #expect(store.read(documentPath: "/docs/a.txt")?.text == "new")
        } catch {
            #expect(try Data(contentsOf: live) == bytes, "a failed write leaves the live bytes")
        }
    }

    /// The unreadable live file can't be set aside: the write fails and
    /// the live bytes stay.
    @Test func writeFailsWhenAnUnreadableLiveFileCantBeSetAside() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "old"))
        let live = store.fileURL(forDocumentPath: "/docs/a.txt")
        let bytes = try Data(contentsOf: live)
        var stuck = store
        stuck.checkFailRead = true
        stuck.checkFailSetAside = true
        #expect(throws: (any Error).self) { try stuck.write(record(text: "new")) }
        #expect(try Data(contentsOf: live) == bytes)
        #expect(try setAside(in: t).isEmpty)
    }

    /// An lstat error other than ENOENT is not "no file": the bytes there
    /// are kept (set aside, or the write fails), never replaced unseen.
    @Test func anLstatErrorIsNotAbsence() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "old"))
        let live = store.fileURL(forDocumentPath: "/docs/a.txt")
        let bytes = try Data(contentsOf: live)
        var statFails = store
        statFails.checkStatErrno = EIO
        do {
            try statFails.write(record(text: "new"))
            let aside = try setAside(in: t)
            #expect(aside.count == 1)
            #expect(try aside.first.map { try Data(contentsOf: $0) } == bytes)
        } catch {
            #expect(try Data(contentsOf: live) == bytes)
        }
        // Confirmed missing (ENOENT) is absence: nothing to keep.
        var missing = RecoveryStore(directory: t)
        missing.checkStatErrno = ENOENT
        try missing.write(record("/docs/b.txt", text: "b"))
        #expect(store.read(documentPath: "/docs/b.txt")?.text == "b")
    }

    /// A write that failed because the unreadable live copy couldn't be
    /// kept, then a clear from another store value (the fault still
    /// there): the only copy isn't deleted.
    @Test func aClearAfterAFailedWriteKeepsTheOnlyCopy() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "old"))
        let live = store.fileURL(forDocumentPath: "/docs/a.txt")
        let bytes = try Data(contentsOf: live)
        var stuck = store
        stuck.checkFailRead = true
        stuck.checkFailSetAside = true
        #expect(throws: (any Error).self) { try stuck.write(record(text: "new")) }
        var other = RecoveryStore(directory: t)
        other.checkFailRead = true
        other.checkFailSetAside = true
        other.clear(documentPath: "/docs/a.txt")
        #expect(try Data(contentsOf: live) == bytes, "not deleted")
        // Once it can be set aside, clear keeps the bytes there rather than delete them.
        var unreadable = RecoveryStore(directory: t)
        unreadable.checkFailRead = true
        unreadable.clear(documentPath: "/docs/a.txt")
        #expect(try Data(contentsOf: live) == bytes, "an I/O error leaves it in place")
        #expect(try setAside(in: t).isEmpty)
    }

    // MARK: Recovery record identity (the file name is a hash of the path)

    /// Every file in `dir` whose name carries `tag` (a set-aside copy).
    func files(in dir: URL, tagged tag: String) throws -> [URL] {
        try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(tag) }
    }

    /// B's valid record under A's file name (a hash collision, or a
    /// misplaced file): its bytes, and A's URL.
    func foreignRecordAtA(_ store: RecoveryStore) throws -> (bytes: Data, url: URL) {
        try store.write(record("/docs/b.txt", text: "b's only copy"))
        let a = store.fileURL(forDocumentPath: "/docs/a.txt")
        try fm.moveItem(at: store.fileURL(forDocumentPath: "/docs/b.txt"), to: a)
        return (try Data(contentsOf: a), a)
    }

    /// write(A) over B's record keeps B's bytes (set aside beside it,
    /// findable afterwards) and writes A's.
    @Test func writeKeepsARecordThatBelongsToAnotherDocument() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let (bBytes, a) = try foreignRecordAtA(store)
        try store.write(record("/docs/a.txt", text: "a"))
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "a")
        let kept = try files(in: t, tagged: "foreign-")
        #expect(kept.count == 1, "B's record set aside")
        #expect(try kept.first.map { try Data(contentsOf: $0) } == bBytes, "byte for byte")
        #expect(try kept.first.map { try PropertyListDecoder().decode(RecoveryRecord.self, from: Data(contentsOf: $0)) }?
            .documentPath == "/docs/b.txt")
        #expect(try Data(contentsOf: a) != bBytes)
    }

    /// B's record can't be set aside: write(A) throws and leaves it.
    @Test func writeFailsWhenAnotherDocumentsRecordCantBeSetAside() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let (bBytes, a) = try foreignRecordAtA(store)
        var stuck = store
        stuck.checkFailSetAside = true
        #expect(throws: (any Error).self) { try stuck.write(record("/docs/a.txt", text: "a")) }
        #expect(try Data(contentsOf: a) == bBytes, "B's bytes untouched")
        #expect(try fm.contentsOfDirectory(atPath: t.path).count == 1, "nothing else made")
    }

    /// B's record is decoded, then removed externally before it can be set
    /// aside, and the set-aside fails: write(A) has no proof B's bytes were
    /// kept, so it throws and writes nothing where B was.
    @Test func writeFailsWhenAnotherDocumentsRecordVanishesAsItsSetAsideFails() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let (_, a) = try foreignRecordAtA(store)
        var stuck = store
        stuck.checkFailSetAside = true
        stuck.checkForeignRecordFound = { url in try? FileManager.default.removeItem(at: url) }
        #expect(throws: (any Error).self) { try stuck.write(record("/docs/a.txt", text: "a")) }
        #expect(!fm.fileExists(atPath: a.path), "no record for A written where B was")
        #expect(try fm.contentsOfDirectory(atPath: t.path).isEmpty, "nothing else made")
    }

    /// astra-495: Discard on an alert clears only the draft the alert showed.
    @Test func clearOnlyIfSavedAtLeavesANewerDraft() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let shown = record(text: "older", at: Date(timeIntervalSinceReferenceDate: 1000))
        try store.write(shown)
        // Another window writes a newer draft for the same document.
        let newer = record(text: "newer", at: Date(timeIntervalSinceReferenceDate: 2000))
        try store.write(newer)
        store.clear(documentPath: shown.documentPath, onlyIfSavedAt: shown.savedAt)
        #expect(store.read(documentPath: shown.documentPath) == newer, "the newer draft survives")
        store.clear(documentPath: newer.documentPath, onlyIfSavedAt: newer.savedAt)
        #expect(store.read(documentPath: newer.documentPath) == nil, "the matching draft is cleared")
    }

    /// astra-496: one retry; a transient read error is not damage.
    @Test func aTransientReadErrorIsRetriedOnce() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let r = record(text: "valid draft")
        try store.write(r)
        let calls = Counter()
        var flaky = store
        flaky.checkReadFault = { calls.next() == 1 }
        #expect(flaky.read(documentPath: r.documentPath) == r, "the second attempt read it")
        #expect(try setAside(in: t).isEmpty)
    }

    /// astra-496: a persistent I/O error leaves the file in place and a
    /// later scan offers it; only a decode failure sets a file aside.
    @Test func anIOErrorLeavesTheDraftInPlaceAndItIsOfferedNextTime() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let r = record(text: "valid draft")
        try store.write(r)
        var failing = store
        failing.checkFailRead = true
        #expect(failing.all().isEmpty)
        #expect(try setAside(in: t).isEmpty, "nothing set aside on an I/O error")
        #expect(RecoveryStore(directory: t).all() == [r], "offered on the next scan")
    }

    @Test func aDecodeFailureIsStillSetAside() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "x"))
        let live = store.fileURL(forDocumentPath: "/docs/a.txt")
        try Data("not a plist".utf8).write(to: live)
        #expect(store.read(documentPath: "/docs/a.txt") == nil)
        #expect(!fm.fileExists(atPath: live.path))
        #expect(try setAside(in: t).count == 1)
    }

    /// astra-15: the editor may close only once the recovery write is confirmed.
    @Test func closeStaysOpenWhenTheRecoveryWriteFails() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let r = record(text: "unsaved")
        #expect(RecoveryClose.keepCopy(of: r, write: { try store.write($0, failSync: true) }) == .stayOpen)
        #expect(store.read(documentPath: r.documentPath) == nil)
        #expect(RecoveryClose.keepCopy(of: r, write: { try store.write($0) }) == .dismiss)
        #expect(store.read(documentPath: r.documentPath) == r)
        // A first failure that clears on the retry still confirms.
        let calls = Counter()
        #expect(RecoveryClose.keepCopy(of: r, write: { _ in if calls.next() == 1 { throw CocoaError(.fileWriteOutOfSpace) } }) == .dismiss)
    }

    /// astra-15 follow-up: the .stayOpen state leaves a closed document under
    /// the text, so the text is read-only and Copy All / Share are offered.
    @Test func stayOpenIsReadOnlyAndOffersCopyAndShare() {
        let open = RecoveryClose.Outcome.stayOpen.state
        #expect(!open.textEditable)
        #expect(open.offersCopyAll)
        #expect(open.offersShare)
        let closed = RecoveryClose.Outcome.dismiss.state
        #expect(closed.textEditable)
        #expect(!closed.offersCopyAll)
    }

    /// A large kept copy is written off the main thread; a small one in place.
    @Test func aLargeRecoveryCopyIsWrittenOffTheMainThread() {
        #expect(RecoveryClose.mainThreadWriteLimit == 2 * 1024 * 1024)
        let small = record(text: String(repeating: "a", count: RecoveryClose.mainThreadWriteLimit))
        let large = record(text: String(repeating: "a", count: RecoveryClose.mainThreadWriteLimit + 1))
        #expect(!RecoveryClose.writesOffMain(small))
        #expect(RecoveryClose.writesOffMain(large))
        // Counted in bytes: 3-byte characters pass the limit with fewer characters.
        let wide = record(text: String(repeating: "€", count: RecoveryClose.mainThreadWriteLimit / 3 + 1))
        #expect(RecoveryClose.writesOffMain(wide))
    }

    /// clear(A) leaves B's record where it is, byte for byte.
    @Test func clearLeavesARecordThatBelongsToAnotherDocument() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let (bBytes, a) = try foreignRecordAtA(store)
        store.clear(documentPath: "/docs/a.txt")
        #expect(try Data(contentsOf: a) == bBytes)
        #expect(try fm.contentsOfDirectory(atPath: t.path) == [a.lastPathComponent])
    }

    /// read and pending for A don't return B's record (and leave it).
    @Test func readAndPendingIgnoreARecordThatBelongsToAnotherDocument() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        let (bBytes, a) = try foreignRecordAtA(store)
        #expect(store.read(documentPath: "/docs/a.txt") == nil)
        #expect(store.pending(documentPath: "/docs/a.txt", documentModified: .distantPast) == nil)
        #expect(try Data(contentsOf: a) == bBytes)
    }

    /// An older record of the same document is A's own: write replaces
    /// it and clear deletes it, with no set-aside copy left.
    @Test func aStaleRecordOfTheSameDocumentIsReplacedAndCleared() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record("/docs/a.txt", text: "old", at: Date(timeIntervalSinceNow: -3600)))
        try store.write(record("/docs/a.txt", text: "new"))
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "new")
        #expect(try fm.contentsOfDirectory(atPath: t.path).count == 1, "no set-aside copy")
        store.clear(documentPath: "/docs/a.txt")
        #expect(store.read(documentPath: "/docs/a.txt") == nil)
        #expect(try fm.contentsOfDirectory(atPath: t.path).isEmpty)
    }

    /// No live file: write creates it; clear does nothing (no throw,
    /// nothing made, not even the folder).
    @Test func aMissingRecordIsWrittenAndClearIsANoOp() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let dir = t.appendingPathComponent("Recovery")
        let store = RecoveryStore(directory: dir)
        store.clear(documentPath: "/docs/a.txt")
        #expect(!fm.fileExists(atPath: dir.path))
        try store.write(record("/docs/a.txt", text: "a"))
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "a")
        #expect(try fm.contentsOfDirectory(atPath: dir.path) == [store.fileURL(forDocumentPath: "/docs/a.txt").lastPathComponent])
        store.clear(documentPath: "/docs/a.txt")
        store.clear(documentPath: "/docs/a.txt")
        #expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    /// A live file that is there but can't be read (an I/O error) is left
    /// in place, not set aside and not replaced.
    @Test func anUnreadableFileIsLeftInPlaceOnRead() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "kept"))
        let live = store.fileURL(forDocumentPath: "/docs/a.txt")
        let bytes = try Data(contentsOf: live)
        var failing = store
        failing.checkFailRead = true
        #expect(failing.read(documentPath: "/docs/a.txt") == nil)
        // An I/O error is not damage: the file stays where it is.
        #expect(try Data(contentsOf: live) == bytes)
        #expect(try setAside(in: t).isEmpty)
    }

    @Test func recoveryWriteIsDurableAndAFailedFlushLeavesThePreviousCopy() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "one"))
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "one")
        // failSync is the dying-disk check: the temp file's flush fails
        // before the rename, so the previous copy stays.
        #expect(throws: (any Error).self) { try store.write(record(text: "two"), failSync: true) }
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "one")
        #expect(try fm.contentsOfDirectory(atPath: t.path).filter { $0.hasSuffix(".recovery") }.count == 1)
    }

    @Test func recoveryWriteFolderFlushFailureIsUnconfirmedAndReadersSeeTheNewCopy() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RecoveryStore(directory: t)
        try store.write(record(text: "one"))
        // make() flushes parent entries to revalidate the folder; throw only
        // on the post-rename flush of the store directory itself.
        let dir = t.standardizedFileURL.path
        #expect(throws: PrivateDirectory.Unconfirmed.self) {
            try store.write(record(text: "two"), syncFolder: { path in
                if (path as NSString).standardizingPath == dir { throw CocoaError(.fileWriteUnknown) }
            })
        }
        // The rename happened; only the folder flush failed.
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "two")
    }

    /// First use with the folder and its parents missing: each new folder
    /// is made and its entry flushed through its parent; a failed flush
    /// fails the write (nothing acknowledged), and the retry flushes the
    /// unconfirmed folder again before going on.
    @Test func firstRecoveryWriteMakesMissingFoldersDurably() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let a = t.appendingPathComponent("a"), b = a.appendingPathComponent("b"), dir = b.appendingPathComponent("Recovery")
        let store = RecoveryStore(directory: dir)
        #expect(throws: (any Error).self) {
            try store.write(record(text: "one"), syncFolder: { _ in throw CocoaError(.fileWriteUnknown) })
        }
        #expect(!fm.fileExists(atPath: store.fileURL(forDocumentPath: "/docs/a.txt").path))
        let synced = Synced()
        // Another value on the same folder shares what is unconfirmed.
        try RecoveryStore(directory: dir).write(record(text: "one"), syncFolder: { synced.add($0) })
        let p = { (u: URL) in u.standardizedFileURL.path }
        #expect(synced.paths == [p(t), p(a), p(b), p(dir)])
        #expect(store.read(documentPath: "/docs/a.txt")?.text == "one")
        #expect(mode(dir) == 0o700)
    }

    /// The throttle's own rule; RecoveryWriter's first write before
    /// textChanged() returns is covered by the iOS tests
    /// (SaveSafetyEditorTests.testRecoveryWriterCopiesTheFirstEditAtOnceAndDefersTheNext).
    @Test func firstRecoveryWriteIsImmediateThenAtMostEveryThreeSeconds() {
        #expect(RecoveryThrottle.delay(sinceLastWrite: nil) == 0, "the first edit writes at once")
        #expect(RecoveryThrottle.delay(sinceLastWrite: 0) == RecoveryThrottle.interval)
        #expect(RecoveryThrottle.delay(sinceLastWrite: RecoveryThrottle.interval) == 0)
    }

    @Test func throttleWritesAtMostEveryThreeSeconds() {
        #expect(RecoveryThrottle.interval == 3)
        #expect(RecoveryThrottle.delay(sinceLastWrite: nil) == 0)
        #expect(RecoveryThrottle.delay(sinceLastWrite: 0) == 3)
        #expect(RecoveryThrottle.delay(sinceLastWrite: 1) == 2)
        #expect(RecoveryThrottle.delay(sinceLastWrite: 3) == 0)
        #expect(RecoveryThrottle.delay(sinceLastWrite: 30) == 0)
        // A clock that went backwards doesn't hold writes back.
        #expect(RecoveryThrottle.delay(sinceLastWrite: -5) == 0)
    }

    // MARK: Revert store

    @Test func revertKeepLoadAndClear() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RevertStore(directory: t.appendingPathComponent("Opened"))
        let bytes = Data([0xff, 0xfe, 0x68, 0x00, 0x0d, 0x00, 0x0a, 0x00])
        #expect(store.keep(bytes, id: "doc1") == .kept)
        #expect(store.load(id: "doc1") == bytes)
        #expect(mode(store.fileURL(id: "doc1")) == 0o600)
        let excluded = try store.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
        store.clear(id: "doc1")
        #expect(store.load(id: "doc1") == nil)
    }

    @Test func revertCapIsTwentyMegabytes() throws {
        #expect(RevertStore.maxBytes == 20 * 1024 * 1024)
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RevertStore(directory: t, maxBytes: 8)
        #expect(store.keep(Data(count: 8), id: "atCap") == .kept)
        #expect(store.keep(Data(count: 9), id: "over") == .tooLarge(bytes: 9))
        #expect(store.load(id: "over") == nil)
        #expect(!fm.fileExists(atPath: store.fileURL(id: "over").path))
    }

    @Test func revertClearAllAtLaunch() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = RevertStore(directory: t)
        store.keep(Data("a".utf8), id: "a")
        store.keep(Data("b".utf8), id: "b")
        try Data("other".utf8).write(to: t.appendingPathComponent("keep.me"))
        store.clearAll()
        #expect(store.load(id: "a") == nil)
        #expect(store.load(id: "b") == nil)
        #expect(fm.fileExists(atPath: t.appendingPathComponent("keep.me").path))
    }

    // MARK: Save automatically

    @Test func autosaveOnlyWhenOnAndEdited() {
        #expect(SavePolicy.shouldAutosave(saveAutomatically: true, hasUnsavedChanges: true))
        #expect(!SavePolicy.shouldAutosave(saveAutomatically: true, hasUnsavedChanges: false))
        #expect(!SavePolicy.shouldAutosave(saveAutomatically: false, hasUnsavedChanges: true))
        #expect(!SavePolicy.shouldAutosave(saveAutomatically: false, hasUnsavedChanges: false))
    }

    @Test func closeAsksOnlyWhenOffAndEdited() {
        #expect(SavePolicy.onClose(saveAutomatically: false, hasUnsavedChanges: true) == .ask)
        #expect(SavePolicy.onClose(saveAutomatically: false, hasUnsavedChanges: false) == .close)
        #expect(SavePolicy.onClose(saveAutomatically: true, hasUnsavedChanges: true) == .close)
        #expect(SavePolicy.onClose(saveAutomatically: true, hasUnsavedChanges: false) == .close)
    }

    @Test func saveButtonOnlyWithAutosaveOff() {
        #expect(SavePolicy.showsSaveButton(saveAutomatically: false))
        #expect(!SavePolicy.showsSaveButton(saveAutomatically: true))
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    func set(_ b: Bool) { lock.lock(); v = b; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
}

private final class Synced: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ p: String) { lock.lock(); list.append(p); lock.unlock() }
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return list }
}

/// Counts calls from a @Sendable closure.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}
