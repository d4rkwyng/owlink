import XCTest
import UIKit
import CedricCore

/// Save safety in the editor: mixed line endings stay byte-for-byte
/// through Undo, Redo, IME composition and typing, and the recovery
/// writer's first copy is taken at once.
@MainActor
final class SaveSafetyEditorTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var previousAutoCloseBrackets: Any?

    override func setUp() async throws {
        previousAutoCloseBrackets = AppSettings.defaults.object(forKey: AppSettings.Key.autoCloseBrackets)
        AppSettings.autoCloseBrackets = true
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let previousAutoCloseBrackets {
            AppSettings.defaults.set(previousAutoCloseBrackets, forKey: AppSettings.Key.autoCloseBrackets)
        } else {
            AppSettings.defaults.removeObject(forKey: AppSettings.Key.autoCloseBrackets)
        }
    }

    /// An editor on `bytes` as read from disk (so the document keeps its mixed endings).
    private func editor(bytes: String, language: Language = .swift) throws -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".swift"))
        try doc.load(fromContents: Data(bytes.utf8), ofType: nil)
        doc.language.choose(language)
        XCTAssertTrue(doc.mixedLineEndings)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        editor.textView.becomeFirstResponder()
        windows.append(window)
        return editor
    }

    /// One main run-loop turn, as between two key presses: the deferred
    /// groupsByEvent restore after a command edit runs, so the next system
    /// edit has its undo group.
    private func nextTurn() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func saved(_ editor: EditorViewController) throws -> String {
        String(decoding: try editor.document.serialized(editor.textView.textStorage.string), as: UTF8.self)
    }

    /// Types `text` over `range` as the system would: the delegate first,
    /// then (only if it lets the system) the change itself, which doesn't
    /// call the delegate again.
    @discardableResult
    private func type(_ text: String, at range: NSRange, in editor: EditorViewController) -> Bool {
        editor.textView.selectedRange = range
        let systemApplies = editor.textView(editor.textView, shouldChangeTextIn: range, replacementText: text)
        if systemApplies { editor.textView.textStorage.replaceCharacters(in: range, with: text) }
        return systemApplies
    }

    func testUndoAndRedoKeepAMinorityCRLFByteForByte() throws {
        let original = "a\nb\r\nc\nd\ne\n"
        let editor = try editor(bytes: original, language: .plain)
        XCTAssertEqual(editor.textView.text, "a\nb\nc\nd\ne\n")
        // "b\nc" holds the only CRLF.
        XCTAssertTrue(editor.applyTextEdit(TextEdit(range: NSRange(location: 2, length: 3), replacement: "X",
                                                    selection: NSRange(location: 3, length: 0)), actionName: "Test"))
        XCTAssertEqual(try saved(editor), "a\nX\nd\ne\n")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original)
        editor.textView.undoManager?.redo()
        XCTAssertEqual(try saved(editor), "a\nX\nd\ne\n")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original)
    }

    /// The same through the ordinary path: Backspace over the minority
    /// CRLF (the system's own edit), then the text view's undo and redo.
    /// Undo makes the text the file's again, so its breaks are too.
    func testBackspaceOverAMinorityCRLFThenSystemUndoAndRedoKeepItByteForByte() throws {
        let original = "a\nb\r\nc\nd\ne\n"
        let editor = try editor(bytes: original, language: .plain)
        let undo = try XCTUnwrap(editor.textView.undoManager)
        nextTurn()
        // The caret after "b\n": Backspace deletes the "\n" that is a CRLF on disk.
        editor.textView.selectedRange = NSRange(location: 4, length: 0)
        editor.textView.deleteBackward()
        XCTAssertEqual(editor.textView.text, "a\nbc\nd\ne\n")
        XCTAssertEqual(try saved(editor), "a\nbc\nd\ne\n")
        nextTurn()
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(editor.textView.text, "a\nb\nc\nd\ne\n")
        XCTAssertEqual(try saved(editor), original, "system undo puts the CRLF back")
        nextTurn()
        XCTAssertTrue(undo.canRedo)
        undo.redo()
        XCTAssertEqual(try saved(editor), "a\nbc\nd\ne\n")
        nextTurn()
        undo.undo()
        XCTAssertEqual(try saved(editor), original)
    }

    /// With another edit still in the text, Undo still puts the break back as the CRLF it was.
    func testSystemUndoOfABackspaceOverAMinorityCRLFAfterAnotherEdit() throws {
        let editor = try editor(bytes: "a\nb\r\nc\nd\ne\n", language: .plain)
        nextTurn()
        XCTAssertTrue(editor.applyTextEdit(TextEdit(range: NSRange(location: 10, length: 0), replacement: "Z",
                                                    selection: NSRange(location: 11, length: 0)), actionName: "Test"))
        nextTurn()
        editor.textView.selectedRange = NSRange(location: 4, length: 0)
        editor.textView.deleteBackward()
        nextTurn()
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "a\nb\nc\nd\ne\nZ")
        XCTAssertEqual(try saved(editor), "a\nb\r\nc\nd\ne\nZ")
    }

    /// Two breaks deleted at the same place, one LF and one CRLF: each Undo and Redo is given its own.
    func testUndoAndRedoOfTwoBreaksDeletedAtOnePlaceKeepEachKind() throws {
        for original in ["a\n\r\nb\nc\nd\n", "a\r\n\nb\nc\nd\n"] {
            let editor = try editor(bytes: original + "Z", language: .plain)
            let undo = try XCTUnwrap(editor.textView.undoManager)
            nextTurn()
            // Something else changed too, so the text is never the file's again.
            XCTAssertTrue(editor.applyTextEdit(TextEdit(range: NSRange(location: 9, length: 1), replacement: "Y",
                                                        selection: NSRange(location: 1, length: 0)), actionName: "Test"))
            nextTurn()
            // Forward delete, twice at offset 1, each its own undo step.
            for _ in 0..<2 {
                let at = NSRange(location: 1, length: 1)
                XCTAssertTrue(editor.textView(editor.textView, shouldChangeTextIn: at, replacementText: ""))
                undo.beginUndoGrouping()
                let range = try XCTUnwrap(editor.textView.textRange(from: editor.textView.position(from: editor.textView.beginningOfDocument, offset: 1)!,
                                                                    to: editor.textView.position(from: editor.textView.beginningOfDocument, offset: 2)!))
                editor.textView.replace(range, withText: "")
                undo.endUndoGrouping()
                nextTurn()
            }
            XCTAssertEqual(try saved(editor), "ab\nc\nd\nY")
            for _ in 0..<2 {
                while editor.textView.textStorage.length < 10, undo.canUndo { undo.undo(); nextTurn() }
                XCTAssertEqual(try saved(editor), original + "Y")
                while editor.textView.textStorage.length > 8, undo.canRedo { undo.redo(); nextTurn() }
                XCTAssertEqual(try saved(editor), "ab\nc\nd\nY")
            }
        }
    }

    /// Undo of a selection typed over: every break of it comes back as it was, and those around it stay.
    func testUndoOfASelectionTypedOverKeepsEveryBreak() throws {
        let editor = try editor(bytes: "a\r\nb\nc\r\nd\ne\nf\ng\r\nh\n", language: .plain)
        nextTurn()
        XCTAssertTrue(editor.applyTextEdit(TextEdit(range: NSRange(location: 0, length: 0), replacement: "Z",
                                                    selection: NSRange(location: 1, length: 0)), actionName: "Test"))
        nextTurn()
        editor.textView.selectedRange = NSRange(location: 3, length: 7)
        editor.textView.insertText("X")
        XCTAssertEqual(try saved(editor), "Za\r\nX\nf\ng\r\nh\n")
        nextTurn()
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), "Za\r\nb\nc\r\nd\ne\nf\ng\r\nh\n")
        nextTurn()
        editor.textView.undoManager?.redo()
        XCTAssertEqual(try saved(editor), "Za\r\nX\nf\ng\r\nh\n")
    }

    /// Each accepted edit is noted once: a system edit (plain typing), one
    /// applied by a command (auto-indent Return, a bracket pair), and an
    /// IME composition before the CRLF (consecutive marked-text updates
    /// that change the UTF-16 length, then committed), which stays the one
    /// after "y".
    func testEveryAcceptedEditBeforeAMinorityBreakIsNotedOnce() throws {
        let editor = try editor(bytes: "  x\ny\r\nz\nw\nv\n")
        func expected() -> String { editor.textView.textStorage.string.replacingOccurrences(of: "y\n", with: "y\r\n") }

        XCTAssertFalse(type("\n", at: NSRange(location: 3, length: 0), in: editor), "auto-indent applies it")
        XCTAssertEqual(try saved(editor), expected())
        nextTurn()

        XCTAssertTrue(type("Q", at: NSRange(location: 0, length: 0), in: editor), "the system types it")
        XCTAssertEqual(try saved(editor), expected())
        nextTurn()

        type("(", at: NSRange(location: 1, length: 0), in: editor)
        XCTAssertEqual(try saved(editor), expected())
        nextTurn()

        // Composition at the start, before the CRLF: each update replaces
        // the marked range with text of another UTF-16 length.
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.textView.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertNotNil(editor.textView.markedTextRange)
        XCTAssertEqual(try saved(editor), expected())
        editor.textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertEqual(try saved(editor), expected())
        editor.textView.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(try saved(editor), expected())
        editor.textView.setMarkedText("仮名😀", selectedRange: NSRange(location: 4, length: 0))
        XCTAssertEqual(try saved(editor), expected())
        editor.textView.unmarkText()
        XCTAssertNil(editor.textView.markedTextRange)
        XCTAssertTrue(try saved(editor).hasPrefix("仮名😀Q("))
        XCTAssertEqual(try saved(editor), expected())
        let breaks = try saved(editor).components(separatedBy: "\r\n").count - 1
        XCTAssertEqual(breaks, 1, "still the one CRLF")
    }

    /// A command that declines (returns false) changes neither the text
    /// nor the line-ending entries.
    func testADeclinedCommandLeavesTheBreaksAlone() throws {
        let original = "a\nb\r\nc\nd\ne\n"
        let editor = try editor(bytes: original, language: .plain)
        let length = editor.textView.textStorage.length
        let before = try saved(editor)
        XCTAssertFalse(editor.applyTextEdit(TextEdit(range: NSRange(location: 2, length: length), replacement: "X",
                                                     selection: NSRange(location: 0, length: 0)), actionName: "Test"))
        XCTAssertFalse(editor.applyTextEdits([], selection: NSRange(location: 0, length: 0), actionName: "Test"))
        XCTAssertFalse(editor.applyTextEdits([(NSRange(location: 4, length: 1), "Y"), (NSRange(location: 2, length: 1), "Z")],
                                             selection: NSRange(location: 0, length: 0), actionName: "Test"),
                       "out of order")
        XCTAssertEqual(try saved(editor), before)
        XCTAssertEqual(before, original)
        // The text and its entries still line up: an edit after the CRLF keeps it.
        XCTAssertTrue(editor.applyTextEdit(TextEdit(range: NSRange(location: 6, length: 1), replacement: "DD",
                                                    selection: NSRange(location: 8, length: 0)), actionName: "Test"))
        XCTAssertEqual(try saved(editor), "a\nb\r\nc\nDD\ne\n")
    }

    /// The first unsaved edit is copied before textChanged() returns (no
    /// run-loop turn); the next one waits for the throttle.
    func testRecoveryWriterCopiesTheFirstEditAtOnceAndDefersTheNext() throws {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        XCTAssertTrue(doc.hasUnsavedChanges)
        var clock = Date(timeIntervalSinceReferenceDate: 1000)
        var written: [RecoveryRecord] = []
        var text = "one"
        let writer = RecoveryWriter(document: doc, snapshot: { text }, now: { clock }, write: { written.append($0) })
        defer { writer.stop(keepingCopy: true) }

        writer.textChanged()
        XCTAssertEqual(written.map(\.text), ["one"], "written before textChanged() returned")
        XCTAssertFalse(writer.isWaiting)

        text = "two"
        clock += 2.8
        writer.textChanged()
        XCTAssertEqual(written.count, 1, "the second edit waits")
        XCTAssertTrue(writer.isWaiting)
        // Its own timer writes it, with no other call (astra-109).
        let deadline = Date().addingTimeInterval(10)
        while written.count < 2, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertEqual(written.map(\.text), ["one", "two"])
        XCTAssertFalse(writer.isWaiting)
    }

    /// Closing with a failed save (the document still has unsaved changes)
    /// keeps the recovery copy, and that copy holds the LAST edit even when
    /// it was still waiting on the 3 s throttle.
    func testStopKeepingCopyWritesTheEditWaitingOnTheThrottle() throws {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        var clock = Date(timeIntervalSinceReferenceDate: 1000)
        var written: [RecoveryRecord] = []
        var text = "A"
        let writer = RecoveryWriter(document: doc, snapshot: { text }, now: { clock }, write: { written.append($0) })
        writer.textChanged()
        text = "A final paragraph"
        clock += 1
        writer.textChanged()
        XCTAssertTrue(writer.isWaiting, "the last edit waits on the throttle")
        writer.stop(keepingCopy: true)
        XCTAssertEqual(written.last?.text, "A final paragraph", "the kept recovery copy has the last edit")
        XCTAssertFalse(writer.isWaiting)
        let count = written.count
        text = "later"
        writer.writeNow()
        XCTAssertEqual(written.count, count, "nothing writes after stop")
    }

    /// A kept copy that can't be written keeps the editor open and the
    /// writer going (later edits still try to write); the state is read-only.
    func testFailedKeepAsksToStayOpenAndReadOnly() {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        let writer = RecoveryWriter(document: doc, snapshot: { "text" }, write: { _ in },
                                    confirm: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        var outcome: RecoveryClose.Outcome?
        writer.stop(keepingCopy: true) { outcome = $0 }
        XCTAssertEqual(outcome, .stayOpen)
        XCTAssertFalse(outcome?.state.textEditable ?? true)
    }

    /// Over the limit the confirmed write runs off the main thread and `done` comes later.
    func testLargeKeepIsWrittenOffMainAndAwaited() {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        let big = String(repeating: "a", count: RecoveryClose.mainThreadWriteLimit + 1)
        let wroteOnMain = Locked(true)
        let writer = RecoveryWriter(document: doc, snapshot: { big }, write: { _ in },
                                    confirm: { _ in wroteOnMain.set(Thread.isMainThread) })
        let done = expectation(description: "done")
        var outcome: RecoveryClose.Outcome?
        writer.stop(keepingCopy: true) { outcome = $0; done.fulfill() }
        XCTAssertNil(outcome, "not finished synchronously")
        wait(for: [done], timeout: 30)
        XCTAssertEqual(outcome, .dismiss)
        XCTAssertFalse(wroteOnMain.value)
    }

    /// FIX: a large copy confirmed for the "isn’t saved" alert could land after a draft made later, and replace it.
    func testALargeConfirmedCopyNeverReplacesALaterDraft() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("order-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: url)
        let doc = TextDocument(fileURL: url), path = url.standardizedFileURL.path
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: path); try? FileManager.default.removeItem(at: url) }
        doc.updateChangeCount(.done)
        let big = String(repeating: "a", count: RecoveryClose.mainThreadWriteLimit + 1)
        var text = big
        let writer = RecoveryWriter(document: doc, snapshot: { text })
        // The threads the write used to start on are all busy.
        let free = DispatchSemaphore(value: 0)
        for _ in 0..<200 { DispatchQueue.global(qos: .userInitiated).async { _ = free.wait(timeout: .now() + 1) } }
        var kept: Bool?
        writer.confirmCopy { kept = $0 }
        text = big + "typed later"
        writer.writeNow()
        for _ in 0..<200 { free.signal() }
        let deadline = Date().addingTimeInterval(20)
        while kept == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        SaveSafetyStores.flush()
        XCTAssertEqual(kept, true)
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: path)?.text.hasSuffix("typed later"), true)
    }

    /// FIX: the editor took keys for one more turn after a reload of the changed file began, and the reload dropped them.
    func testAReloadStopsTypingAtOnce() throws {
        let e = try editor(bytes: "one\r\ntwo\n", language: .plain)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(e.textView.isEditable)
        e.document.disableEditing()
        XCTAssertFalse(e.textView.isEditable)
        // Allowed and stopped again before the main thread got to the first: stopped.
        e.document.enableEditing()
        e.document.disableEditing()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(e.textView.isEditable)
        e.document.enableEditing()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(e.textView.isEditable)
    }

    /// astra-57: an edit undone back to the file's text left its recovery
    /// copy, which the next launch after a crash offered as unsaved work.
    func testUndoingBackToTheFileRemovesTheRecoveryCopy() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("undo-draft-\(UUID().uuidString).txt")
        try Data("hello\n".utf8).write(to: url)
        let path = url.standardizedFileURL.path
        addTeardownBlock {
            SaveSafetyStores.recovery.clear(documentPath: path)
            try? FileManager.default.removeItem(at: url)
        }
        let doc = TextDocument(fileURL: url)
        var opened = false
        doc.open { opened = $0 }
        let deadline = Date().addingTimeInterval(5)
        while !opened, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(opened)
        let editor = EditorViewController(document: doc, windowID: "undo-draft-\(UUID().uuidString)", readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        windows.append(window)
        editor.loadViewIfNeeded()
        func type(_ text: String) -> String? {
            editor.textView.text = text
            editor.textViewDidChange(editor.textView)
            SaveSafetyStores.flush()
            return SaveSafetyStores.recovery.read(documentPath: path)?.text
        }

        XCTAssertEqual(type("hello\nedit\n"), "hello\nedit\n")
        XCTAssertNil(type("hello\n"), "back to the file: nothing is unsaved")
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(type("hello\nredone\n"), "hello\nredone\n", "the next edit is copied at once again")
        doc.close { _ in }
    }

    // MARK: opus-13: document renamed or moved while open

    /// FIX: renaming or moving an open document updates OpenDocuments.registry, moves the
    /// recovery copy to the new path (with a valid bookmark/identity), and releases the old path.
    func testMovingOpenDocumentUpdatesRegistryAndRecoveryCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opus13-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let oldURL = dir.appendingPathComponent("original.txt")
        let newURL = dir.appendingPathComponent("renamed.txt")
        try Data("hello\n".utf8).write(to: oldURL)
        addTeardownBlock {
            SaveSafetyStores.recovery.clear(documentPath: oldURL.standardizedFileURL.path)
            SaveSafetyStores.recovery.clear(documentPath: newURL.standardizedFileURL.path)
            try? FileManager.default.removeItem(at: dir)
        }

        let doc = TextDocument(fileURL: oldURL)
        var opened = false
        doc.open { opened = $0 }
        let openDeadline = Date().addingTimeInterval(5)
        while !opened, Date() < openDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(opened)

        let winID = "opus13-win-\(UUID().uuidString)"
        let editor = EditorViewController(document: doc, windowID: winID, readModeOnOpen: false)
        addTeardownBlock { OpenDocuments.registry.removeAll(window: winID) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        windows.append(window)
        editor.loadViewIfNeeded()

        // Make an unsaved edit so a recovery copy is written under oldURL.
        editor.textView.text = "hello\nunsaved edit\n"
        editor.textViewDidChange(editor.textView)
        SaveSafetyStores.flush()
        XCTAssertEqual(OpenDocuments.registry.owner(ofPath: oldURL.path), winID)
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: oldURL.standardizedFileURL.path)?.text, "hello\nunsaved edit\n")

        // Rename the file on disk and deliver UIDocument's move notification.
        try FileManager.default.moveItem(at: oldURL, to: newURL)
        doc.presentedItemDidMove(to: newURL)
        let moveDeadline = Date().addingTimeInterval(5)
        while OpenDocuments.registry.owner(ofPath: newURL.path) != winID, Date() < moveDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        // The old copy goes in a later turn, once the new one is known to be on disk (hunt30-02).
        while SaveSafetyStores.recovery.read(documentPath: oldURL.standardizedFileURL.path) != nil, Date() < moveDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        SaveSafetyStores.flush()

        XCTAssertNil(OpenDocuments.registry.owner(ofPath: oldURL.path), "old path must be released after move")
        XCTAssertEqual(OpenDocuments.registry.owner(ofPath: newURL.path), winID, "new path must be registered to the same window")
        XCTAssertNil(SaveSafetyStores.recovery.read(documentPath: oldURL.standardizedFileURL.path), "stale recovery copy at old path must be cleared")
        let movedRecord = try XCTUnwrap(SaveSafetyStores.recovery.read(documentPath: newURL.standardizedFileURL.path), "recovery copy must exist under the new path")
        XCTAssertEqual(movedRecord.text, "hello\nunsaved edit\n")
        XCTAssertEqual(movedRecord.displayName, "renamed.txt")
        XCTAssertEqual(RecoveryOffer.resolve(movedRecord)?.standardizedFileURL.resolvingSymlinksInPath(),
                       newURL.standardizedFileURL.resolvingSymlinksInPath(),
                       "crash recovery must resolve the moved file")

        var closed = false
        doc.close { _ in closed = true }
        let closeDeadline = Date().addingTimeInterval(5)
        while !closed, Date() < closeDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
    // MARK: astra-15: recovery copies are only promised once written

    private func spin(until done: () -> Bool, seconds: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// FIX: a draft write that fails (going to the background, the window closing) is reported;
    /// a later write that succeeds clears the report.
    func testFailedDraftWriteIsReportedAndClearedByALaterSuccess() {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        var fail = true
        let writer = RecoveryWriter(document: doc, snapshot: { "unsaved" }, checkedWrite: { _ in !fail })
        var reports: [Bool] = []
        writer.onDraftWriteFailureChanged = { reports.append($0) }
        writer.writeNow()
        spin { !reports.isEmpty }
        XCTAssertEqual(reports, [true])
        XCTAssertTrue(writer.draftWriteFailed)
        fail = false
        writer.writeNow()
        spin { reports.count > 1 }
        XCTAssertEqual(reports, [true, false])
        XCTAssertFalse(writer.draftWriteFailed)
    }

    /// astra-622: a later draft write that failed left the one before it on
    /// disk, and Don’t Save didn’t delete it: it was offered at the next launch.
    func testClearDeletesTheDraftOnDiskWhenALaterWriteFailed() {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        let path = doc.recoveryPath
        defer { SaveSafetyStores.recovery.clear(documentPath: path) }
        nonisolated(unsafe) var fail = false
        let writer = RecoveryWriter(document: doc, snapshot: { "unsaved" }, checkedWrite: { record in
            if fail { return false }
            do { try SaveSafetyStores.recovery.write(record); return true } catch { return false }
        })
        writer.writeNow()
        XCTAssertNotNil(SaveSafetyStores.recovery.read(documentPath: path))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        fail = true
        writer.writeNow()
        spin { writer.draftWriteFailed }
        XCTAssertTrue(writer.draftWriteFailed)
        writer.clear()
        SaveSafetyStores.flush()
        XCTAssertNil(SaveSafetyStores.recovery.read(documentPath: path))
    }

    /// hunt30-02: the document moved and the copy under its new path couldn't be written. The copy at the old path is
    /// then the only one, and stays until a later write succeeds.
    func testAMovedDocumentsOldCopyStaysUntilTheNewOneIsWritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let doc = TextDocument(fileURL: dir.appendingPathComponent("old.txt")), moved = dir.appendingPathComponent("new.txt")
        doc.updateChangeCount(.done)
        let old = doc.recoveryPath, new = moved.standardizedFileURL.path
        defer { for p in [old, new] { SaveSafetyStores.recovery.clear(documentPath: p) } }
        nonisolated(unsafe) var fail = false
        let writer = RecoveryWriter(document: doc, snapshot: { "unsaved" }, checkedWrite: { record in
            if fail { return false }
            return (try? SaveSafetyStores.recovery.write(record)) != nil
        })
        writer.writeNow()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        fail = true
        writer.documentMoved(to: moved)
        spin { writer.draftWriteFailed }
        XCTAssertTrue(writer.draftWriteFailed)
        SaveSafetyStores.flush()
        XCTAssertNil(SaveSafetyStores.recovery.read(documentPath: new))
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: old)?.text, "unsaved", "the only copy stays")
        fail = false
        writer.writeNow()
        spin { !writer.draftWriteFailed }
        SaveSafetyStores.flush()
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: new)?.text, "unsaved")
        XCTAssertNil(SaveSafetyStores.recovery.read(documentPath: old), "then it goes")
        // Saved while only the old copy is there: nothing is offered later.
        fail = true
        writer.documentMoved(to: dir.appendingPathComponent("third.txt"))
        spin { writer.draftWriteFailed }
        writer.clear()
        SaveSafetyStores.flush()
        XCTAssertNil(SaveSafetyStores.recovery.read(documentPath: new))
    }

    /// The copies made before a conflict is settled: unsaved text of a file with mixed line endings keeps each line's own.
    func testTheConflictCopyKeepsMixedLineEndings() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        let bytes = Data("one\r\ntwo\nthree\r\n".utf8)
        try bytes.write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        XCTAssertTrue(doc.mixedLineEndings)
        var failure: ConflictResolver.Failure??
        ConflictResolver(document: doc).backUp(.init(current: nil, others: []), unsavedText: doc.text) { failure = .some($0) }
        spin { failure != nil }
        XCTAssertNil(failure ?? nil)
        let copies = SaveSafetyStores.copies.copies(forDocumentPath: doc.recoveryPath)
        let unsaved = try XCTUnwrap(copies.first { $0.kind == .unsavedText })
        XCTAssertEqual(SaveSafetyStores.copies.data(for: unsaved), bytes)
        var closed = false
        doc.close { _ in closed = true }
        spin { closed }
        try? FileManager.default.removeItem(at: url)
    }

    /// Another window's draft for the same path stays.
    func testClearLeavesADraftThisEditorDidNotWrite() throws {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        let path = doc.recoveryPath
        defer { SaveSafetyStores.recovery.clear(documentPath: path) }
        let mine = RecoveryWriter(document: doc, snapshot: { "mine" }, checkedWrite: { _ in false })
        let other = RecoveryWriter(document: doc, snapshot: { "theirs" }, now: { Date(timeIntervalSince1970: 1_000) },
                                   checkedWrite: { (try? SaveSafetyStores.recovery.write($0)) != nil })
        other.writeNow()
        mine.writeNow()
        spin { mine.draftWriteFailed }
        mine.clear()
        SaveSafetyStores.flush()
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: path)?.text, "theirs")
    }

    /// FIX: confirmCopy says whether the recovery copy reached the disk, and leaves the writer running.
    func testConfirmCopyReportsWhetherTheCopyWasWritten() {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.updateChangeCount(.done)
        var written: [RecoveryRecord] = []
        let ok = RecoveryWriter(document: doc, snapshot: { "unsaved" }, write: { written.append($0) })
        var result: Bool?
        ok.confirmCopy { result = $0 }
        XCTAssertEqual(result, true)
        XCTAssertEqual(written.map(\.text), ["unsaved"])
        ok.writeNow()
        XCTAssertEqual(written.count, 2, "the writer keeps running after confirmCopy")

        let bad = RecoveryWriter(document: doc, snapshot: { "unsaved" }, write: { _ in },
                                 confirm: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        var badResult: Bool?
        bad.confirmCopy { badResult = $0 }
        XCTAssertEqual(badResult, false)
    }

    /// FIX: the "isn’t saved" alert promises a recovery copy only when one was written.
    func testNotSavedMessagePromisesARecoveryCopyOnlyWhenItWasWritten() {
        let kept = EditorViewController.notSavedMessage(banner: "Couldn’t save a.txt.", recoveryKept: true)
        XCTAssertTrue(kept.contains("kept as a recovery copy"), kept)
        let lost = EditorViewController.notSavedMessage(banner: "Couldn’t save a.txt.", recoveryKept: false)
        XCTAssertFalse(lost.contains("kept as a recovery copy"), lost)
        XCTAssertTrue(lost.contains("couldn’t keep a recovery copy"), lost)
        XCTAssertTrue(lost.hasPrefix("Couldn’t save a.txt."), lost)
    }

    /// FIX (driven): Close with a failed save shows the "isn’t saved" alert only after the recovery
    /// copy is confirmed, and with the copy on disk it keeps the existing promise.
    func testNotSavedAlertFollowsTheConfirmedRecoveryCopy() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("original\n".utf8).write(to: url)
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path); try? FileManager.default.removeItem(at: url) }
        let doc = TextDocument(fileURL: url)
        var opened = false
        doc.open { opened = $0 }
        spin { opened }
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        windows.append(window)
        editor.loadViewIfNeeded()
        editor.textView.text = "original\nedited\n"
        editor.textViewDidChange(editor.textView)
        editor.saveFailed(CocoaError(.fileWriteOutOfSpace))
        editor.closeDocument()
        spin { nav.presentedViewController is UIAlertController }
        let alert = try XCTUnwrap(nav.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, "\(url.lastPathComponent) isn’t saved")
        SaveSafetyStores.flush()
        XCTAssertEqual(SaveSafetyStores.recovery.read(documentPath: url.standardizedFileURL.path)?.text, "original\nedited\n",
                       "the copy is on disk before the alert promises it")
        XCTAssertTrue(try XCTUnwrap(alert.message).contains("kept as a recovery copy"))
        var closed = false
        doc.close { _ in closed = true }
        spin { closed }
    }
}

private final class Locked: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Bool
    init(_ v: Bool) { self.v = v }
    func set(_ n: Bool) { lock.lock(); v = n; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
}
