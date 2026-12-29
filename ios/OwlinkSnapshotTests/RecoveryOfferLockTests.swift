import XCTest
import UIKit
import CedricCore

/// The unsaved text offered when a file opens (astra-651): until Restore or Discard is chosen its copy on disk is
/// the only one, so nothing typed may replace it, and an offer that can't be made now is made later.
@MainActor
final class RecoveryOfferLockTests: XCTestCase {
    private var window: UIWindow?
    private var editor: EditorViewController!
    private var folder: URL!
    private let onDisk = "in the file\n", draft = "typed before the crash\n"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("offer-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        SaveSafetyStores.flush()
        if let editor { SaveSafetyStores.recovery.clear(documentPath: editor.document.recoveryPath) }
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

    private var top: UIViewController? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    private var offer: UIAlertController? {
        (top as? UIAlertController).flatMap { a in a.actions.contains { $0.title == "Restore" } ? a : nil }
    }

    private var stored: String? {
        SaveSafetyStores.flush()
        return SaveSafetyStores.recovery.read(documentPath: editor.document.recoveryPath)?.text
    }

    /// What a tap on the button does, the alert going away included.
    private func tap(_ title: String, in alert: UIAlertController) throws {
        let action = try XCTUnwrap(alert.actions.first { $0.title == title })
        let block = try XCTUnwrap(action.value(forKey: "handler") as AnyObject?, "handler")
        alert.presentingViewController?.dismiss(animated: false)
        spin { alert.presentingViewController == nil }
        unsafeBitCast(block, to: (@convention(block) (UIAlertAction) -> Void).self)(action)
    }

    /// The file and its draft, opened as the document browser opens them.
    private func open(beforeShowing: ((EditorViewController) -> Void)? = nil) throws {
        let url = folder.appendingPathComponent("doc.txt")
        try Data(onDisk.utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        try SaveSafetyStores.recovery.write(RecoveryRecord(documentPath: doc.recoveryPath, displayName: "doc.txt", bookmark: nil,
                                                           savedAt: Date(), text: draft, encoding: .utf8, lineEnding: .lf,
                                                           fileIdentity: RecoveryRecord.identity(of: url)))
        let recovery = EditorViewController.reopenRecovery(for: doc, recovered: nil)
        guard case .offer? = recovery else { return XCTFail("the draft is offered") }
        editor = EditorViewController(document: doc, recovery: recovery, readModeOnOpen: false)
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = UINavigationController(rootViewController: editor)
        beforeShowing?(editor)
        w.makeKeyAndVisible()
        w.layoutIfNeeded()
        window = w
    }

    private func closeDocument() {
        var closed = false
        editor.document.close { _ in closed = true }
        spin { closed }
    }

    /// FIX: a key pressed while the alert is on its way (or under it, on a hardware keyboard) can't edit the text,
    /// so the draft on disk isn't written over.
    func testTheTextIsLockedUntilTheOfferIsAnswered() throws {
        try open()
        XCTAssertFalse(editor.textView.isEditable, "locked from the start")
        spin { self.offer != nil }
        XCTAssertFalse(editor.textView.isEditable, "locked under the alert")
        XCTAssertEqual(stored, draft)
        try tap("Restore", in: try XCTUnwrap(offer))
        XCTAssertEqual(editor.textView.text, draft)
        XCTAssertTrue(editor.textView.isEditable)
        XCTAssertEqual(stored, draft)
        closeDocument()
    }

    func testDiscardUnlocksTheText() throws {
        try open()
        spin { self.offer != nil }
        try tap("Discard", in: try XCTUnwrap(offer))
        XCTAssertEqual(editor.textView.text, onDisk)
        XCTAssertTrue(editor.textView.isEditable)
        XCTAssertNil(stored)
        // The offer isn't made again.
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        XCTAssertNil(offer)
        closeDocument()
    }

    /// FIX: another alert is up as the editor appears. UIKit refused the offer and it was never made again, and the
    /// next key press wrote over the draft.
    func testAnOfferRefusedUnderAnotherAlertIsMadeOnceThatIsGone() throws {
        let other = UIAlertController(title: "Other", message: nil, preferredStyle: .alert)
        other.addAction(UIAlertAction(title: "OK", style: .default))
        try open { editor in
            editor.testBeforeRecoveryOffer = { [weak editor] in
                editor?.testBeforeRecoveryOffer = nil
                editor?.present(other, animated: false)
            }
        }
        spin { other.presentingViewController != nil }
        XCTAssertNotNil(other.presentingViewController)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertFalse(editor.textView.isEditable)
        other.presentingViewController?.dismiss(animated: false)
        spin { self.offer != nil }
        try tap("Restore", in: try XCTUnwrap(offer, "the offer is made once the other alert is gone"))
        XCTAssertEqual(editor.textView.text, draft)
        closeDocument()
    }

    /// FIX: Restore while an iCloud conflict (or a reload) locks the file: nothing can be put back then, and the
    /// draft was not offered again, so the first edit after the conflict wrote over it.
    func testRestoreWhileTheFileIsLockedIsOfferedAgainAfterwards() throws {
        try open()
        spin { self.offer != nil }
        editor.setEditLock(.conflict, true)
        try tap("Restore", in: try XCTUnwrap(offer))
        XCTAssertEqual(editor.textView.text, onDisk, "not while the file is locked")
        XCTAssertEqual(stored, draft)
        XCTAssertNil(offer)
        editor.setEditLock(.conflict, false)
        XCTAssertFalse(editor.textView.isEditable, "nothing can be typed before the draft is offered")
        spin { self.offer != nil }
        try tap("Restore", in: try XCTUnwrap(offer, "offered again"))
        XCTAssertEqual(editor.textView.text, draft)
        XCTAssertTrue(editor.textView.isEditable)
        closeDocument()
    }

    /// Closing without an answer keeps the draft for the next time.
    func testClosingWithoutAnAnswerKeepsTheDraft() throws {
        try open()
        spin { self.offer != nil }
        var dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.closeDocument()
        spin { dismissed }
        XCTAssertTrue(dismissed)
        XCTAssertEqual(stored, draft)
    }
}
