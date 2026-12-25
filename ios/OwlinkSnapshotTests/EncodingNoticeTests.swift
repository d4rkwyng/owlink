import XCTest
import UIKit
import CedricCore

/// Not valid UTF-8: the guessed 8-bit encoding is said in a notice with
/// Reopen with Encoding… and Keep, as the Mac's encoding bar (0.5.4).
@MainActor
final class EncodingNoticeTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
    }

    private func editor(bytes: Data, name: String = "old.txt") throws -> EditorViewController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: bytes, ofType: nil)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// "café “quoted”" in Windows-1252: not UTF-8.
    private let eightBit = Data([0x63, 0x61, 0x66, 0xE9, 0x20, 0x93, 0x71, 0x94, 0x0A])

    /// opus-21: a change that came from iCloud was read in the guessed encoding again, not the picked one.
    func testAReloadKeepsThePickedEncoding() throws {
        // Neither is UTF-8, and both look like Windows-1252.
        let first = eightBit, second = eightBit + eightBit
        let e = try editor(bytes: first), doc = e.document
        XCTAssertNotEqual(doc.encoding.base, .macRoman)
        XCTAssertTrue(e.reopen(with: .macRoman, data: first))
        XCTAssertEqual(e.textView.text, TextCodec.decode(first, as: .macRoman)?.text)
        try doc.load(fromContents: second, ofType: nil)
        XCTAssertEqual(doc.text, TextCodec.decode(second, as: .macRoman)?.text)
        XCTAssertEqual(doc.encoding, .macRoman)
        XCTAssertFalse(doc.encodingGuessed)
        XCTAssertEqual(try doc.serialized(doc.text), second)
        // Another kind of file: what it is now, and the pick is over.
        let utf16 = Data([0xFF, 0xFE]) + Data("new\n".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        try doc.load(fromContents: utf16, ofType: nil)
        XCTAssertEqual(doc.text, "new\n")
        XCTAssertNil(doc.pickedEncoding)
    }

    /// Undo of Reopen: the pick is undone with it.
    func testAReloadAfterUndoOfThePickDetectsAgain() throws {
        let bytes = eightBit
        let e = try editor(bytes: bytes), doc = e.document, before = doc.encoding
        XCTAssertTrue(e.reopen(with: .macRoman, data: bytes))
        e.textView.undoManager?.undo()
        XCTAssertEqual(doc.encoding, before)
        XCTAssertNotEqual(before, .macRoman)
        try doc.load(fromContents: bytes, ofType: nil)
        XCTAssertEqual(doc.encoding, before)
        XCTAssertTrue(doc.encodingGuessed)
    }

    func testUTF8FileShowsNoNotice() throws {
        let e = try editor(bytes: Data("café\n".utf8))
        XCTAssertFalse(e.document.encodingGuessed)
        XCTAssertTrue(e.encodingNotice?.isHidden ?? true)
    }

    func testGuessShowsNoticeAndKeepHidesIt() throws {
        let e = try editor(bytes: eightBit)
        XCTAssertTrue(e.document.encodingGuessed)
        let bar = try XCTUnwrap(e.encodingNotice)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.label.text, e.encodingNoticeText)
        XCTAssertTrue(e.encodingNoticeText.contains(e.document.encoding.shortName))
        XCTAssertEqual(bar.reopenButton.menu?.children.count, TextEncoding.allCases.count)
        XCTAssertFalse(e.document.hasUnsavedChanges)
        e.keepGuessedEncoding()
        XCTAssertTrue(bar.isHidden)
        XCTAssertFalse(e.document.encodingGuessed)
        XCTAssertFalse(e.document.hasUnsavedChanges, "Keep changes nothing to save")
        // Not back after a later refresh (a reload of the same file).
        e.document.encodingGuessed = true
        e.refreshEncodingNotice()
        XCTAssertTrue(bar.isHidden)
    }

    /// astra-49: the status still said "(guessed)" after Save As Encoding.
    func testAnEncodingThatWasPickedIsNoGuess() throws {
        let editor = try editor(bytes: Data([0x63, 0x61, 0x66, 0xE9]))
        XCTAssertTrue(editor.document.encodingGuessed)
        let to = FormatChange.Format(encoding: .utf8, lineEnding: editor.document.lineEnding)
        editor.applyFormat(FormatChange(from: editor.currentFormat, to: to), actionName: "Encoding")
        XCTAssertEqual(editor.document.encoding, .utf8)
        XCTAssertFalse(editor.document.encodingGuessed)
        let undo = try XCTUnwrap(editor.textView.undoManager)
        undo.undo()
        XCTAssertTrue(editor.document.encodingGuessed, "the guess is back with the encoding it was for")
        undo.redo()
        XCTAssertFalse(editor.document.encodingGuessed)
        XCTAssertEqual(editor.document.encoding, .utf8)
    }

    func testReopenReadsTheBytesAgainAsOneUndo() throws {
        let e = try editor(bytes: eightBit)
        let guessed = e.document.encoding
        let other: TextEncoding = guessed == .latin1 ? .windows1252 : .latin1
        let before = e.textView.text ?? ""
        XCTAssertTrue(e.reopen(with: other))
        XCTAssertEqual(e.document.encoding, other)
        XCTAssertFalse(e.document.encodingGuessed)
        XCTAssertTrue(e.encodingNotice?.isHidden ?? true)
        let expected = TextCodec.decode(eightBit, as: other)?.text
        XCTAssertEqual(e.textView.text, expected)
        XCTAssertNotEqual(e.textView.text, before)
        e.textView.undoManager?.undo()
        XCTAssertEqual(e.textView.text, before)
        XCTAssertEqual(e.document.encoding, guessed)
    }

    /// Reopen reads the file as it is on disk now (not the bytes read at
    /// open), and one Undo brings back the text, the encoding and the guess.
    func testReopenReadsTheFileChangedOnDiskAndUndoRestoresTheGuess() throws {
        let e = try editor(bytes: eightBit)
        let guessed = e.document.encoding
        let before = e.textView.text ?? ""
        XCTAssertTrue(e.document.encodingGuessed)
        // Changed on disk after it was opened: "naïve" in Latin-1.
        let changed = Data([0x6E, 0x61, 0xEF, 0x76, 0x65, 0x0A])
        try changed.write(to: e.document.fileURL)
        XCTAssertTrue(e.reopen(with: .latin1))
        XCTAssertEqual(e.textView.text, TextCodec.decode(changed, as: .latin1)?.text)
        XCTAssertEqual(e.document.encoding, .latin1)
        XCTAssertFalse(e.document.encodingGuessed)
        XCTAssertTrue(e.encodingNotice?.isHidden ?? true)
        e.textView.undoManager?.undo()
        XCTAssertEqual(e.textView.text, before)
        XCTAssertEqual(e.document.encoding, guessed)
        XCTAssertTrue(e.document.encodingGuessed, "the guess is back")
        XCTAssertFalse(e.encodingNotice?.isHidden ?? true, "and its notice")
        XCTAssertFalse(e.textView.undoManager?.canUndo ?? true, "one step")
    }

    /// Straight quotes and double hyphens in the file stay as they are: the system's
    /// replace made them curly.
    func testReopenKeepsStraightQuotesAndDashes() throws {
        let bytes = Data([0x22, 0x63, 0x61, 0x66, 0xE9, 0x22]) + Data(" it's -- \"x\"\n".utf8)
        let e = try editor(bytes: bytes)
        let other: TextEncoding = e.document.encoding == .macRoman ? .latin1 : .macRoman
        let before = e.textView.text ?? ""
        XCTAssertTrue(e.reopen(with: other))
        XCTAssertEqual(e.textView.text, TextCodec.decode(bytes, as: other)?.text)
        XCTAssertNotEqual(e.textView.text, before)
        XCTAssertEqual(try e.document.serialized(e.textView.text), bytes)
        e.textView.undoManager?.undo()
        XCTAssertEqual(e.textView.text, before)
        e.textView.undoManager?.redo()
        XCTAssertEqual(e.textView.text, TextCodec.decode(bytes, as: other)?.text)
        XCTAssertEqual(e.document.encoding, other)
        XCTAssertFalse(e.document.encodingGuessed)
    }

    /// Reopen again with the same encoding changes nothing, and adds no
    /// Undo step: one Undo still brings the guess back (Sol round 2,
    /// should-fix 8).
    func testRepeatedReopenAddsNoUndoStep() throws {
        let e = try editor(bytes: eightBit)
        let guessed = e.document.encoding
        let other: TextEncoding = guessed == .latin1 ? .windows1252 : .latin1
        let before = e.textView.text ?? ""
        XCTAssertTrue(e.reopen(with: other))
        // Each Reopen is its own event (one undo group per event otherwise).
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(e.reopen(with: other))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(e.document.encoding, other)
        e.textView.undoManager?.undo()
        XCTAssertEqual(e.textView.text, before)
        XCTAssertEqual(e.document.encoding, guessed)
        XCTAssertTrue(e.document.encodingGuessed, "the guess is back after one Undo")
        XCTAssertFalse(e.textView.undoManager?.canUndo ?? true, "one step")
    }

    func testReopenAsUTF8RefusesInvalidBytes() throws {
        let e = try editor(bytes: eightBit)
        let before = e.textView.text
        XCTAssertFalse(e.reopen(with: .utf8))
        XCTAssertEqual(e.textView.text, before)
        XCTAssertTrue(e.document.encodingGuessed, "still a guess")
    }

    func testMenuOffersReopenWithEncoding() throws {
        let e = try editor(bytes: eightBit)
        let menu = e.reopenWithEncodingMenu()
        XCTAssertEqual(menu.title, EditorViewController.reopenWithEncodingTitle)
        let on = menu.children.compactMap { $0 as? UIAction }.filter { $0.state == .on }.map(\.title)
        XCTAssertEqual(on, [e.document.encoding.displayName])
        // The ••• menu has one item for it (no repeated encoding titles there).
        XCTAssertEqual(e.reopenWithEncodingAction().title, EditorViewController.reopenWithEncodingTitle)
    }
}
