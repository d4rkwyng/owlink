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
}
