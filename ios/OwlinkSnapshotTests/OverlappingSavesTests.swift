#if DEBUG
import XCTest
import UIKit
import CedricCore

/// fable-07: a save that starts while another is writing, and fails, must not leave the
/// document believing the disk holds something it doesn't. Seams (test only): the first write
/// blocks on a semaphore; the encoder throws for any text with the emoji (save 2).
private final class ExpiredFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private final class WriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}

@MainActor
final class OverlappingSavesTests: XCTestCase {
    private func spin(until done: () -> Bool, seconds: TimeInterval = 15) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testAFailedSecondSaveDuringASaveInFlightDoesNotMakeALaterSaveSkipItsWrite() throws {
        struct Unencodable: Error {}
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("orig\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        var live = "A\n"
        doc.currentText = { live }
        doc.testEncodeHook = { t in
            if t.contains("😀") { throw Unencodable() }
            return Data(t.utf8)
        }
        let entered = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
        let counter = WriteCounter()
        let released = ExpiredFlag()
        // Whatever happens, the writer is never left blocked.
        defer { gate.signal(); gate.signal() }
        doc.testBeforeWrite = {
            if counter.next() == 1 {
                entered.signal()
                if gate.wait(timeout: .now() + 10) == .timedOut { released.set() }
            }
        }
        // What the editor does at each onSaved: it clears the recovery copy when nothing is unsaved.
        var clearedWithWrongDisk = 0
        doc.onSaved = {
            if !doc.hasUnsavedChanges, (try? Data(contentsOf: url)) != Data(live.utf8) { clearedWithWrongDisk += 1 }
        }
        // Save 1 (text A) starts writing and is held in the writer.
        doc.text = live
        doc.updateChangeCount(.done)
        var ok1: Bool?
        doc.save(to: url, for: .forOverwriting) { ok1 = $0 }
        var reached = false
        spin { reached = entered.wait(timeout: .now()) == .success; return reached }
        guard reached else {
            XCTFail("write 1 never reached the writer (deadlock or save 1 never started)")
            return
        }
        // Save 2 (text with the emoji) overlaps and fails to encode.
        live = "B😀\n"
        doc.text = live
        doc.updateChangeCount(.done)
        var ok2: Bool?
        doc.save(to: url, for: .forOverwriting) { ok2 = $0 }
        gate.signal()
        spin { ok1 != nil && ok2 != nil }
        if released.isSet { XCTFail("write 1 never released within 10 s: deadlock between save 1 and the overlapping save 2") }
        guard ok1 != nil, ok2 != nil else {
            XCTFail("deadlock: save 1 or save 2 never completed (ok1 \(String(describing: ok1)), ok2 \(String(describing: ok2)))")
            return
        }
        XCTAssertEqual(ok1, true, "save 1")
        XCTAssertEqual(ok2, false, "save 2 can't encode")
        XCTAssertEqual(try Data(contentsOf: url), Data("A\n".utf8), "disk holds save 1's text")
        // The user edits back to text that matches neither: "orig" again, then Saves.
        live = "orig\n"
        doc.text = live
        doc.updateChangeCount(.done)
        var ok3: Bool?
        doc.save(to: url, for: .forOverwriting) { ok3 = $0 }
        spin { ok3 != nil }
        guard ok3 != nil else { XCTFail("deadlock: save 3 never completed"); return }
        XCTAssertEqual(ok3, true, "save 3")
        XCTAssertEqual(try Data(contentsOf: url), Data("orig\n".utf8), "Save wrote the user's text; it did not skip as 'nothing to write'")
        XCTAssertEqual(clearedWithWrongDisk, 0, "the recovery copy was never cleared while the disk held other bytes")
        var closed = false
        doc.close { _ in closed = true }
        spin { closed }
    }

    /// A save queued behind one in flight targets the document's own file. If the file is moved
    /// (Files app) after save 1 has written and before it runs, it must write to the file's NEW place, not the old url.
    /// The move: rename on disk, then presentedItemDidMove(to:), the NSFilePresenter callback
    /// UIDocument uses to update fileURL.
    func testAQueuedSaveFollowsTheFileWhenItIsMovedWhileASaveIsInFlight() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let oldURL = dir.appendingPathComponent("old.txt"), newURL = dir.appendingPathComponent("new.txt")
        try Data("orig\n".utf8).write(to: oldURL)
        let doc = TextDocument(fileURL: oldURL)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        var live = "A\n"
        doc.currentText = { live }
        let entered = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
        let counter = WriteCounter()
        let released = ExpiredFlag()
        defer { gate.signal(); gate.signal() }
        doc.testBeforeWrite = {
            if counter.next() == 1 {
                entered.signal()
                if gate.wait(timeout: .now() + 10) == .timedOut { released.set() }
            }
        }
        doc.text = live
        doc.updateChangeCount(.done)
        var ok1: Bool?
        doc.save(to: oldURL, for: .forOverwriting) { ok1 = $0 }
        var reached = false
        spin { reached = entered.wait(timeout: .now()) == .success; return reached }
        guard reached else { XCTFail("write 1 never reached the writer"); return }
        // Save 2 queues behind save 1.
        live = "B\n"
        doc.text = live
        doc.updateChangeCount(.done)
        var ok2: Bool?
        doc.save(to: oldURL, for: .forOverwriting) { ok2 = $0 }
        // The file is moved after save 1 has written and before save 2 runs (UIDocument's file
        // coordination keeps a move from landing in the middle of a write).
        var movedWith: Data?
        var moveError: Error?
        doc.testBeforeWaitingSaves = {
            doc.testBeforeWaitingSaves = nil   // once: it must not fire again after save 2
            do {
                try FileManager.default.moveItem(at: oldURL, to: newURL)
                movedWith = try Data(contentsOf: newURL)
            } catch { moveError = error }
            doc.presentedItemDidMove(to: newURL)
        }
        gate.signal()
        spin { ok1 != nil && ok2 != nil }
        if released.isSet { XCTFail("write 1 never released within 10 s") }
        guard ok1 != nil, ok2 != nil else { XCTFail("save 1 or save 2 never completed"); return }
        XCTAssertNil(moveError, "the simulated move")
        XCTAssertEqual(doc.fileURL.standardizedFileURL, newURL.standardizedFileURL, "the document follows the move")
        XCTAssertEqual(movedWith, Data("A\n".utf8), "save 1's bytes moved with the file")
        XCTAssertEqual(ok2, true, "save 2")
        XCTAssertEqual(try Data(contentsOf: newURL), Data("B\n".utf8), "save 2's text landed at the new path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path), "nothing was written at the old path")
        var closed = false
        doc.close { _ in closed = true }
        spin { closed }
        try? FileManager.default.removeItem(at: dir)
    }

    /// A Save tapped while an autosave is writing, and another program changed the file: the autosave is
    /// refused, and the Save must be reported as not saved and bring the chooser forward. It was taken for one
    /// of UIKit's autosaves, so it said "saved" with the text only in the window.
    func testASaveTappedDuringARefusedAutosaveIsNotReportedAsSaved() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("orig\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        doc.saveAutomatically = { true }
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        doc.currentText = { "mine\n" }
        let entered = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
        let released = ExpiredFlag()
        defer { gate.signal(); gate.signal() }
        // Runs before the look at the disk (testBeforeWrite comes after it); false: the write goes on.
        doc.testFailWrite = { n in
            if n == 1 {
                entered.signal()
                if gate.wait(timeout: .now() + 10) == .timedOut { released.set() }
            }
            return false
        }
        var choosers = 0
        doc.onSaveHeldForConflict = { choosers += 1 }
        doc.text = "mine\n"
        doc.updateChangeCount(.done)
        var auto: Bool?
        doc.autosave { auto = $0 }
        var reached = false
        spin { reached = entered.wait(timeout: .now()) == .success; return reached }
        guard reached else { XCTFail("the autosave never reached the writer"); return }
        // Another program writes, without coordination, while the autosave is held; then Save is tapped.
        try Data("theirs, and longer\n".utf8).write(to: url)
        var tapped: Bool?
        doc.saveByHand { tapped = $0 }
        gate.signal()
        spin { auto != nil && tapped != nil }
        spin(until: { choosers > 0 }, seconds: 2)
        XCTAssertFalse(released.isSet, "the writer was released in time")
        XCTAssertTrue(doc.externalChangePending, "the other version waits for a choice")
        XCTAssertEqual(try Data(contentsOf: url), Data("theirs, and longer\n".utf8), "nothing was written over it")
        XCTAssertEqual(tapped, false, "the Save says it did not save")
        XCTAssertEqual(choosers, 1, "and brings Keep Mine / Use Theirs forward")
        doc.closeWithoutSaving = true
        var closed = false
        doc.close { _ in closed = true }
        spin { closed }
        try? FileManager.default.removeItem(at: url)
    }
}
#endif
