import XCTest
import UIKit
import CedricCore

/// ios-reask-01: closing, leaving the app and Save while Keep Mine / Use Theirs is up, in a real editor.
/// `ConflictAutosaveTests` covers the document alone. My text must survive every time, and theirs stay on disk.
@MainActor
final class PendingChoiceEditorTests: XCTestCase {
    private var window: UIWindow?
    private var editor: EditorViewController!
    private var url: URL!
    private var folder: URL!
    private var savedSetting = true
    private var savedCopies: SafetyCopyStore?
    private let mine = "typed here, not on disk\n", theirs = "from the other app\n"

    override func setUp() async throws {
        savedSetting = AppSettings.saveAutomatically
        AppSettings.saveAutomatically = true
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pending-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        SaveSafetyStores.flush()
        savedCopies = SaveSafetyStores.copies
        SaveSafetyStores.copies = SafetyCopyStore(directory: folder.appendingPathComponent("copies"))
    }

    override func tearDown() async throws {
        SaveSafetyStores.flush()
        if let editor { SaveSafetyStores.recovery.clear(documentPath: editor.document.recoveryPath) }
        if let savedCopies { SaveSafetyStores.copies = savedCopies }
        AppSettings.saveAutomatically = savedSetting
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        editor = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func spin(_ seconds: TimeInterval = 10, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private var alert: UIAlertController? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top as? UIAlertController
    }

    private var disk: String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    private func openWithPendingChoice() throws {
        url = folder.appendingPathComponent("doc.txt")
        try Data("original\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        editor = EditorViewController(document: doc, readModeOnOpen: false)
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = UINavigationController(rootViewController: editor)
        w.makeKeyAndVisible()
        w.layoutIfNeeded()
        window = w
        editor.replaceAllText(with: mine)
        doc.updateChangeCount(.done)
        try Data(theirs.utf8).write(to: url)
        doc.revert(toContentsOf: url)
        spin { self.alert != nil }
        XCTAssertNotNil(alert, "Keep Mine / Use Theirs is up")
        XCTAssertTrue(doc.externalChangePending)
    }

    /// In the test itself: an async tearDown holds the main queue the document answers on.
    private func closeDocument() {
        var closed = false
        editor.document.close { _ in closed = true }
        spin { closed }
    }

    private func draft() -> String? {
        SaveSafetyStores.flush()
        return SaveSafetyStores.recovery.read(documentPath: editor.document.recoveryPath)?.text
    }

    func testClosingKeepsMyTextAsADraft() throws {
        try openWithPendingChoice()
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.closeDocument()
        spin { dismissed }
        XCTAssertTrue(dismissed, "it closes")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(disk, theirs)
        XCTAssertEqual(draft(), mine)
    }

    func testLeavingTheAppKeepsMyTextAsADraft() throws {
        try openWithPendingChoice()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        var result: Bool?
        editor.document.autosave { result = $0 }   // as UIKit does when the app goes to the background
        spin { result != nil }
        XCTAssertEqual(result, false)
        XCTAssertEqual(disk, theirs)
        XCTAssertEqual(draft(), mine)
        XCTAssertTrue(editor.document.externalChangePending && editor.document.hasUnsavedChanges)
        XCTAssertNotNil(alert, "still asking")
        closeDocument()
    }

    /// Save (a keyboard's Command-S) while the question is up: nothing is written, and it isn't asked twice.
    func testSaveWritesNothingAndKeepsTheQuestion() throws {
        try openWithPendingChoice()
        let first = alert
        editor.saveDocument()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(disk, theirs)
        XCTAssertEqual(editor.textView.text, mine)
        XCTAssertTrue(alert === first, "the same question, not a second one")
        XCTAssertTrue(editor.document.externalChangePending && editor.document.hasUnsavedChanges)
        closeDocument()
    }
}
