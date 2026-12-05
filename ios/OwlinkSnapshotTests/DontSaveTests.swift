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
}
