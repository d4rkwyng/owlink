import XCTest
import UIKit

/// astra-612: the Keep Mine / Use Theirs alert waits for another alert to go away, and gives up after about
/// ten seconds. Giving up left `externalChoiceUp` set and the edit lock on, so Save never asked again
/// (`saveHeldForConflict` returns early while `externalChoiceUp`) and the editor stayed locked.
///
/// The test bundle has no scene, so "another alert is up" is the DEBUG seam `testAlertTop`.
@MainActor
final class ExternalChangeGiveUpTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() {
        windows.removeAll()
        super.tearDown()
    }

    private func editor() -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.text = "x"
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        editor.startEditing()
        return editor
    }

    /// The editor as `externalChange()` leaves it while the chooser is queued: locked and asking.
    private func lockedAndAsking(_ editor: EditorViewController) {
        editor.externalChoiceUp = true
        editor.setEditLock(.externalChange, true)
        XCTAssertFalse(editor.textView.isEditable)
    }

    /// Runs the main loop until `done` or about ten seconds.
    private func wait(_ what: String, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(done(), what)
    }

    func testGivingUpOnAnotherAlertFreesTheEditorAndLetsSaveAskAgain() {
        let editor = editor()
        editor.setEditLock(.externalChange, true)
        editor.testAlertTop = .otherAlert
        editor.testChooserTries = 0
        editor.askExternalChange(unsavedKept: true, diskKept: true)
        XCTAssertFalse(editor.externalChoiceUp, "Save must be able to ask again")
        XCTAssertTrue(editor.textView.isEditable, "the editor must not stay locked")
    }

    /// astra-585: a Save while the other version was still being copied asked a second time.
    func testTheChoiceCountsAsAskedWhileTheOtherVersionIsCopied() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("one\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        var opened = false
        doc.open { opened = $0 }
        wait("opened") { opened }
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        editor.loadViewIfNeeded()
        window.layoutIfNeeded()
        windows.append(window)
        editor.startEditing()
        editor.testAlertTop = .otherAlert
        doc.saveAutomatically = { false }
        editor.textView.text = "mine\n"
        doc.updateChangeCount(.done)
        try Data("theirs\n".utf8).write(to: url)
        var asked = false
        doc.onExternalChange = { [weak editor] in
            editor?.externalChange()
            asked = editor?.externalChoiceUp == true   // before the copy's callback
        }
        var reverted = false
        doc.revert(toContentsOf: url) { _ in reverted = true }
        wait("the change was seen") { reverted && doc.externalChangePending }
        wait("asked at once") { asked }
        doc.close()
    }

    func testGivingUpAfterWaitingFreesTheEditor() {
        let editor = editor()
        editor.setEditLock(.externalChange, true)
        editor.testAlertTop = .otherAlert
        editor.testChooserTries = 2
        editor.askExternalChange(unsavedKept: true, diskKept: true)
        XCTAssertTrue(editor.externalChoiceUp)
        XCTAssertFalse(editor.textView.isEditable)
        wait("gave up and freed the editor") { !editor.externalChoiceUp && editor.textView.isEditable }
    }

    /// GUARD: an alert that is not the chooser, given up with no onGiveUp, touches neither the choice nor the lock.
    func testGivingUpAnUnrelatedAlertLeavesTheChooserStateAlone() {
        let editor = editor()
        lockedAndAsking(editor)
        editor.testAlertTop = .otherAlert
        editor.presentWhenFree(UIAlertController(title: "t", message: nil, preferredStyle: .alert), triesLeft: 0)
        XCTAssertTrue(editor.externalChoiceUp)
        XCTAssertFalse(editor.textView.isEditable)
    }

    /// GUARD: Keep Mine still clears both.
    func testKeepMineStillClearsTheChoiceAndTheLock() {
        let editor = editor()
        lockedAndAsking(editor)
        editor.keepMineChosen(diskKept: true)
        XCTAssertFalse(editor.externalChoiceUp)
        XCTAssertTrue(editor.textView.isEditable)
    }

    /// GUARD: another alert still up while there are tries left keeps the chooser queued (nothing is freed early).
    func testWaitingKeepsTheChooserQueued() {
        let editor = editor()
        lockedAndAsking(editor)
        editor.testAlertTop = .otherAlert
        editor.presentWhenFree(UIAlertController(title: "t", message: nil, preferredStyle: .alert), triesLeft: 3)
        XCTAssertTrue(editor.externalChoiceUp)
        XCTAssertFalse(editor.textView.isEditable)
    }

    /// GUARD: the give-up reset clears only the chooser state and the edit lock, not `externalChangePending`, so
    /// an autosave after it still holds and never writes over the other app's version.
    func testAutosaveAfterGiveUpStillHoldsForTheConflict() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("original\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        doc.saveAutomatically = { true }
        doc.currentText = { "mine\n" }
        doc.text = "mine\n"
        doc.updateChangeCount(.done)
        // The other app writes its version; the document's own revert path finds a real pending change.
        try Data("theirs\n".utf8).write(to: url)
        var reverted: Bool?
        doc.revert(toContentsOf: url) { reverted = $0 }
        spin { reverted != nil }
        XCTAssertTrue(doc.externalChangePending, "the choice is pending")
        // The chooser gives up behind another alert.
        editor.setEditLock(.externalChange, true)
        editor.testAlertTop = .otherAlert
        editor.testChooserTries = 0
        editor.askExternalChange(unsavedKept: true, diskKept: true)
        // Edit, then autosave.
        doc.currentText = { "mine again\n" }
        doc.updateChangeCount(.done)
        var autosaved: Bool?
        doc.autosave { autosaved = $0 }
        spin { autosaved != nil }
        XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), "theirs\n", "the other app's bytes are still on disk")
        XCTAssertTrue(doc.externalChangePending, "still pending")
        XCTAssertTrue(doc.hasUnsavedChanges, "my text is still unsaved")
    }

    /// Runs the main loop until `done` or about ten seconds.
    private func spin(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
}
