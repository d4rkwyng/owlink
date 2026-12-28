import XCTest
import UIKit
import CedricCore

/// iPhone/iPad recovery drafts, saves and iCloud conflicts (batch C, fix/ios-drafts-10):
/// astra-12/553 (Keep Both), 51 (autosave under the chooser), 553 (backup disclosure),
/// 188/450 (a close deletes another draft), 550 (retry after a failed second save),
/// 547 (Undo after a canonically-equal Replace All).
@MainActor
final class IOSDraftsTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var cleanup: [() -> Void] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        cleanup.forEach { $0() }
        cleanup = []
    }

    private func spin(until done: () -> Bool, seconds: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func tempFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(text.utf8).write(to: url)
        cleanup.append { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func openDocument(_ text: String) throws -> (TextDocument, URL) {
        let url = try tempFile(text)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        cleanup.append { doc.close(completionHandler: nil) }
        return (doc, url)
    }

    // MARK: astra-12, astra-553: Keep Both while another version arrives

    /// FIX: a version that arrived after the chooser was built stops the choice
    /// before anything is removed; the caller asks again with every version.
    func testKeepBothRefusesWhenAnotherVersionArrivedMeanwhile() throws {
        let (doc, url) = try openDocument("mine\n")
        let resolver = ConflictResolver(document: doc)
        let late = FileManager.default.temporaryDirectory.appendingPathComponent("late-version-" + UUID().uuidString)
        resolver.currentOthers = { _ in [late] }
        var result: Result<String?, ConflictResolver.Failure>?
        resolver.resolve(.keepBoth, ConflictResolver.Versions(current: nil, others: [])) { result = $0 }
        spin { result != nil }
        guard case .failure(.versionsChanged)? = result else {
            return XCTFail("expected versionsChanged, got \(String(describing: result)) for \(url.lastPathComponent)")
        }
    }

    /// GUARD: with no new version the choice goes through.
    func testKeepBothGoesThroughWhenNothingArrived() throws {
        let (doc, _) = try openDocument("mine\n")
        let resolver = ConflictResolver(document: doc)
        resolver.currentOthers = { _ in [] }
        var result: Result<String?, ConflictResolver.Failure>?
        resolver.resolve(.keepBoth, ConflictResolver.Versions(current: nil, others: [])) { result = $0 }
        spin { result != nil }
        guard case .success? = result else { return XCTFail("expected success, got \(String(describing: result))") }
    }

    // MARK: astra-58: no copy could be made, then the conflict was settled elsewhere

    /// FIX: the text stayed read-only until the document was closed.
    func testTheTextIsEditableAgainOnceAConflictThatCouldNotBeCopiedIsSettled() throws {
        let (doc, _) = try openDocument("mine\n")
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        XCTAssertTrue(editor.editGate.isEditable)

        editor.conflictResolver = ConflictResolver(document: doc)
        editor.setEditLock(.conflict, true)
        // GUARD: while the versions are being copied or the choice is up, a state change unlocks nothing.
        editor.documentStateChanged()
        XCTAssertFalse(editor.editGate.isEditable)
        XCTAssertNotNil(editor.conflictResolver)

        editor.conflictNotBackedUp(.noCopy("too large"))
        XCTAssertFalse(editor.editGate.isEditable, "still in conflict: read-only")
        // The document is no longer in conflict (it never was here).
        editor.documentStateChanged()
        XCTAssertTrue(editor.editGate.isEditable, "settled elsewhere: editable again")
        XCTAssertNil(editor.conflictResolver, "the next conflict is asked about")
    }

    // MARK: astra-692: check + removeOtherVersions inside one coordinated write

    /// FIX: a version arriving via a concurrent coordinated writer before removeOtherVersions
    /// acquires its coordinated write aborts with .versionsChanged and never calls removeOtherVersions.
    func testConflictResolutionWaitsForCoordinatedWriteAndAbortsWhenVersionArrives() throws {
        for choice in [ConflictResolution.Choice.keepThis, .keepBoth, .keepOther] {
            let (doc, url) = try openDocument("mine\n")
            let resolver = ConflictResolver(document: doc)
            let lock = NSLock()
            var lateVersions: [URL] = []
            var removedCount = 0
            var writerEntered = false
            let releaseWriter = DispatchSemaphore(value: 0)
            let lateURL = FileManager.default.temporaryDirectory.appendingPathComponent("late-(UUID().uuidString)")

            resolver.currentOthers = { _ in
                lock.lock(); defer { lock.unlock() }
                return lateVersions
            }
            resolver.removeOtherVersions = { _ in
                lock.lock(); removedCount += 1; lock.unlock()
            }

            // Hold a coordinated write on the file while resolve() begins.
            // Spin the main run loop so UIDocument (a file presenter) can relinquish cleanly.
            DispatchQueue.global(qos: .userInitiated).async {
                var coordError: NSError?
                NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { _ in
                    lock.lock(); writerEntered = true; lock.unlock()
                    _ = releaseWriter.wait(timeout: .now() + 5)
                    lock.lock(); lateVersions = [lateURL]; lock.unlock()
                }
            }
            spin(until: { lock.lock(); defer { lock.unlock() }; return writerEntered }, seconds: 5)
            lock.lock(); let entered = writerEntered; lock.unlock()
            XCTAssertTrue(entered, "coordinated writer should enter")

            var result: Result<String?, ConflictResolver.Failure>?
            resolver.resolve(choice, ConflictResolver.Versions(current: nil, others: [])) { result = $0 }
            // Give resolve() time to pass the initial check and block on NSFileCoordinator.
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            XCTAssertNil(result, "resolve should wait for the coordinated write to finish")
            releaseWriter.signal()

            spin { result != nil }
            guard case .failure(.versionsChanged)? = result else {
                return XCTFail("expected versionsChanged for (choice), got (String(describing: result))")
            }
            lock.lock(); let removed = removedCount; lock.unlock()
            XCTAssertEqual(removed, 0, "removeOtherVersions must not run after a late version arrived ((choice))")
        }
    }

    /// FIX: removeOtherVersions runs while holding an NSFileCoordinator write lock on the document URL,
    /// so no concurrent coordinated writer can interleave a new version during removal.
    func testRemoveOtherVersionsRunsInsideCoordinatedWrite() throws {
        let (doc, url) = try openDocument("mine\n")
        let resolver = ConflictResolver(document: doc)
        let lock = NSLock()
        var competingWriterEnteredEarly = false
        var competingFinished = false

        resolver.currentOthers = { _ in [] }
        resolver.removeOtherVersions = { target in
            // Attempt a competing coordinated write on another queue while removeOtherVersions is executing.
            let started = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                started.signal()
                var coordError: NSError?
                NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forReplacing, error: &coordError) { _ in
                    lock.lock()
                    competingWriterEnteredEarly = true
                    lock.unlock()
                }
                lock.lock(); competingFinished = true; lock.unlock()
            }
            _ = started.wait(timeout: .now() + 2)
            // Hold the removal briefly so an uncoordinated removal would let the competing writer in immediately.
            Thread.sleep(forTimeInterval: 0.25)
            lock.lock()
            let early = competingWriterEnteredEarly
            lock.unlock()
            XCTAssertFalse(early, "competing coordinated write must be blocked while removeOtherVersions holds the lock")
        }

        var result: Result<String?, ConflictResolver.Failure>?
        resolver.resolve(.keepThis, ConflictResolver.Versions(current: nil, others: [])) { result = $0 }
        spin { result != nil }
        guard case .success? = result else {
            return XCTFail("expected success, got (String(describing: result))")
        }
        // Spin main run loop so UIDocument can relinquish to the competing writer after resolve() releases the lock.
        spin(until: { lock.lock(); defer { lock.unlock() }; return competingFinished }, seconds: 5)
        lock.lock(); let finished = competingFinished; lock.unlock()
        XCTAssertTrue(finished, "competing writer completes once removal releases lock")
    }

    // MARK: astra-51: autosave while Keep Mine / Use Theirs is up

    private func documentWithPendingChooser() throws -> (TextDocument, URL) {
        let (doc, url) = try openDocument("theirs\n")
        var text = "mine\n"
        doc.currentText = { text }
        doc.saveAutomatically = { true }
        doc.updateChangeCount(.done)
        text = "mine\n"
        var asked = false
        doc.onExternalChange = { asked = true }
        // The file changed elsewhere while there are unsaved edits.
        doc.revert(toContentsOf: url, completionHandler: nil)
        spin { asked }
        XCTAssertTrue(asked)
        XCTAssertTrue(doc.externalChangePending)
        return (doc, url)
    }

    /// FIX: autosave must not write while the chooser is up.
    func testAutosaveWritesNothingWhileTheChooserIsUp() throws {
        let (doc, url) = try documentWithPendingChooser()
        var done = false
        doc.autosave { _ in done = true }
        spin { done }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "theirs\n", "the other app's text is still the file")
    }

    /// GUARD: after Keep Mine, autosave writes the kept text.
    func testAutosaveWritesAfterKeepMine() throws {
        let (doc, url) = try documentWithPendingChooser()
        doc.keepMineAfterExternalChange()
        var done = false
        doc.autosave { _ in done = true }
        spin { done }
        spin(until: { (try? String(contentsOf: url, encoding: .utf8)) == "mine\n" }, seconds: 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "mine\n")
    }

    // MARK: astra-621: Keep Mine after a second external change

    /// The chooser is up for "theirs"; the file changes again (`atomic`: replaced, as iCloud does);
    /// Keep Mine saves. Returns the bytes of every safety copy kept for the document afterwards.
    private func keepMineAfterSecondExternalChange(atomic: Bool) throws -> (file: String, copies: [String]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owl-621-" + UUID().uuidString)
        let original = SaveSafetyStores.copies
        SaveSafetyStores.copies = SafetyCopyStore(directory: folder.appendingPathComponent("copies"))
        cleanup.append { SaveSafetyStores.copies = original; try? FileManager.default.removeItem(at: folder) }
        let (doc, url) = try documentWithPendingChooser()
        // A second change arrives while the chooser is up: this version was never copied by anyone.
        try Data("second external version\n".utf8).write(to: url, options: atomic ? .atomic : [])
        var second = false
        doc.revert(toContentsOf: url) { _ in second = true }
        spin { second }
        XCTAssertTrue(doc.externalChangePending, "still asking")
        doc.keepMineAfterExternalChange()
        var done = false
        doc.autosave { _ in done = true }
        spin { done }
        spin(until: { (try? String(contentsOf: url, encoding: .utf8)) == "mine\n" }, seconds: 5)
        SaveSafetyStores.flush()
        let copies = SaveSafetyStores.copies.all().compactMap { SaveSafetyStores.copies.data(for: $0) }
            .map { String(decoding: $0, as: UTF8.self) }
        return (try String(contentsOf: url, encoding: .utf8), copies)
    }

    /// FIX: Keep Mine replaces the file; the version on disk at that moment (the second one) is copied first.
    func testKeepMineCopiesASecondExternalVersionBeforeOverwriting() throws {
        let r = try keepMineAfterSecondExternalChange(atomic: false)
        XCTAssertEqual(r.file, "mine\n", "Keep Mine wrote the kept text")
        XCTAssertTrue(r.copies.contains("second external version\n"), "the overwritten version has a copy: \(r.copies)")
    }

    /// FIX: the same when the second change replaced the file atomically (new inode).
    func testKeepMineCopiesAnAtomicallyReplacedSecondVersionBeforeOverwriting() throws {
        let r = try keepMineAfterSecondExternalChange(atomic: true)
        XCTAssertEqual(r.file, "mine\n", "Keep Mine wrote the kept text")
        XCTAssertTrue(r.copies.contains("second external version\n"), "the overwritten version has a copy: \(r.copies)")
    }

    // MARK: astra-621 (extended): Keep Mine with no confirmed copy of the version on disk aborts the save

    private enum NoCopyRoute { case grewPastTheCap, readFails, keepThrows }

    /// The chooser is up; `route` makes the copy of the file's current version impossible; Keep Mine, then a save.
    /// Returns the disk bytes afterwards, whether the save reported failure, how often the chooser was asked,
    /// and whether the choice is pending again.
    private func keepMineWithNoCopy(_ route: NoCopyRoute, declineCopy: Bool = false)
        throws -> (disk: Data, expected: Data, saveOK: Bool?, asked: Int, pending: Bool) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owl-621b-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = SaveSafetyStores.copies
        cleanup.append { SaveSafetyStores.copies = original; try? FileManager.default.removeItem(at: folder) }
        SaveSafetyStores.copies = SafetyCopyStore(directory: folder.appendingPathComponent("copies"), maxBytes: 64)
        let (doc, url) = try documentWithPendingChooser()
        var asked = 0
        doc.onExternalChange = { asked += 1 }
        var expected = Data("second external version\n".utf8)
        switch route {
        case .grewPastTheCap:
            expected = Data(String(repeating: "grown past the cap ", count: 20).utf8)
            try expected.write(to: url)
        case .readFails:
            try expected.write(to: url)
            XCTAssertEqual(chmod(url.path, 0), 0)
            cleanup.append { chmod(url.path, 0o644) }
        case .keepThrows:
            try expected.write(to: url)
            // The copies folder cannot be made: a file sits where it should go.
            let blocker = folder.appendingPathComponent("blocker")
            try Data("x".utf8).write(to: blocker)
            SaveSafetyStores.copies = SafetyCopyStore(directory: blocker.appendingPathComponent("copies"), maxBytes: 64)
        }
        doc.keepMineAfterExternalChange(copyDeclined: declineCopy)
        var result: Bool?
        doc.save(to: url, for: .forOverwriting) { result = $0 }
        spin(until: { result != nil }, seconds: 5)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        SaveSafetyStores.flush()
        chmod(url.path, 0o644)
        return (try Data(contentsOf: url), expected, result, asked, doc.externalChangePending)
    }

    private func assertAborted(_ r: (disk: Data, expected: Data, saveOK: Bool?, asked: Int, pending: Bool),
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.disk, r.expected, "the file on disk is unchanged", file: file, line: line)
        XCTAssertEqual(r.saveOK, false, "the save was refused", file: file, line: line)
        XCTAssertTrue(r.pending, "the choice is asked again", file: file, line: line)
        XCTAssertEqual(r.asked, 1, "the chooser was raised again", file: file, line: line)
    }

    /// astra-305: Keep Both saved one version beside the file, failed on the
    /// next and was tried again: the first was saved a second time.
    func testRetryingKeepBothDoesNotSaveAVersionTwice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owl-305-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cleanup.append { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notes.txt")
        try Data("mine\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        let versions = folder.appendingPathComponent("versions")
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        let first = versions.appendingPathComponent("1"), second = versions.appendingPathComponent("2")
        try Data("first\n".utf8).write(to: first)
        let others = [(url: first, date: Date(timeIntervalSince1970: 1_000)), (url: second, date: Date(timeIntervalSince1970: 1_000))]
        var saved: [String: String] = [:]
        XCTAssertThrowsError(try ConflictResolver.saveOthers(others, beside: url, saved: &saved, presenter: doc), "the second can't be read")
        try Data("second\n".utf8).write(to: second)
        let name = try ConflictResolver.saveOthers(others, beside: url, saved: &saved, presenter: doc)
        func copies() throws -> [String] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
                .filter { $0.lastPathComponent.contains("conflict") }.map { try String(contentsOf: $0, encoding: .utf8) }.sorted()
        }
        XCTAssertEqual(try copies(), ["first\n", "second\n"])
        XCTAssertEqual(name, saved[second.path])

        // A copy changed or deleted since is not that version any more: it is saved again.
        try Data("edited\n".utf8).write(to: folder.appendingPathComponent(try XCTUnwrap(saved[first.path])))
        _ = try ConflictResolver.saveOthers(others, beside: url, saved: &saved, presenter: doc)
        XCTAssertEqual(try copies(), ["edited\n", "first\n", "second\n"])
    }

    /// FIX route 1: after the chooser, the file grows past the copy cap; Keep Mine must not overwrite it uncopied.
    func testKeepMineAbortsWhenTheFileGrewPastTheCopyCap() throws {
        assertAborted(try keepMineWithNoCopy(.grewPastTheCap))
    }

    /// FIX route 2: the file can be seen but not read; Keep Mine must not overwrite it uncopied.
    func testKeepMineAbortsWhenTheFileCannotBeRead() throws {
        assertAborted(try keepMineWithNoCopy(.readFails))
    }

    /// FIX route 3: the copy cannot be written (keep throws); Keep Mine must not overwrite it uncopied.
    func testKeepMineAbortsWhenTheCopyCannotBeWritten() throws {
        assertAborted(try keepMineWithNoCopy(.keepThrows))
    }

    // MARK: astra-836: the silent-autosave-failure report must not fire where another prompt already speaks

    /// GUARD (`!externalChangePending` in TextDocument.reportAutosaveFailureIfSilent): Keep Mine's autosave aborts
    /// because the file grew past the copy cap, so the choice is pending again and the chooser is asked again. That
    /// is not a failed save to report (no strip, so no "isn't saved" prompt on Close), and the chooser's other
    /// option still works: Use Theirs reloads the other version.
    func testAbortedKeepMineIsNotReportedAsAFailedSaveAndUseTheirsStillWorks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owl-836a-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = SaveSafetyStores.copies
        cleanup.append { SaveSafetyStores.copies = original; try? FileManager.default.removeItem(at: folder) }
        SaveSafetyStores.copies = SafetyCopyStore(directory: folder.appendingPathComponent("copies"), maxBytes: 64)
        let (doc, url) = try documentWithPendingChooser()
        var asked = 0, failures = 0
        doc.onExternalChange = { asked += 1 }
        doc.onSaveError = { if $0 is TextDocument.SaveFailure { failures += 1 } }
        let theirs = String(repeating: "grown past the cap ", count: 20)
        try Data(theirs.utf8).write(to: url)
        doc.keepMineAfterExternalChange()   // autosaves: the copy cannot be made, so nothing is written
        spin(until: { asked == 1 }, seconds: 8)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(asked, 1, "the chooser is asked again")
        XCTAssertTrue(doc.externalChangePending, "the choice is pending again")
        XCTAssertEqual(failures, 0, "an aborted Keep Mine is not reported as a failed save")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), theirs, "nothing was written over the other version")
        var reloaded: Bool?
        doc.revertAfterChoice { reloaded = $0 }
        spin(until: { reloaded != nil }, seconds: 8)
        XCTAssertEqual(reloaded, true, "Use Theirs reloads")
        XCTAssertEqual(doc.text, theirs, "Use Theirs shows the other version")
        XCTAssertFalse(doc.externalChangePending)
        XCTAssertEqual(failures, 0, "still no failed-save report after Use Theirs")
    }

    /// GUARD (`!closeWithoutSaving`): a silent autosave failure on a document with unsaved text is reported (control, one
    /// document), except once the person chose Close from the "isn't saved" prompt (a second document with
    /// `closeWithoutSaving` set): closing must not complain again. Drives `reportAutosaveFailureIfSilent` directly
    /// (visibility only: UIKit's silent `ok == false` is not reproducible in-process on a file we can chmod).
    func testSilentAutosaveFailureIsReportedUnlessTheCloseWithoutSavingWasChosen() throws {
        func unsavedDocument() throws -> (TextDocument, () -> Int) {
            let (doc, _) = try openDocument("theirs\n")
            doc.currentText = { "mine\n" }
            doc.updateChangeCount(.done)
            XCTAssertTrue(doc.hasUnsavedChanges)
            var failures = 0
            doc.onSaveError = { if $0 is TextDocument.SaveFailure { failures += 1 } }
            return (doc, { failures })
        }
        let (a, aFailures) = try unsavedDocument()
        a.reportAutosaveFailureIfSilent()
        XCTAssertEqual(aFailures(), 1, "control: the silent failure with unsaved text is reported")
        let (b, bFailures) = try unsavedDocument()
        b.closeWithoutSaving = true
        b.reportAutosaveFailureIfSilent()
        XCTAssertEqual(bFailures(), 0, "after Close was chosen from the prompt, nothing is reported")
        // GUARD: nothing unsaved, nothing to report.
        let (c, cFailures) = try unsavedDocument()
        c.updateChangeCount(.cleared)
        c.reportAutosaveFailureIfSilent()
        XCTAssertEqual(cFailures(), 0, "a clean document reports nothing")
    }

    /// GUARD: the person was told no copy exists (the alert's "couldn't keep a copy" wording) and chose Keep Mine anyway:
    /// the save goes through.
    func testKeepMineGoesThroughWhenTheCopyWasDeclinedKnowingly() throws {
        // What the person reads before choosing Keep Mine (EditorViewController+SaveFiles.swift externalChangeMessage):
        // that no copy of the other version will be kept.
        let wording = EditorViewController.externalChangeMessage(unsavedKept: true, diskKept: false)
        XCTAssertTrue(wording.contains("Keep Mine would replace it with no copy anywhere"), wording)
        XCTAssertFalse(wording.contains("Both are kept"), wording)
        let r = try keepMineWithNoCopy(.keepThrows, declineCopy: true)
        XCTAssertEqual(r.saveOK, true)
        XCTAssertEqual(String(decoding: r.disk, as: UTF8.self), "mine\n")
        XCTAssertTrue(SaveSafetyStores.copies.all().isEmpty, "no copy of the other version was kept, as the wording said")
    }

    // MARK: astra-553: the alert must not promise a copy that wasn't made

    /// FIX
    func testChooserDoesNotPromiseACopyOfTheOtherVersionThatFailed() {
        let kept = EditorViewController.externalChangeMessage(unsavedKept: true, diskKept: true)
        let failed = EditorViewController.externalChangeMessage(unsavedKept: true, diskKept: false)
        XCTAssertNotEqual(kept, failed)
        XCTAssertFalse(failed.contains("Both are kept"), failed)
        XCTAssertTrue(failed.contains("no copy") || failed.contains("couldn’t"), failed)
    }

    /// GUARD
    func testChooserSaysBothAreKeptWhenBothWere() {
        XCTAssertTrue(EditorViewController.externalChangeMessage(unsavedKept: true, diskKept: true).contains("Both are kept"))
    }

    // MARK: astra-611: all four copy outcomes

    /// FIX: when the other version was not copied, no combination says both are kept, and each says it was not copied.
    func testChooserMessageNeverClaimsOtherVersionKeptWhenDiskCopyFailed() {
        for unsavedKept in [true, false] {
            let m = EditorViewController.externalChangeMessage(unsavedKept: unsavedKept, diskKept: false)
            XCTAssertFalse(m.contains("Both are kept"), m)
            XCTAssertFalse(m.contains("other one, which is kept in Restore Previous Version"), m)
            XCTAssertTrue(m.contains("couldn’t keep a copy"), m)
            XCTAssertTrue(m.contains("no copy anywhere"), m)
        }
    }

    /// GUARD: when the other version was copied, the alert keeps saying it is in Restore Previous Version.
    func testChooserMessageSaysOtherVersionKeptWhenDiskCopyWorked() {
        XCTAssertTrue(EditorViewController.externalChangeMessage(unsavedKept: true, diskKept: true)
            .contains("Both are kept in Restore Previous Version"))
        XCTAssertTrue(EditorViewController.externalChangeMessage(unsavedKept: false, diskKept: true)
            .contains("the other one, which is kept in Restore Previous Version"))
    }

    /// GUARD: the UI-gate seam is off unless asked for exactly.
    func testForceKeepDiskFailureSeamNeedsTheArgument() {
        XCTAssertFalse(DocumentCopies.forceKeepDiskFailure([]))
        XCTAssertFalse(DocumentCopies.forceKeepDiskFailure(["-OwlinkForceKeepDiskFailure", "NO"]))
        XCTAssertTrue(DocumentCopies.forceKeepDiskFailure(["-OwlinkForceKeepDiskFailure", "YES"]))
    }

    // MARK: astra-188, astra-450: a close deletes another draft

    private func draft(for path: String, text: String) -> RecoveryRecord {
        RecoveryRecord(documentPath: path, displayName: "x.txt", bookmark: nil, savedAt: Date(), text: text,
                       encoding: .utf8, lineEnding: .lf)
    }

    /// FIX: a clean document that never wrote a draft doesn't delete the one under its path.
    func testCleanCloseKeepsADraftItDidNotWrite() throws {
        let (doc, _) = try openDocument("clean\n")
        let path = doc.recoveryPath
        try SaveSafetyStores.recovery.write(draft(for: path, text: "someone else's draft"))
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: path) }
        let writer = RecoveryWriter(document: doc, snapshot: { "" })
        writer.stop(keepingCopy: false)
        SaveSafetyStores.flush()
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: path)?.text, "someone else's draft")
    }

    /// GUARD: a writer that wrote a draft removes it on a clean close.
    func testCloseRemovesTheDraftTheWriterWrote() throws {
        let (doc, _) = try openDocument("clean\n")
        let path = doc.recoveryPath
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: path) }
        doc.currentText = { "edited\n" }
        doc.updateChangeCount(.done)
        let writer = RecoveryWriter(document: doc, snapshot: { "edited\n" })
        writer.writeNow()
        SaveSafetyStores.flush()
        XCTAssertNotNil(SaveSafetyStores.recovery.read(documentPath: path), "the writer wrote its draft")
        writer.stop(keepingCopy: false)
        SaveSafetyStores.flush()
        XCTAssertNil(SaveSafetyStores.recovery.read(documentPath: path))
    }

    /// FIX: window A's clean close must not delete the newer draft window B wrote for the same path.
    func testCloseKeepsANewerDraftAnotherWindowWrote() throws {
        let (doc, _) = try openDocument("clean\n")
        let path = doc.recoveryPath
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: path) }
        doc.currentText = { "edited\n" }
        doc.updateChangeCount(.done)
        let a = RecoveryWriter(document: doc, snapshot: { "A text" }, now: { Date(timeIntervalSince1970: 1_000) })
        let b = RecoveryWriter(document: doc, snapshot: { "B text, newer" }, now: { Date(timeIntervalSince1970: 2_000) })
        a.writeNow()
        SaveSafetyStores.flush()
        b.writeNow()
        SaveSafetyStores.flush()
        a.stop(keepingCopy: false)
        SaveSafetyStores.flush()
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: path)?.text, "B text, newer")
    }

    // MARK: astra-647: reopen with a draft older than the rewritten file

    /// FIX: a crash draft, the file rewritten later with other text, then the reopen the scene delegate runs:
    /// the editor starts in the offer state with the draft, and the stored record is intact until a choice.
    /// Pins the reopen decision (`EditorViewController.reopenRecovery`, the one call SceneDelegate makes) and the
    /// record; the offer alert itself is not driven here.
    func testReopenOffersADraftOlderThanTheRewrittenFile() throws {
        let (doc, url) = try openDocument("file rewritten elsewhere\n")
        let path = doc.recoveryPath
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: path) }
        var d = draft(for: path, text: "my unsaved draft\n")
        // The draft was made for this very file (astra-878: a record with no identity is not offered at reopen).
        d.fileIdentity = RecoveryRecord.identity(of: url)
        d.savedAt = Date(timeIntervalSinceNow: -3600)
        try SaveSafetyStores.recovery.write(d)
        let recovery = EditorViewController.reopenRecovery(for: doc, recovered: nil)
        guard case .offer(let offered)? = recovery else { return XCTFail("expected an offer, got \(String(describing: recovery))") }
        XCTAssertEqual(offered.text, "my unsaved draft\n")
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: path)?.text, "my unsaved draft\n", "intact before any choice")
    }

    /// astra-878, FIX: a draft with no identity (an older build's) is not offered at reopen for the file at its path,
    /// and stays stored (the launch scan offers its text for Copy Text).
    func testReopenDoesNotOfferADraftWithNoIdentityOrBookmark() throws {
        let (doc, _) = try openDocument("a different file\n")
        let path = doc.recoveryPath
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: path) }
        var d = draft(for: path, text: "legacy draft\n")
        d.savedAt = Date(timeIntervalSinceNow: -3600)
        try SaveSafetyStores.recovery.write(d)
        XCTAssertNil(EditorViewController.reopenRecovery(for: doc, recovered: nil))
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: path)?.text, "legacy draft\n", "kept")
    }

    // MARK: astra-550: Retry after a failed second save

    private func saveBoth(_ doc: TextDocument, first: String, second: String, failSecondWrite: Bool) -> (Bool?, Bool?) {
        var text = first
        doc.currentText = { text }
        doc.updateChangeCount(.done)
        if failSecondWrite { doc.testFailWrite = { $0 == 2 } }
        var r1: Bool?, r2: Bool?
        doc.save(to: doc.fileURL, for: .forOverwriting) { r1 = $0 }
        text = second
        doc.save(to: doc.fileURL, for: .forOverwriting) { r2 = $0 }
        spin { r1 != nil && r2 != nil }
        return (r1, r2)
    }

    /// FIX: the second write failed; Retry writes the second text.
    func testRetryAfterAFailedSecondSaveWritesTheSecondText() throws {
        let (doc, url) = try openDocument("orig\n")
        let (r1, r2) = saveBoth(doc, first: "one\n", second: "two\n", failSecondWrite: true)
        XCTAssertEqual(r1, true)
        XCTAssertEqual(r2, false, "the second write failed")
        XCTAssertTrue(doc.hasUnsavedChanges, "the text is still unsaved")
        doc.testFailWrite = nil
        var retried: Bool?
        doc.save(to: doc.fileURL, for: .forOverwriting) { retried = $0 }
        spin { retried != nil }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "two\n", "Retry wrote the text the failed save was for")
    }

    /// GUARD: two saves that both succeed leave the second text on disk.
    func testTwoOverlappingSavesBothSucceed() throws {
        let (doc, url) = try openDocument("orig\n")
        let (r1, r2) = saveBoth(doc, first: "one\n", second: "two\n", failSecondWrite: false)
        XCTAssertEqual(r1, true)
        XCTAssertEqual(r2, true)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "two\n")
    }

    // MARK: astra-547: Undo after a canonically-equal Replace All

    private func editor(text: String) throws -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        try doc.load(fromContents: Data(text.utf8), ofType: nil)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// FIX: precomposed "é" replaced by "e" + combining acute (equal as Swift strings, not as UTF-16):
    /// the replacement happens, and Undo puts the original back without eating "X".
    func testUndoOfCanonicallyEqualReplacementKeepsTheNextCharacter() throws {
        let original = "\u{E9}X"
        let editor = try editor(text: original)
        let ok = editor.applyTextEdits([(NSRange(location: 0, length: 1), "e\u{301}")], selection: NSRange(location: 2, length: 0),
                                       actionName: "Replace All")
        XCTAssertTrue(ok)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(Array(editor.textView.text.utf16), Array(original.utf16))
    }

    /// GUARD: an ordinary replacement undoes cleanly.
    func testUndoOfOrdinaryReplacement() throws {
        let editor = try editor(text: "abcX")
        XCTAssertTrue(editor.applyTextEdits([(NSRange(location: 0, length: 3), "Z")], selection: NSRange(location: 1, length: 0),
                                            actionName: "Replace All"))
        XCTAssertEqual(editor.textView.text, "ZX")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "abcX")
    }

    // MARK: astra-771: closing an iPad window right after typing

    /// A window's root that "presents" the editor's navigation controller, as the browser does.
    private final class CloseRoot: UIViewController {
        var shown: UIViewController?
        override var presentedViewController: UIViewController? { shown }
    }

    /// What the store and the file hold once the real scene close has run and the queues have drained.
    private struct CloseOutcome { var record: String?; var file: String }

    /// Opens a real document on a temp file with Save Automatically off (or on), types edit 1 (its recovery record is
    /// written at once) and edit 2 inside the 3 s throttle, optionally lets the throttle pass, then runs the scene
    /// delegate's close (`windowGone`, all `sceneDidDisconnect` does; a test host has no UIScene), releases the editor (UIKit keeps the document object alive after typing), and waits up to 5 s for any pending
    /// write to land.
    private func closeTheWindow(afterThrottle: Bool, saveAutomatically: Bool = false) throws -> CloseOutcome {
        let saveSetting = AppSettings.defaults.object(forKey: AppSettings.Key.saveAutomatically)
        AppSettings.saveAutomatically = saveAutomatically
        cleanup.append {
            if let saveSetting { AppSettings.defaults.set(saveSetting, forKey: AppSettings.Key.saveAutomatically) }
            else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.saveAutomatically) }
        }
        let url = try tempFile("start\n")
        let path = url.standardizedFileURL.path
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: path) }
        var delegate: SceneDelegate? = SceneDelegate()
        var window: UIWindow? = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        weak var weakEditor: EditorViewController?
        autoreleasepool {
            var doc: TextDocument? = TextDocument(fileURL: url)
            var opened: Bool?
            doc?.open { opened = $0 }
            spin { opened != nil }
            XCTAssertEqual(opened, true)
            var editor: EditorViewController? = EditorViewController(document: doc!, readModeOnOpen: false)
            weakEditor = editor
            let nav = UINavigationController(rootViewController: editor!)
            let root = CloseRoot()
            root.shown = nav
            window?.rootViewController = root
            window?.makeKeyAndVisible()
            window?.layoutIfNeeded()
            delegate?.window = window
            editor?.loadViewIfNeeded()
            editor?.replaceAllText(with: "start\nedit one\n")
            SaveSafetyStores.flush()
            XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: path)?.text, "start\nedit one\n",
                           "edit 1's record is written at once")
            if afterThrottle {
                // The control: the throttle passes before edit 2, so its write goes straight out.
                RunLoop.main.run(until: Date().addingTimeInterval(3.5))
            }
            editor?.replaceAllText(with: "start\nedit one\nedit two\n")
            if !afterThrottle {
                XCTAssertTrue(editor?.recoveryWriter.isWaiting == true, "edit 2 waits on the throttle")
            }
            // The close: the scene goes, then its editor is released.
            delegate?.windowGone(sessionID: UUID().uuidString)
            window?.isHidden = true
            window?.rootViewController = nil
            nav.viewControllers = []
            root.shown = nil
            editor = nil
            doc = nil
        }
        delegate = nil
        window = nil
        // Let the run loop and the recovery queue drain so any pending write would land.
        spin(until: { weakEditor == nil }, seconds: 5)
        XCTAssertNil(weakEditor, "the editor was released")
        RunLoop.main.run(until: Date().addingTimeInterval(5))
        SaveSafetyStores.flush()
        return CloseOutcome(record: SaveSafetyStores.recovery.read(documentPath: path)?.text,
                            file: (try? String(contentsOf: url, encoding: .utf8)) ?? "")
    }

    /// FIX (Save Automatically off): edit 2 typed inside the throttle window is in the recovery record after the
    /// window closes, and the file is untouched ("start\n": the person chose not to have it written). On main the
    /// record holds only edit 1 and the file holds neither: real loss.
    func testClosingTheWindowKeepsTheEditWaitingOnTheThrottle() throws {
        let out = try closeTheWindow(afterThrottle: false)
        XCTAssertEqual(out.file, "start\n", "Save Automatically is off: the file is not written")
        XCTAssertTrue(out.record?.contains("edit two") == true,
                      "edit 2 lost: record=\(String(describing: out.record).debugDescription) file=\(out.file.debugDescription)")
    }

    /// FIX (Save Automatically on): the window close saves the file too, and the record has edit 2.
    func testClosingTheWindowSavesTheFileWhenSaveAutomaticallyIsOn() throws {
        let out = try closeTheWindow(afterThrottle: false, saveAutomatically: true)
        XCTAssertTrue(out.record?.contains("edit two") == true,
                      "record lacks edit 2: record=\(String(describing: out.record).debugDescription)")
        XCTAssertTrue(out.file.contains("edit two"),
                      "file lacks edit 2: record=\(String(describing: out.record).debugDescription) file=\(out.file.debugDescription)")
    }

    /// astra-56: a file opened from the Files app over a document did
    /// nothing on screen, and was remembered as the one to reopen.
    func testAFileOpenedFromOutsideClosesTheDocumentOnScreenFirst() throws {
        let saveSetting = AppSettings.defaults.object(forKey: AppSettings.Key.saveAutomatically)
        AppSettings.saveAutomatically = true
        cleanup.append {
            if let saveSetting { AppSettings.defaults.set(saveSetting, forKey: AppSettings.Key.saveAutomatically) }
            else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.saveAutomatically) }
        }
        let (doc, url) = try openDocument("first\n")
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path) }
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        let root = CloseRoot()
        root.shown = nav
        editor.loadViewIfNeeded()
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; root.shown = nil; done() }
        editor.replaceAllText(with: "first\nedited\n")

        var opened = 0
        SceneDelegate.openFromOutside(url, over: root) { opened += 1 }
        XCTAssertEqual(opened, 0, "the file already on screen stays as it is")
        XCTAssertFalse(dismissed)

        let second = try tempFile("second\n")
        SceneDelegate.openFromOutside(second, over: root) {
            XCTAssertTrue(dismissed, "opened over the document still on screen")
            opened += 1
        }
        spin { opened > 0 }
        XCTAssertEqual(opened, 1)
        XCTAssertTrue(dismissed)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "first\nedited\n", "the first document was saved")

        // Nothing on screen: it opens at once.
        SceneDelegate.openFromOutside(second, over: root) { opened += 1 }
        XCTAssertEqual(opened, 2)
    }

    /// CONTROL: when the throttle has passed before edit 2, the same close leaves edit 2 in the record, so the
    /// harness reads the real store.
    func testControlEditAfterTheThrottleIsInTheRecordAfterClose() throws {
        let out = try closeTheWindow(afterThrottle: true)
        XCTAssertTrue(out.record?.contains("edit two") == true, "record=\(String(describing: out.record).debugDescription)")
        XCTAssertFalse(out.file.contains("edit two"), "file: \(out.file.debugDescription)")
    }

    // MARK: astra-773: an autosave after the editor is gone

    /// FIX: the editor is released without `flushForWindowClose` or `closeDocument` (UIKit still holds the dirty
    /// document and autosaves it), Save Automatically is on. The document's text callback must not answer ""
    /// for the gone editor: the file is never written empty.
    func testAutosaveAfterTheEditorIsReleasedNeverWritesAnEmptyFile() throws {
        let saveSetting = AppSettings.defaults.object(forKey: AppSettings.Key.saveAutomatically)
        AppSettings.saveAutomatically = true
        cleanup.append {
            if let saveSetting { AppSettings.defaults.set(saveSetting, forKey: AppSettings.Key.saveAutomatically) }
            else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.saveAutomatically) }
        }
        let url = try tempFile("start\n")
        let path = url.standardizedFileURL.path
        cleanup.append { SaveSafetyStores.recovery.clear(documentPath: path) }
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        cleanup.append { doc.close(completionHandler: nil) }
        weak var weakEditor: EditorViewController?
        autoreleasepool {
            let editor = EditorViewController(document: doc, readModeOnOpen: false)
            weakEditor = editor
            editor.loadViewIfNeeded()
            editor.replaceAllText(with: "start\nedit\n")
            XCTAssertTrue(doc.hasUnsavedChanges)
        }
        spin(until: { weakEditor == nil }, seconds: 5)
        XCTAssertNil(weakEditor, "the editor was released")
        var finished: Bool?
        doc.autosave { finished = $0 }
        spin(until: { finished != nil }, seconds: 10)
        XCTAssertNotNil(finished, "autosave finished")
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let file = (try? String(contentsOf: url, encoding: .utf8)) ?? "<unreadable>"
        XCTAssertFalse(file.isEmpty, "autosave after the editor was released wrote an empty file")
        XCTAssertTrue(file.hasPrefix("start"), "file: \(file.debugDescription)")
    }

    // MARK: astra-559/650/647: the alerts for a draft whose file is not at its path

    /// Presents `alert` in a window and returns whether UIKit took it.
    private func present(_ alert: UIAlertController) -> Bool {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        windows.append(window)
        root.present(alert, animated: false)
        spin(until: { root.presentedViewController === alert }, seconds: 3)
        return root.presentedViewController === alert
    }

    private func recordFor(_ url: URL, text: String) -> RecoveryRecord {
        RecoveryRecord(documentPath: url.standardizedFileURL.path, displayName: url.lastPathComponent, bookmark: nil,
                       savedAt: Date(timeIntervalSince1970: 1_700_000_000), text: text, encoding: .utf8, lineEnding: .lf)
    }

    /// FIX (driven): the set-aside draft's alert is built and presented, says whose text it is, and has the three answers.
    func testSetAsideDraftAlertIsShownWithItsWording() throws {
        let url = try tempFile("B\n")
        let d = RecoveryStore.SetAsideDraft(url: url, record: recordFor(url, text: "A's unsaved text"))
        let alert = RecoveryOffer.setAsideAlert(for: d) {}
        XCTAssertTrue(present(alert), "the alert is presented")
        XCTAssertEqual(alert.title, "Unsaved text from a file that was at this path")
        let m = try XCTUnwrap(alert.message)
        XCTAssertTrue(m.hasPrefix("Owlink kept unsaved text from \(url.lastPathComponent) (last copied "), m)
        XCTAssertTrue(m.contains("A different file is there now, so it was not restored into it."), m)
        XCTAssertEqual(alert.actions.map(\.title), ["Discard", "Later", "Copy Text"])
    }

    /// FIX (driven): a file at the path that is not the draft's: the reworded alert; no file there: the old "Couldn’t find".
    func testNotFoundAlertSaysWhetherAFileIsAtThePath() throws {
        let there = try tempFile("another file\n")
        let rewritten = RecoveryOffer.notFoundAlert(for: recordFor(there, text: "x")) {}
        XCTAssertTrue(present(rewritten), "the alert is presented")
        XCTAssertEqual(rewritten.title, "Unsaved text from a file that was at this path")
        XCTAssertTrue(try XCTUnwrap(rewritten.message).hasPrefix("A different file (or a rewritten copy of \(there.lastPathComponent)) is at that path now"))
        XCTAssertEqual(rewritten.actions.map(\.title), ["Discard", "Later", "Copy Text"])

        let gone = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        let missing = RecoveryOffer.notFoundAlert(for: recordFor(gone, text: "x")) {}
        XCTAssertTrue(present(missing), "the alert is presented")
        XCTAssertEqual(missing.title, "Couldn’t find \(gone.lastPathComponent)")
        XCTAssertEqual(missing.message, "Owlink closed with unsaved changes in it. Copy the unsaved text to the clipboard, to paste it into another document?")
    }

    /// astra-831: Copy Text deleted the draft without looking whether the clipboard had the text.
    func testCopyTextKeepsTheDraftWhenTheClipboardDidNotTakeIt() throws {
        let store = SaveSafetyStores.recovery
        let was = RecoveryOffer.writeClipboard
        defer { RecoveryOffer.writeClipboard = was }
        let text = "unsaved \(UUID().uuidString)"
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("\(UUID().uuidString).txt")
        let r = recordFor(url, text: text)
        defer { store.clear(documentPath: r.documentPath) }
        for takes in [false, true] {
            try store.write(r)
            RecoveryOffer.writeClipboard = takes ? was : { _ in }
            let alert = RecoveryOffer.notFoundAlert(for: r) {}
            defer { withExtendedLifetime(alert) {} }
            let copy = try XCTUnwrap(alert.actions.last)
            typealias Handler = @convention(block) (UIAlertAction) -> Void
            unsafeBitCast(try XCTUnwrap(copy.value(forKey: "handler")) as AnyObject, to: Handler.self)(copy)
            XCTAssertEqual(store.read(documentPath: r.documentPath)?.text, takes ? nil : text, "takes \(takes)")
        }
    }

    /// astra-189: Copy Text deleted the draft of a file whose drive was only unplugged.
    func testCopyTextKeepsADraftWhoseDriveIsAway() throws {
        let store = SaveSafetyStores.recovery
        func copy(_ url: URL) throws -> Bool {
            let r = recordFor(url, text: "unsaved")
            try store.write(r)
            defer { store.clear(documentPath: r.documentPath) }
            let alert = RecoveryOffer.notFoundAlert(for: r) {}
            defer { withExtendedLifetime(alert) {} }
            let copy = try XCTUnwrap(alert.actions.last)
            XCTAssertEqual(copy.title, "Copy Text")
            typealias Handler = @convention(block) (UIAlertAction) -> Void
            let handler = try XCTUnwrap(copy.value(forKey: "handler"))
            unsafeBitCast(handler as AnyObject, to: Handler.self)(copy)
            return store.read(documentPath: r.documentPath) != nil
        }
        let here = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        XCTAssertTrue(try copy(here.appendingPathComponent("drive-\(UUID().uuidString)/note.txt")), "it may come back")
        XCTAssertFalse(try copy(here.appendingPathComponent("\(UUID().uuidString).txt")), "only the file is gone")
    }
}
