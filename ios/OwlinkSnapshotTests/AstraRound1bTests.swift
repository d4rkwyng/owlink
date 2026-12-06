import XCTest
import UIKit
import CedricCore

/// Codex hunt 2026-12-05, round 1b (iOS): Use Theirs must not discard text it
/// could not keep a copy of (astra-05), and Restore Previous Version brings
/// back the version's mixed line endings (astra-11).
@MainActor
final class AstraRound1bTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var folder: URL!
    private var originalCopies: SafetyCopyStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("astra1b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        originalCopies = SaveSafetyStores.copies
        // Its own folder, and a cap small enough to refuse a few hundred bytes.
        SaveSafetyStores.copies = SafetyCopyStore(directory: folder.appendingPathComponent("copies"), maxBytes: 64)
    }

    override func tearDown() async throws {
        SaveSafetyStores.copies = originalCopies
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func editor(file name: String, bytes: String, onDisk: String? = nil) throws -> EditorViewController {
        let url = folder.appendingPathComponent(name)
        try Data((onDisk ?? bytes).utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: Data(bytes.utf8), ofType: nil)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    private func saved(_ editor: EditorViewController) throws -> String {
        String(decoding: try editor.document.serialized(editor.textView.text), as: UTF8.self)
    }

    private func presentedAlert(_ editor: EditorViewController) throws -> UIAlertController {
        for _ in 0..<200 where !(editor.presentedViewController is UIAlertController) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return try XCTUnwrap(editor.presentedViewController as? UIAlertController, "no alert came up")
    }

    // MARK: astra-11

    /// Restore Previous Version set the mixed flag but never the version's
    /// breaks, so the next save wrote every break as the most common kind.
    func testRestoreKeepsTheVersionsMixedLineEndings() throws {
        let editor = try editor(file: "r.txt", bytes: "x\ny\n")
        let version = "a\nb\r\nc\n"
        let copy = try SaveSafetyStores.copies.keep(Data(version.utf8), as: SafetyCopy(
            documentPath: editor.document.recoveryPath, displayName: "r.txt", kind: .original))
        editor.restore(copy)
        XCTAssertEqual(editor.textView.text, "a\nb\nc\n")
        XCTAssertTrue(editor.document.mixedLineEndings)
        XCTAssertEqual(try saved(editor), version, "the CRLF the version had is written back")
    }

    // MARK: astra-05

    private func changeElsewhere(_ editor: EditorViewController, theirs: String, mine: String) throws {
        editor.replaceAllText(with: mine)
        let doc = editor.document
        doc.updateChangeCount(.done)
        XCTAssertTrue(doc.hasUnsavedChanges)
        try Data(theirs.utf8).write(to: doc.fileURL)
        // What UIDocument calls when the file changed under unsaved edits.
        doc.revert(toContentsOf: doc.fileURL)
        XCTAssertTrue(doc.externalChangePending)
    }

    /// A text over the copy cap can't be kept, so Use Theirs (which discards
    /// it) is not offered, nothing is reloaded, and the text stays.
    func testUseTheirsIsNotOfferedWhenTheTextCouldNotBeKept() throws {
        let editor = try editor(file: "big.txt", bytes: "mine\n", onDisk: "mine\n")
        let mine = String(repeating: "my unsaved line\n", count: 20)   // 320 bytes, cap 64
        try changeElsewhere(editor, theirs: "theirs\n", mine: mine)
        let alert = try presentedAlert(editor)
        XCTAssertNil(alert.actions.first { $0.title == "Use Theirs" }, "Use Theirs would discard text with no copy")
        XCTAssertNotNil(alert.actions.first { $0.title == "Keep Mine" })
        XCTAssertFalse(alert.message?.contains("Both are kept") ?? true, alert.message ?? "nil")
        XCTAssertEqual(editor.textView.text, mine, "the text is still here")
        XCTAssertTrue(SaveSafetyStores.copies.all().filter { $0.kind == .unsavedText }.isEmpty, "precondition: no copy was made")
        editor.presentedViewController?.dismiss(animated: false)
    }

    /// A text the store keeps is offered both ways, as before.
    func testUseTheirsIsOfferedWhenTheTextWasKept() throws {
        let editor = try editor(file: "small.txt", bytes: "mine\n")
        try changeElsewhere(editor, theirs: "theirs\n", mine: "mine, edited\n")
        let alert = try presentedAlert(editor)
        XCTAssertNotNil(alert.actions.first { $0.title == "Use Theirs" })
        XCTAssertNotNil(alert.actions.first { $0.title == "Keep Mine" })
        XCTAssertEqual(SaveSafetyStores.copies.all().filter { $0.kind == .unsavedText }.count, 1)
        editor.presentedViewController?.dismiss(animated: false)
    }
}
