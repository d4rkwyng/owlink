import XCTest
import UIKit
import CedricCore

/// Regression tests for Mediums wave 6 (iOS version restore, revert, and Keep Mine):
/// - astra-111: Undo after Restore Previous Version restores the original mixed/CRLF line breaks (and Redo brings back the restored breaks).
/// - astra-112: Revert to Opened Version adopts the opened version's mixed line breaks (and Undo restores the previous breaks).
/// - astra-424: Keep Mine saves the user's version over the external edit even when Save Automatically is off.
@MainActor
final class MedWave6SaveFilesTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var folder: URL!
    private var originalCopies: SafetyCopyStore!
    private var originalSaveAutomatically: Bool!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("med-wave6-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        originalCopies = SaveSafetyStores.copies
        SaveSafetyStores.copies = SafetyCopyStore(directory: folder.appendingPathComponent("copies"))
        originalSaveAutomatically = AppSettings.saveAutomatically
    }

    override func tearDown() async throws {
        AppSettings.saveAutomatically = originalSaveAutomatically
        SaveSafetyStores.copies = originalCopies
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func spin(until done: () -> Bool, seconds: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func editor(file name: String, bytes: String) throws -> EditorViewController {
        let url = folder.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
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

    private func openedEditor(file name: String, bytes: String) throws -> (EditorViewController, TextDocument, URL) {
        let url = folder.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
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
        return (editor, doc, url)
    }

    private func close(_ doc: TextDocument) {
        var closed = false
        doc.close { _ in closed = true }
        spin { closed }
    }

    private func saved(_ editor: EditorViewController) throws -> String {
        String(decoding: try editor.document.serialized(editor.textView.text), as: UTF8.self)
    }

    // MARK: astra-111

    /// Undo after Restore Previous Version brings back the original CRLF line breaks
    /// (and Redo brings back the restored version's breaks).
    func testUndoAfterRestoreRestoresOriginalMixedLineEndings() throws {
        let original = "orig1\r\norig2\norig3\n"
        let restored = "old1\nold2\n"
        let editor = try editor(file: "undo-restore.txt", bytes: original)
        XCTAssertEqual(try saved(editor), original)

        let copy = try SaveSafetyStores.copies.keep(Data(restored.utf8), as: SafetyCopy(
            documentPath: editor.document.recoveryPath, displayName: "undo-restore.txt", kind: .original))

        editor.restore(copy)
        XCTAssertEqual(try saved(editor), restored)

        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "orig1\norig2\norig3\n")
        XCTAssertTrue(editor.document.mixedLineEndings)
        XCTAssertEqual(try saved(editor), original, "Undo after Restore must keep the original CRLF break")

        editor.textView.undoManager?.redo()
        XCTAssertEqual(try saved(editor), restored, "Redo restores the previous version's line endings")
    }

    /// Mixed-to-mixed restore where both versions have mixedLineEndings == true (so FormatChange
    /// does not fire): Undo must still restore the original CRLF positions and Redo the restored ones.
    func testUndoAfterMixedToMixedRestoreRestoresOriginalMixedLineEndings() throws {
        let original = "orig1\r\norig2\norig3\n"
        let restored = "old1\nold2\r\nold3\n"
        let editor = try editor(file: "undo-restore-mixed.txt", bytes: original)

        let copy = try SaveSafetyStores.copies.keep(Data(restored.utf8), as: SafetyCopy(
            documentPath: editor.document.recoveryPath, displayName: "undo-restore-mixed.txt", kind: .original))

        editor.restore(copy)
        XCTAssertEqual(try saved(editor), restored)

        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), original, "Undo after mixed-to-mixed Restore must restore original CRLF positions")

        editor.textView.undoManager?.redo()
        XCTAssertEqual(try saved(editor), restored, "Redo after mixed-to-mixed Restore must restore the copy's CRLF positions")
    }

    // MARK: astra-473

    /// A version that differs from the file only in which line ends in CRLF is written by Save.
    func testRestoringAVersionWithOnlyOtherLineBreaksIsSaved() throws {
        let original = "a\r\nb\nc\n", restored = "a\nb\r\nc\n"
        AppSettings.saveAutomatically = false
        let (editor, doc, url) = try openedEditor(file: "breaks-only.txt", bytes: original)
        func save() throws -> String {
            var ok: Bool?
            doc.save(to: url, for: .forOverwriting) { ok = $0 }
            spin { ok != nil }
            XCTAssertEqual(ok, true)
            return String(decoding: try Data(contentsOf: url), as: UTF8.self)
        }
        let copy = try SaveSafetyStores.copies.keep(Data(restored.utf8), as: SafetyCopy(
            documentPath: doc.recoveryPath, displayName: "breaks-only.txt", kind: .original))
        editor.restore(copy)
        XCTAssertTrue(doc.hasUnsavedChanges)
        XCTAssertEqual(try save(), restored)
        XCTAssertFalse(doc.hasUnsavedChanges)
        editor.textView.undoManager?.undo()
        XCTAssertTrue(doc.hasUnsavedChanges)
        XCTAssertEqual(try save(), original)
        XCTAssertFalse(doc.hasUnsavedChanges)
        // A CRLF deleted by typing and put back by Undo is no change, and it is a CRLF again.
        let tv = editor.textView, all = NSRange(location: 0, length: 3)
        XCTAssertTrue(editor.textView(tv, shouldChangeTextIn: all, replacementText: ""))
        tv.selectedRange = all
        tv.deleteBackward()
        spin(until: { false }, seconds: 0.3)
        XCTAssertEqual(tv.text, "\nc\n")
        XCTAssertTrue(doc.hasUnsavedChanges)
        tv.undoManager?.undo()
        spin(until: { false }, seconds: 0.3)
        XCTAssertEqual(tv.text, "a\nb\nc\n")
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(try saved(editor), original)
    }

    // MARK: astra-112

    /// Revert to Opened Version adopts the opened version's mixed CRLF/LF line breaks,
    /// and Undo restores the pre-revert mixed line breaks.
    func testRevertToOpenedAdoptsOpenedMixedLineEndingsAndSupportsUndo() throws {
        let opened = "open1\r\nopen2\nopen3\n"
        let edited = "mid1\nmid2\r\nmid3\n"
        let editor = try editor(file: "revert-mixed.txt", bytes: opened)

        // Replace with a different mixed-endings version (e.g. via Restore) so lineBreaks differs from opened.
        let midCopy = try SaveSafetyStores.copies.keep(Data(edited.utf8), as: SafetyCopy(
            documentPath: editor.document.recoveryPath, displayName: "revert-mixed.txt", kind: .original))
        editor.restore(midCopy)
        XCTAssertEqual(try saved(editor), edited)

        editor.revertToOpened()
        XCTAssertEqual(editor.textView.text, "open1\nopen2\nopen3\n")
        XCTAssertTrue(editor.document.mixedLineEndings)
        XCTAssertEqual(try saved(editor), opened, "Revert to Opened Version must adopt the opened version's CRLF break")

        editor.textView.undoManager?.undo()
        XCTAssertEqual(try saved(editor), edited, "Undo after Revert to Opened Version must restore the pre-revert CRLF break")
    }

    // MARK: astra-853

    private func toasts(in view: UIView) -> [String] {
        ((view as? PaddingLabel)?.text.map { [$0] } ?? []) + view.subviews.flatMap { toasts(in: $0) }
    }

    /// "Kept your version." is said once the version is saved, and not at
    /// all when the save fails.
    func testKeepMineSaysItKeptTheVersionOnlyOnceItIsSaved() throws {
        // The copy of the other version can be made; only the save fails.
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("copies"), withIntermediateDirectories: true)
        for automatically in [true, false] {
            for fails in [true, false] {
                let name = "automatic \(automatically), fails \(fails)"
                AppSettings.saveAutomatically = automatically
                let (editor, doc, url) = try openedEditor(file: "keep-\(automatically)-\(fails).txt", bytes: "original\n")
                editor.replaceAllText(with: "mine\n")
                doc.updateChangeCount(.done)
                try Data("theirs\n".utf8).write(to: url)
                var reverted: Bool?
                doc.revert(toContentsOf: url) { reverted = $0 }
                spin { reverted != nil }
                XCTAssertTrue(doc.externalChangePending, name)
                if fails { XCTAssertEqual(chmod(url.path, 0o444), 0); XCTAssertEqual(chmod(folder.path, 0o555), 0) }
                defer { chmod(folder.path, 0o755); chmod(url.path, 0o644) }

                editor.keepMineChosen(diskKept: true)
                let said = { self.toasts(in: editor.view).contains(String(localized: "Kept your version.")) }
                XCTAssertFalse(said(), "\(name): nothing is saved yet")
                if fails {
                    spin { !editor.saveErrorBanner.isHidden }
                    XCTAssertFalse(editor.saveErrorBanner.isHidden, "\(name): the strip says it isn’t saved")
                    XCTAssertFalse(said(), name)
                } else {
                    spin { said() }
                    XCTAssertTrue(said(), name)
                    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "mine\n", name)
                }
                chmod(folder.path, 0o755)
                chmod(url.path, 0o644)
                close(doc)
            }
        }
    }

    // MARK: astra-187

    /// A close for another file that stopped without a word (its save
    /// failed) left that file waiting: Back, much later, opened it.
    func testBackDoesNotOpenAFileAnEarlierCloseWasFor() throws {
        AppSettings.saveAutomatically = true
        let (editor, _, _) = try openedEditor(file: "back.txt", bytes: "text\n")
        var opened = 0, dismissed = false
        editor.dismissEditorForTests = { done in dismissed = true; done() }
        editor.afterClose = { opened += 1 }
        editor.closeDocument()
        spin { dismissed }
        XCTAssertTrue(dismissed)
        XCTAssertEqual(opened, 0)
    }

    // MARK: astra-424

    /// Keep Mine promises to save the user's version over the other one; with Save Automatically
    /// off, choosing Keep Mine must actually write the user's version to disk.
    func testKeepMineSavesOverExternalEditWhenSaveAutomaticallyIsOff() throws {
        AppSettings.saveAutomatically = false
        let (editor, doc, url) = try openedEditor(file: "keep-mine-manual.txt", bytes: "original\n")
        defer { close(doc) }
        XCTAssertFalse(doc.saveAutomatically())

        editor.replaceAllText(with: "mine\n")
        doc.updateChangeCount(.done)
        XCTAssertTrue(doc.hasUnsavedChanges)

        try Data("theirs\n".utf8).write(to: url)
        var reverted: Bool?
        doc.revert(toContentsOf: url) { reverted = $0 }
        spin { reverted != nil }
        XCTAssertTrue(doc.externalChangePending, "conflict choice is pending")

        editor.keepMineChosen(diskKept: true)
        spin(until: { (try? String(contentsOf: url, encoding: .utf8)) == "mine\n" }, seconds: 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "mine\n",
                       "Keep Mine must write the user's version to disk even when Save Automatically is off")
        spin(until: { !doc.hasUnsavedChanges }, seconds: 5)
        XCTAssertFalse(doc.hasUnsavedChanges, "document should be clean after Keep Mine saves")
    }
}
