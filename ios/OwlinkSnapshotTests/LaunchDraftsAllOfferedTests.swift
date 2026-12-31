import XCTest
import UIKit
import CedricCore

/// Every draft left by a crash is offered in the launch that finds it, and its text can always be reached:
/// after another one was restored, when its file can't be opened, and when another file is at its path.
@MainActor
final class LaunchDraftsAllOfferedTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var cleanup: [() -> Void] = []
    private var folder: URL!
    /// The alerts shown, in order. With no app scene here a dismissal never finishes, so they are caught instead.
    private var alerts: [UIAlertController] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        RecoveryOffer.present = { [weak self] alert, _ in self?.alerts.append(alert) }
        // Only this test's drafts are offered.
        SaveSafetyStores.flush()
        for r in SaveSafetyStores.recovery.all() { SaveSafetyStores.recovery.clear(documentPath: r.documentPath) }
        for d in SaveSafetyStores.recovery.foreignDrafts() { SaveSafetyStores.recovery.discard(d) }
    }

    override func tearDown() async throws {
        RecoveryOffer.skipLaunchOffer()
        RecoveryOffer.present = RecoveryOffer.reallyPresent
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        cleanup.forEach { $0() }
        cleanup = []
        SaveSafetyStores.flush()
        for r in SaveSafetyStores.recovery.all() { SaveSafetyStores.recovery.clear(documentPath: r.documentPath) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func spin(until done: () -> Bool, seconds: TimeInterval = 15) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// A file, and the draft a crash left for it. `age`: the newest is offered first.
    @discardableResult
    private func leaveDraft(_ name: String, text: String, age: TimeInterval) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("saved \(name)\n".utf8).write(to: url)
        try SaveSafetyStores.recovery.write(RecoveryRecord(
            documentPath: url.standardizedFileURL.path, displayName: name, bookmark: try url.bookmarkData(options: .minimalBookmark),
            savedAt: Date(timeIntervalSinceNow: -age), text: text, encoding: .utf8, lineEnding: .lf,
            fileIdentity: RecoveryRecord.identity(of: url)))
        return url
    }

    private func draft(_ url: URL) -> RecoveryRecord? { SaveSafetyStores.recovery.read(documentPath: url.standardizedFileURL.path) }

    private func window(_ root: UIViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = root
        window.makeKeyAndVisible()
        windows.append(window)
    }

    /// The document browser as it appears at launch.
    private func browser() -> DocumentBrowserViewController {
        let b = DocumentBrowserViewController()
        RecoveryOffer.skipLaunchOffer()
        window(b)
        RecoveryOffer.resetForTests()
        RecoveryOffer.offerLeftovers(from: b)
        return b
    }

    /// The next alert, taken off the list.
    private func nextAlert(titled part: String, file: StaticString = #filePath, line: UInt = #line) throws -> UIAlertController {
        spin(until: { !alerts.isEmpty }, seconds: 5)
        let a = try XCTUnwrap(alerts.first, "an alert about \(part)", file: file, line: line)
        XCTAssertTrue(a.title?.contains(part) == true, a.title ?? "nil", file: file, line: line)
        alerts.removeFirst()
        return a
    }

    private func tap(_ title: String, in alert: UIAlertController, file: StaticString = #filePath, line: UInt = #line) throws {
        let action = try XCTUnwrap(alert.actions.first { $0.title == title }, "\(title) in \(alert.actions.map(\.title))", file: file, line: line)
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let block = try XCTUnwrap(action.value(forKey: "handler") as AnyObject?, "handler", file: file, line: line)
        unsafeBitCast(block, to: Handler.self)(action)
    }

    /// FIX: Restore opened the first draft's document, and the others weren't offered again in that launch.
    func testTheNextDraftIsOfferedOnceTheRestoredOneIsClosed() throws {
        try leaveDraft("first.txt", text: "first draft\n", age: 10)
        try leaveDraft("second.txt", text: "second draft\n", age: 20)
        let b = browser()
        try tap("Restore", in: nextAlert(titled: "first.txt"))
        spin { (b.presentedViewController as? UINavigationController)?.viewControllers.first is EditorViewController }
        let editor = try XCTUnwrap((b.presentedViewController as? UINavigationController)?.viewControllers.first as? EditorViewController)
        editor.document.closeWithoutSaving = true
        editor.document.close(completionHandler: nil)
        XCTAssertTrue(alerts.isEmpty, "nothing is offered over the editor")
        // The browser shows again (viewDidAppear).
        RecoveryOffer.offerLeftovers(from: b)
        let next = try nextAlert(titled: "second.txt")
        XCTAssertEqual(next.actions.map(\.title), ["Discard", "Restore"])
        try tap("Discard", in: next)
        RecoveryOffer.offerLeftovers(from: b)
        XCTAssertTrue(alerts.isEmpty, "each draft is offered once")
    }

    /// FIX: another file took the path while the alert was up, and Restore put the draft into it.
    func testRestoreLooksAgainAtTheFileThatIsThere() throws {
        let url = try leaveDraft("first.txt", text: "first draft\n", age: 10)
        let b = browser()
        let alert = try nextAlert(titled: "first.txt")
        let other = folder.appendingPathComponent("other.txt")
        try Data("from another device\n".utf8).write(to: other)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: other)
        try tap("Restore", in: alert)
        let next = try nextAlert(titled: "file that was at this path")
        XCTAssertTrue(next.actions.contains { $0.title == "Copy Text" })
        XCTAssertNil(b.presentedViewController)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "from another device\n")
        XCTAssertEqual(draft(url)?.text, "first draft\n", "the draft is kept")
    }

    /// FIX: a file that is there but can't be opened (offline in iCloud, say) said only that it couldn't be
    /// opened, and there was no way to the draft's text. Nor were the other drafts offered.
    func testADraftWhoseFileCannotBeOpenedCanBeCopiedAndIsKept() throws {
        let url = try leaveDraft("offline.txt", text: "offline draft\n", age: 10)
        try leaveDraft("second.txt", text: "second draft\n", age: 20)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        _ = browser()
        try tap("Restore", in: nextAlert(titled: "offline.txt"))
        let failed = try nextAlert(titled: "Couldn’t open")
        XCTAssertEqual(failed.actions.map(\.title), ["Later", "Copy Text"])
        try tap("Copy Text", in: failed)
        // (These tests run without an app, so without a pasteboard to read back.)
        XCTAssertEqual(draft(url)?.text, "offline draft\n", "kept: the file may open next time")
        _ = try nextAlert(titled: "second.txt")
    }

    /// FIX: opening a file whose draft was made for the file it replaced said nothing about the draft.
    func testOpeningAReplacedFileOffersTheTextOfItsOldDraft() throws {
        let url = try leaveDraft("notes.txt", text: "typed before the file was replaced\n", age: 10)
        try Data("rewritten elsewhere\n".utf8).write(to: url, options: .atomic)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        cleanup.append { doc.close(completionHandler: nil) }
        let editor = EditorViewController(document: doc, recovery: EditorViewController.reopenRecovery(for: doc, recovered: nil),
                                          readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        window(nav)
        let a = try nextAlert(titled: "Unsaved text")
        XCTAssertEqual(a.actions.map(\.title), ["Discard", "Later", "Copy Text"], "never Restore: it is another file")
        try tap("Later", in: a)
        XCTAssertEqual(draft(url)?.text, "typed before the file was replaced\n")
        XCTAssertEqual(editor.textView.text, "rewritten elsewhere\n")
        XCTAssertFalse(doc.hasUnsavedChanges)
    }

    /// FIX (astra-880): "Restore?" was asked although there was no file to restore into; only the tap said so.
    func testADraftWithNoFileToRestoreIntoIsNeverOfferedAsRestore() throws {
        let replaced = try leaveDraft("notes.txt", text: "typed before the file was replaced\n", age: 10)
        try Data("rewritten elsewhere\n".utf8).write(to: replaced, options: .atomic)
        let gone = try leaveDraft("gone.txt", text: "typed before the file went\n", age: 20)
        try FileManager.default.removeItem(at: gone)
        try leaveDraft("here.txt", text: "third draft\n", age: 30)
        _ = browser()
        let first = try nextAlert(titled: "Unsaved text")
        XCTAssertEqual(first.actions.map(\.title), ["Discard", "Later", "Copy Text"])
        try tap("Later", in: first)
        let second = try nextAlert(titled: "Couldn’t find gone.txt")
        XCTAssertEqual(second.actions.map(\.title), ["Discard", "Later", "Copy Text"])
        try tap("Discard", in: second)
        _ = try nextAlert(titled: "here.txt. Restore?")
        XCTAssertEqual(draft(replaced)?.text, "typed before the file was replaced\n", "Later keeps it")
        XCTAssertNil(draft(gone))
        XCTAssertEqual(try String(contentsOf: replaced, encoding: .utf8), "rewritten elsewhere\n")
    }

    /// GUARD: a replaced file that already holds the draft's text has nothing to offer.
    func testAReplacedFileThatHoldsTheDraftOffersNothing() throws {
        let url = try leaveDraft("notes.txt", text: "same text\n", age: 10)
        try Data("same text\n".utf8).write(to: url, options: .atomic)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        cleanup.append { doc.close(completionHandler: nil) }
        XCTAssertNil(EditorViewController.reopenRecovery(for: doc, recovered: nil))
    }

    /// FIX (astra-624): each draft's whole file was read on the main thread before anything was offered.
    func testTheFileIsComparedOffTheMainThread() throws {
        try leaveDraft("first.txt", text: "first draft\n", age: 10)
        _ = browser()
        XCTAssertTrue(alerts.isEmpty, "the check is still to come")
        _ = try nextAlert(titled: "first.txt")
    }

    /// One the file already holds is cleared without a word, and the next one offered.
    func testADraftItsFileHoldsIsSkipped() throws {
        let same = try leaveDraft("same.txt", text: "saved same.txt\n", age: 10)
        try leaveDraft("second.txt", text: "second draft\n", age: 20)
        _ = browser()
        _ = try nextAlert(titled: "second.txt")
        XCTAssertNil(draft(same))
    }

    /// A document opened while the check runs isn't covered by the question; it comes when the browser shows again.
    func testNothingIsOfferedOverADocumentOpenedMeanwhile() throws {
        try leaveDraft("first.txt", text: "first draft\n", age: 10)
        let other = folder.appendingPathComponent("other.txt")
        try Data("other\n".utf8).write(to: other)
        let b = browser()
        b.presentDocument(at: other, viewerChecked: true)
        spin { (b.presentedViewController as? UINavigationController)?.viewControllers.first is EditorViewController }
        spin(until: { !alerts.isEmpty }, seconds: 1)
        XCTAssertTrue(alerts.isEmpty)
        let editor = try XCTUnwrap((b.presentedViewController as? UINavigationController)?.viewControllers.first as? EditorViewController)
        editor.document.closeWithoutSaving = true
        editor.document.close(completionHandler: nil)
        RecoveryOffer.offerLeftovers(from: b)
        _ = try nextAlert(titled: "first.txt")
    }

    /// The last file turned out to be binary, so Owlink asks about it, with unsaved text left too: one question at a time.
    private func reopenABinaryFile() throws -> (browser: DocumentBrowserViewController, asked: UIAlertController) {
        try leaveDraft("first.txt", text: "first draft\n", age: 10)
        let binary = folder.appendingPathComponent("last.dat")
        try Data([0, 1, 2, 0, 255, 254, 0, 7] + [UInt8](repeating: 0, count: 600)).write(to: binary)
        let b = DocumentBrowserViewController()
        RecoveryOffer.skipLaunchOffer()
        window(b)
        RecoveryOffer.resetForTests()
        b.reopenLastDocument(at: binary)
        let asked = try nextAlert(titled: "binary file")
        spin(until: { !alerts.isEmpty }, seconds: 1)
        XCTAssertTrue(alerts.isEmpty, "the draft is offered over the question about the last file")
        return (b, asked)
    }

    func testTheDraftIsOfferedAfterTheQuestionAboutABinaryLastFile() throws {
        let (_, asked) = try reopenABinaryFile()
        try tap("Cancel", in: asked)
        _ = try nextAlert(titled: "first.txt")
    }

    func testTheDraftIsOfferedOnceABinaryLastFileOpenedAsTextIsClosed() throws {
        let (b, asked) = try reopenABinaryFile()
        try tap("Open as Text", in: asked)
        spin { (b.presentedViewController as? UINavigationController)?.viewControllers.first is EditorViewController }
        let editor = try XCTUnwrap((b.presentedViewController as? UINavigationController)?.viewControllers.first as? EditorViewController)
        XCTAssertTrue(alerts.isEmpty, "nothing is offered over the editor")
        editor.document.closeWithoutSaving = true
        editor.document.close(completionHandler: nil)
        RecoveryOffer.offerLeftovers(from: b)
        _ = try nextAlert(titled: "first.txt")
    }

    /// Two iPad windows at launch, one reopening its document: the draft is offered by the one that shows its
    /// browser, once the other is done. Never by the one whose document is about to appear: the question came up
    /// first, and the document didn't.
    func testTheDraftIsOfferedByTheWindowThatShowsItsBrowser() throws {
        try leaveDraft("first.txt", text: "first draft\n", age: 10)
        let reopening = DocumentBrowserViewController(), idle = DocumentBrowserViewController()
        RecoveryOffer.skipLaunchOffer()
        window(reopening)
        window(idle)
        spin(until: { false }, seconds: 0.5)
        RecoveryOffer.resetForTests()
        RecoveryOffer.reopenStarted(reopening)
        RecoveryOffer.offerLeftovers(from: reopening)
        RecoveryOffer.reopenFinished(opened: true, browser: reopening)
        spin(until: { !alerts.isEmpty }, seconds: 1)
        XCTAssertTrue(alerts.isEmpty, "over the document that is about to appear")

        RecoveryOffer.reopenStarted(reopening)
        RecoveryOffer.offerLeftovers(from: idle)
        spin(until: { !alerts.isEmpty }, seconds: 1)
        XCTAssertTrue(alerts.isEmpty, "the draft may be the document being reopened")
        RecoveryOffer.reopenFinished(opened: true, browser: reopening)
        _ = try nextAlert(titled: "first.txt")
    }
}
