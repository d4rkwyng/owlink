import XCTest
import UIKit
import CedricCore

/// astra-144: Don't Save must not write the discarded edits. With Save
/// Automatically off the Close alert asks; if the setting is switched on
/// meanwhile (a second iPad window, or Settings), closing used to autosave
/// the dirty text over the file anyway.
@MainActor
final class DontSaveTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var savedSetting = true

    override func setUp() async throws {
        savedSetting = AppSettings.saveAutomatically
    }

    override func tearDown() async throws {
        AppSettings.saveAutomatically = savedSetting
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
    }

    private func tap(_ title: String, in alert: UIAlertController) throws {
        let action = try XCTUnwrap(alert.actions.first { $0.title == title }, title)
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let block = try XCTUnwrap(action.value(forKey: "handler") as AnyObject?, "handler")
        unsafeBitCast(block, to: Handler.self)(action)
    }

    private func spin(until done: () -> Bool, seconds: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// A really opened document on a file with `original`, an editor on it,
    /// and an edit typed into it (unsaved).
    private func openEdited(_ original: String) throws -> (EditorViewController, UINavigationController, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(original.utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true, "the document opened")
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        let range = NSRange(location: 0, length: 0)
        editor.textView.textStorage.replaceCharacters(in: range, with: "DISCARDED ")
        editor.textViewDidChange(editor.textView)
        XCTAssertTrue(doc.hasUnsavedChanges, "the edit is unsaved")
        return (editor, nav, url)
    }

    private func closeAlert(_ nav: UINavigationController) throws -> UIAlertController {
        spin { nav.presentedViewController is UIAlertController }
        return try XCTUnwrap(nav.presentedViewController as? UIAlertController, "the Close alert is up")
    }

    func testDontSaveLeavesTheFileUntouchedEvenIfSaveAutomaticallyWasSwitchedOnMeanwhile() throws {
        let original = "original owls\n"
        AppSettings.saveAutomatically = false
        let (editor, nav, url) = try openEdited(original)
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.closeDocument()
        let alert = try closeAlert(nav)
        // Save Automatically is switched on while the alert is open.
        AppSettings.saveAutomatically = true
        try tap("Don’t Save", in: alert)
        spin { dismissed }
        XCTAssertTrue(dismissed, "the editor closed")
        XCTAssertEqual(try Data(contentsOf: url), Data(original.utf8), "the file's bytes are unchanged")
        XCTAssertFalse(editor.document.hasUnsavedChanges, "nothing is left to autosave")
    }

    func testAutosaveWaitsWhileTheCloseAlertIsUpAndResumesOnCancel() throws {
        let original = "original owls\n"
        AppSettings.saveAutomatically = false
        let (editor, nav, url) = try openEdited(original)
        editor.closeDocument()
        let alert = try closeAlert(nav)
        AppSettings.saveAutomatically = true
        var autosaved: Bool?
        editor.document.autosave { autosaved = $0 }
        spin { autosaved != nil }
        XCTAssertEqual(autosaved, true)
        XCTAssertEqual(try Data(contentsOf: url), Data(original.utf8), "no autosave under the open Close alert")
        // Cancel: autosave is back.
        try tap("Cancel", in: alert)
        var again: Bool?
        editor.document.autosave { again = $0 }
        spin { again != nil }
        XCTAssertEqual(again, true)
        XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), "DISCARDED original owls\n", "autosave resumed after Cancel")
        var closed = false
        editor.document.close { _ in closed = true }
        spin { closed }
    }

    // MARK: astra-774: closing from the "isn't saved" alert must not write the file

    private func recordText(_ url: URL) -> String? {
        SaveSafetyStores.flush()
        return SaveSafetyStores.recovery.read(documentPath: url.standardizedFileURL.path)?.text
    }

    /// FIX: the last save failed (the banner is up), Save Automatically is off, and Close is taken in the
    /// "isn't saved" alert: the file stays as it was and the recovery copy keeps the edits, as the alert says.
    func testCloseFromTheNotSavedAlertLeavesTheFileAndKeepsTheRecoveryCopy() throws {
        let original = "original owls\n"
        AppSettings.saveAutomatically = false
        let (editor, nav, url) = try openEdited(original)
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path) }
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.saveFailed(CocoaError(.fileWriteOutOfSpace))
        XCTAssertFalse(editor.saveErrorBanner.isHidden, "the save-error banner is up")
        editor.closeDocument()
        let alert = try closeAlert(nav)
        try tap("Close", in: alert)
        spin { dismissed }
        XCTAssertTrue(dismissed, "the editor closed")
        XCTAssertTrue(editor.document.documentState.contains(.closed), "the close ran (the document is closed)")
        XCTAssertEqual(Array(try Data(contentsOf: url)), Array(original.utf8), "the file is byte-identical (14 bytes)")
        XCTAssertEqual(recordText(url), "DISCARDED original owls\n", "the recovery copy keeps the edits")
    }

    /// astra-410: a failed save offered no way to try again. From the "isn't saved" alert it saves, then closes.
    func testTryAgainFromTheNotSavedAlertSavesAndCloses() throws {
        AppSettings.saveAutomatically = false
        let (editor, nav, url) = try openEdited("original owls\n")
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path) }
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.saveFailed(CocoaError(.fileWriteOutOfSpace))
        editor.closeDocument()
        try tap("Try Again", in: try closeAlert(nav))
        spin { dismissed }
        XCTAssertTrue(dismissed, "the editor closed")
        XCTAssertEqual(try Data(contentsOf: url), Data("DISCARDED original owls\n".utf8), "the text was saved")
        XCTAssertNil(recordText(url), "saved: no recovery copy is left")
    }

    /// astra-410: the strip has Try Again too; a save that works takes the strip away.
    func testTryAgainOnTheStripSaves() throws {
        AppSettings.saveAutomatically = false
        let (editor, _, url) = try openEdited("original owls\n")
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path) }
        editor.saveFailed(CocoaError(.fileWriteOutOfSpace))
        let button = try XCTUnwrap(self.button("editor.saveError.action", in: editor.saveErrorBanner))
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.title(for: .normal), "Try Again")
        button.sendActions(for: .primaryActionTriggered)
        spin { editor.saveErrorBanner.isHidden }
        XCTAssertTrue(editor.saveErrorBanner.isHidden, "saved: the strip goes")
        XCTAssertEqual(try Data(contentsOf: url), Data("DISCARDED original owls\n".utf8))
        var closed = false
        editor.document.close { _ in closed = true }
        spin { closed }
    }

    /// Save as UTF-8 on the strip did nothing: its closure went to the strip's hidden second button.
    func testSaveAsUTF8OnTheStripSaves() throws {
        AppSettings.saveAutomatically = false
        let (editor, _, url) = try openEdited("original owls\n")
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path) }
        editor.document.encoding = .latin1
        let end = NSRange(location: 0, length: 0)
        editor.textView.textStorage.replaceCharacters(in: end, with: "🦉 ")
        editor.textViewDidChange(editor.textView)
        editor.saveDocument()
        let button = try XCTUnwrap(self.button("editor.saveError.action", in: editor.saveErrorBanner))
        spin { button.title(for: .normal) == "Save as UTF-8" }
        XCTAssertEqual(button.title(for: .normal), "Save as UTF-8")
        XCTAssertEqual(try Data(contentsOf: url), Data("original owls\n".utf8), "the failed save wrote nothing")
        button.sendActions(for: .primaryActionTriggered)
        spin { editor.saveErrorBanner.isHidden }
        XCTAssertTrue(editor.saveErrorBanner.isHidden, "saved: the strip goes")
        XCTAssertEqual(try Data(contentsOf: url), Data("🦉 DISCARDED original owls\n".utf8))
        var closed = false
        editor.document.close { _ in closed = true }
        spin { closed }
    }

    private func button(_ id: String, in view: UIView) -> UIButton? {
        if let b = view as? UIButton, b.accessibilityIdentifier == id { return b }
        return view.subviews.lazy.compactMap { self.button(id, in: $0) }.first
    }

    /// LOCK-IN: Don't Save leaves the file untouched and keeps no recovery copy (the edits were discarded on purpose).
    func testDontSaveKeepsNoRecoveryCopyAndLeavesTheFile() throws {
        let original = "original owls\n"
        AppSettings.saveAutomatically = false
        let (editor, nav, url) = try openEdited(original)
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path) }
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.closeDocument()
        try tap("Don’t Save", in: try closeAlert(nav))
        spin { dismissed }
        XCTAssertTrue(dismissed, "the editor closed")
        XCTAssertEqual(try Data(contentsOf: url), Data(original.utf8), "the file's bytes are unchanged")
        XCTAssertNil(recordText(url), "no recovery copy after Don't Save")
    }

    /// LOCK-IN: a plain close with no unsaved changes writes nothing (bytes and modification date unchanged).
    private func plainCloseWritesNothing(saveAutomatically: Bool) throws {
        AppSettings.saveAutomatically = saveAutomatically
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("untouched\n".utf8).write(to: url)
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        XCTAssertFalse(doc.hasUnsavedChanges)
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.closeDocument()
        spin { dismissed }
        XCTAssertTrue(dismissed, "the editor closed")
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(try Data(contentsOf: url), Data("untouched\n".utf8))
        let mtime = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        XCTAssertEqual(mtime.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 0.001, "the file was not rewritten")
    }

    func testPlainCloseWritesNothingWithSaveAutomaticallyOff() throws { try plainCloseWritesNothing(saveAutomatically: false) }
    func testPlainCloseWritesNothingWithSaveAutomaticallyOn() throws { try plainCloseWritesNothing(saveAutomatically: true) }

    /// LOCK-IN: with Save Automatically on, a normal close still saves the edits to the file.
    func testNormalCloseWithSaveAutomaticallyOnStillSavesTheFile() throws {
        AppSettings.saveAutomatically = true
        let (editor, _, url) = try openEdited("original owls\n")
        addTeardownBlock { SaveSafetyStores.recovery.clear(documentPath: url.standardizedFileURL.path) }
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.closeDocument()
        spin { dismissed }
        XCTAssertTrue(dismissed, "the editor closed")
        XCTAssertTrue(editor.document.documentState.contains(.closed), "the document is closed")
        XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), "DISCARDED original owls\n")
    }
}
