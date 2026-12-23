import XCTest
import UIKit
import CedricCore

/// A file's encoding, BOM and line endings, kept or changed only as asked, through a recovery copy, a safety
/// copy and Reopen with Encoding.
@MainActor
final class FormatKeptTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var cleanup: [() -> Void] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        cleanup.forEach { $0() }
        cleanup = []
        SaveSafetyStores.flush()
    }

    private func editor(_ bytes: Data) throws -> EditorViewController {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("format-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("note.txt")
        try bytes.write(to: url)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: bytes, ofType: nil)
        let path = doc.recoveryPath
        cleanup.append {
            SaveSafetyStores.recovery.clear(documentPath: path)
            for c in SaveSafetyStores.copies.copies(forDocumentPath: path) { SaveSafetyStores.copies.remove(c) }
            try? FileManager.default.removeItem(at: folder)
        }
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    private func saved(_ e: EditorViewController) throws -> String {
        String(decoding: try e.document.serialized(e.textView.text), as: UTF8.self)
    }

    private let mixed = "one\ntwo\r\nthree\nfour\n"

    /// FIX: Restore put back the file's old mixed endings after they had been converted.
    func testARestoredDraftKeepsTheLineEndingThatWasChosen() throws {
        let first = try editor(Data(mixed.utf8))
        first.applyFormat(FormatChange(from: first.currentFormat, to: .init(encoding: .utf8, lineEnding: .crlf)), actionName: "Change")
        first.recoveryWriter.writeNow()
        SaveSafetyStores.flush()
        let draft = try XCTUnwrap(SaveSafetyStores.recovery.read(documentPath: first.document.recoveryPath))
        let second = try editor(Data(mixed.utf8))
        second.restoreRecovered(draft)
        XCTAssertEqual(try saved(second), "one\r\ntwo\r\nthree\r\nfour\r\n")
        second.textView.undoManager?.undo()
        XCTAssertEqual(try saved(second), mixed, "Undo: the file as it is")
    }

    /// FIX: a draft of a mixed file keeps each line's own ending.
    func testARestoredDraftKeepsMixedLineEndings() throws {
        let first = try editor(Data(mixed.utf8))
        first.textView.selectedRange = NSRange(location: 0, length: 0)
        XCTAssertTrue(first.applyTextEdit(TextEdit(range: NSRange(location: 0, length: 0), replacement: "zero ",
                                                   selection: NSRange(location: 5, length: 0)), actionName: "Typing"))
        first.recoveryWriter.writeNow()
        SaveSafetyStores.flush()
        let draft = try XCTUnwrap(SaveSafetyStores.recovery.read(documentPath: first.document.recoveryPath))
        let second = try editor(Data(mixed.utf8))
        second.restoreRecovered(draft)
        XCTAssertEqual(try saved(second), "zero " + mixed)
    }

    /// FIX: the copy of the unsaved text kept before a reload wrote every line with the most common ending.
    func testTheCopyOfUnsavedTextKeepsMixedLineEndings() throws {
        let e = try editor(Data(mixed.utf8))
        XCTAssertTrue(DocumentCopies.keepUnsaved(e.textView.text, of: e.document))
        let copy = try XCTUnwrap(SaveSafetyStores.copies.copies(forDocumentPath: e.document.recoveryPath).first)
        XCTAssertEqual(SaveSafetyStores.copies.data(for: copy).map { String(decoding: $0, as: UTF8.self) }, mixed)
    }

    /// FIX: picking UTF-8 with BOM for a file without one added a BOM at the next save, with no edit.
    func testReopenWithEncodingNeverAddsOrDropsABOM() throws {
        let e = try editor(Data("#!/bin/sh\necho hi\n".utf8))
        XCTAssertTrue(e.reopen(with: .utf8BOM))
        XCTAssertEqual(e.document.encoding, .utf8)
        XCTAssertFalse(e.document.hasUnsavedChanges)
        let b = try editor(Data([0xEF, 0xBB, 0xBF]) + Data("text\n".utf8))
        XCTAssertTrue(b.reopen(with: .utf8))
        XCTAssertEqual(b.document.encoding, .utf8BOM)
        XCTAssertFalse(b.document.hasUnsavedChanges)
    }

    /// FIX: read again in another encoding, a mixed file lost each line's own ending; Undo and Redo too.
    func testReopenWithEncodingKeepsMixedLineEndings() throws {
        let bytes = Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x61, 0x0D, 0x0A, 0x62, 0x0A])
        let e = try editor(bytes)
        let other: TextEncoding = e.document.encoding == .macRoman ? .windows1252 : .macRoman
        XCTAssertTrue(e.reopen(with: other))
        XCTAssertEqual(try e.document.serialized(e.textView.text), bytes)
        e.textView.undoManager?.undo()
        XCTAssertEqual(try e.document.serialized(e.textView.text), bytes, "Undo")
        e.textView.undoManager?.redo()
        XCTAssertEqual(try e.document.serialized(e.textView.text), bytes, "Redo")
    }
}
