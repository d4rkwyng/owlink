import XCTest
import UIKit
import CedricCore

/// Unsaved text always has a recovery copy: while a close waits for one,
/// when the app leaves the screen, and when the other version can't be read.
@MainActor
final class UnsavedTextKeptTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var savedSetting = true

    override func setUp() async throws {
        savedSetting = AppSettings.saveAutomatically
        AppSettings.saveAutomatically = false
    }

    override func tearDown() async throws {
        AppSettings.saveAutomatically = savedSetting
        RecoveryBackgroundTime.system = RecoveryBackgroundTime.real
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
    }

    private func spin(until done: () -> Bool, seconds: TimeInterval = 20) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func tap(_ title: String, in alert: UIAlertController) throws {
        let action = try XCTUnwrap(alert.actions.first { $0.title == title }, title)
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let block = try XCTUnwrap(action.value(forKey: "handler") as AnyObject?, "handler")
        unsafeBitCast(block, to: Handler.self)(action)
    }

    /// An editor on a really opened file with `original`, and `edit` typed at its start (unsaved).
    private func openEdited(_ original: String, edit: String = "UNSAVED ") throws -> EditorViewController {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(original.utf8).write(to: url)
        let path = url.standardizedFileURL.path
        addTeardownBlock {
            SaveSafetyStores.flush()
            SaveSafetyStores.recovery.clear(documentPath: path)
            try? FileManager.default.removeItem(at: url)
        }
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true, "the document opened")
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        editor.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: edit)
        editor.textViewDidChange(editor.textView)
        XCTAssertTrue(doc.hasUnsavedChanges, "the edit is unsaved")
        return editor
    }

    private func recoveryText(_ editor: EditorViewController) -> String? {
        SaveSafetyStores.flush()
        return SaveSafetyStores.recovery.read(documentPath: editor.document.recoveryPath)?.text
    }

    // MARK: Closing with a large recovery copy

    /// FIX: the copy of a large text is written off the main thread while the editor is still up. Text typed
    /// then was in no copy, and the editor went away with it.
    func testTheTextCannotChangeWhileTheCloseWritesItsRecoveryCopy() throws {
        let editor = try openEdited(String(repeating: "owl\n", count: RecoveryClose.mainThreadWriteLimit / 4 + 1000))
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.saveFailed(nil)
        editor.closeDocument()
        let nav = try XCTUnwrap(editor.navigationController)
        spin { nav.presentedViewController is UIAlertController }
        let alert = try XCTUnwrap(nav.presentedViewController as? UIAlertController, "the isn’t saved alert is up")
        XCTAssertTrue(editor.textView.isEditable, "editable until Close is chosen")
        try tap("Close", in: alert)
        var editableWhileClosing = editor.textView.isEditable
        spin {
            if !dismissed, editor.textView.isEditable { editableWhileClosing = true }
            return dismissed
        }
        XCTAssertTrue(dismissed, "the editor closed")
        XCTAssertFalse(editableWhileClosing, "nothing can be typed once the close has started")
        XCTAssertEqual(recoveryText(editor), editor.textView.text, "the recovery copy holds the text on screen")
    }

    // MARK: Leaving the screen

    /// FIX: iOS may suspend and then end the app right after it leaves the screen: it is asked for the time
    /// the queued copy needs, and that time is given back only once the copy is on disk.
    func testLeavingTheScreenHoldsTheAppUntilTheCopyIsWritten() throws {
        let editor = try openEdited("owls\n")
        SaveSafetyStores.flush()
        editor.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "LAST ")
        editor.textViewDidChange(editor.textView)
        var begun = 0
        var ended: [String?] = []
        let path = editor.document.recoveryPath
        RecoveryBackgroundTime.system = .init(begin: { _ in begun += 1; return UIBackgroundTaskIdentifier(rawValue: 7) },
                                              end: { XCTAssertEqual($0.rawValue, 7)
                                                     ended.append(SaveSafetyStores.recovery.read(documentPath: path)?.text) })
        editor.enteredBackground()
        XCTAssertEqual(begun, 1, "background time is asked for before the app can be suspended")
        XCTAssertEqual(ended.count, 0, "and held while the copy is on the queue")
        spin(until: { !ended.isEmpty }, seconds: 5)
        XCTAssertEqual(ended, ["LAST UNSAVED owls\n"], "given back once, with the newest text on disk")
    }

    /// FIX: an iPad window that goes away writes its copy the same way.
    func testClosingAWindowHoldsTheAppUntilTheCopyIsWritten() throws {
        let editor = try openEdited("owls\n")
        var begun = 0, ended = 0
        RecoveryBackgroundTime.system = .init(begin: { _ in begun += 1; return UIBackgroundTaskIdentifier(rawValue: 7) }, end: { _ in ended += 1 })
        editor.flushForWindowClose()
        XCTAssertEqual(begun, 1)
        spin(until: { ended > 0 }, seconds: 5)
        XCTAssertEqual(ended, 1)
    }

    /// GUARD: out of time, the task is ended at once (iOS kills an app that doesn't), and only once.
    func testBackgroundTimeRunningOutEndsTheTaskOnce() throws {
        var expired: (@MainActor () -> Void)?
        var ended = 0
        RecoveryBackgroundTime.system = .init(begin: { expired = $0; return UIBackgroundTaskIdentifier(rawValue: 7) }, end: { _ in ended += 1 })
        RecoveryBackgroundTime.holdUntilWritten()
        expired?()
        XCTAssertEqual(ended, 1)
        SaveSafetyStores.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(ended, 1)
    }

    // MARK: The other version can't be read

    private func makeUnreadable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        XCTAssertThrowsError(try Data(contentsOf: url))
    }

    /// The failed reload shows the error strip. Until then, and after, the text here has its recovery copy.
    private func assertCopyIsNeverGoneUntilTheReloadFails(_ editor: EditorViewController, line: UInt = #line) {
        var gone = false
        let deadline = Date().addingTimeInterval(20)
        while editor.saveErrorBanner.isHidden, Date() < deadline {
            if recoveryText(editor) == nil { gone = true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }
        XCTAssertFalse(editor.saveErrorBanner.isHidden, "the reload failed", line: line)
        XCTAssertFalse(gone, "ended by iOS during the reload, the app would have lost the text", line: line)
        XCTAssertEqual(editor.textView.text, "UNSAVED owls\n", "the text is still here", line: line)
        XCTAssertEqual(recoveryText(editor), "UNSAVED owls\n", "and still has its recovery copy", line: line)
    }

    /// FIX: the recovery copy went before the reload. Until the other version is really here (it may have to
    /// be downloaded first, or can't be read), the text on screen must keep its copy.
    func testUseTheirsKeepsTheRecoveryCopyWhenTheReloadFails() throws {
        let editor = try openEdited("owls\n")
        XCTAssertEqual(recoveryText(editor), "UNSAVED owls\n")
        try makeUnreadable(editor.document.fileURL)
        editor.setEditLock(.externalChange, true)
        editor.useTheirsChosen()
        assertCopyIsNeverGoneUntilTheReloadFails(editor)
    }

    /// FIX: the same for Keep Other Version in an iCloud conflict.
    func testKeepOtherKeepsTheRecoveryCopyWhenTheReloadFails() throws {
        let editor = try openEdited("owls\n")
        XCTAssertEqual(recoveryText(editor), "UNSAVED owls\n")
        let resolver = ConflictResolver(document: editor.document)
        resolver.currentOthers = { _ in [] }
        let url = editor.document.fileURL
        resolver.removeOtherVersions = { _ in chmod(url.path, 0) }
        editor.setEditLock(.conflict, true)
        editor.resolveConflict(.keepOther, resolver, ConflictResolver.Versions(current: nil, others: []))
        assertCopyIsNeverGoneUntilTheReloadFails(editor)
    }

    /// GUARD: a reload that works still clears the copy: it would be offered for text the person gave up.
    func testUseTheirsClearsTheRecoveryCopyWhenTheReloadWorks() throws {
        let editor = try openEdited("owls\n")
        XCTAssertEqual(recoveryText(editor), "UNSAVED owls\n")
        try Data("theirs\n".utf8).write(to: editor.document.fileURL)
        editor.setEditLock(.externalChange, true)
        editor.useTheirsChosen()
        spin { editor.textView.isEditable }
        XCTAssertTrue(editor.textView.isEditable, "the reload finished")
        XCTAssertEqual(editor.textView.text, "theirs\n")
        XCTAssertNil(recoveryText(editor))
    }
}
