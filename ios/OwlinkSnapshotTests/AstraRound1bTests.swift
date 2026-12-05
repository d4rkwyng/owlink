import XCTest
import UIKit
import CedricCore

/// Codex hunt 2026-12-05, round 1b (iOS): Restore Previous Version brings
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
}
