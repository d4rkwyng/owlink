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
        lockedAndAsking(editor)
        editor.testAlertTop = .otherAlert
        let alert = UIAlertController(title: "t", message: nil, preferredStyle: .alert)
        editor.presentWhenFree(alert, triesLeft: 0)
        XCTAssertFalse(editor.externalChoiceUp, "Save must be able to ask again")
        XCTAssertTrue(editor.textView.isEditable, "the editor must not stay locked")
    }

    func testGivingUpAfterWaitingFreesTheEditor() {
        let editor = editor()
        lockedAndAsking(editor)
        editor.testAlertTop = .otherAlert
        editor.presentWhenFree(UIAlertController(title: "t", message: nil, preferredStyle: .alert), triesLeft: 2)
        wait("gave up and freed the editor") { !editor.externalChoiceUp && editor.textView.isEditable }
    }

    /// GUARD: Keep Mine still clears both.
    func testKeepMineStillClearsTheChoiceAndTheLock() throws {
        let editor = editor()
        lockedAndAsking(editor)
        var captured: UIAlertController?
        editor.testCaptureAlert = { captured = $0 }
        editor.askExternalChange(unsavedKept: true, diskKept: true)
        let alert = try XCTUnwrap(captured)
        let keepMine = try XCTUnwrap(alert.actions.first { $0.title == "Keep Mine" })
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let handler = try XCTUnwrap(keepMine.value(forKey: "handler"))
        unsafeBitCast(handler as AnyObject, to: Handler.self)(keepMine)
        XCTAssertFalse(editor.externalChoiceUp)
        XCTAssertTrue(editor.textView.isEditable)
    }

    /// GUARD: a different alert that is still up while there are tries left keeps waiting (nothing is freed early).
    func testWaitingKeepsTheChooserQueued() {
        let editor = editor()
        lockedAndAsking(editor)
        editor.testAlertTop = .otherAlert
        editor.presentWhenFree(UIAlertController(title: "t", message: nil, preferredStyle: .alert), triesLeft: 3)
        XCTAssertTrue(editor.externalChoiceUp)
        XCTAssertFalse(editor.textView.isEditable)
    }
}
