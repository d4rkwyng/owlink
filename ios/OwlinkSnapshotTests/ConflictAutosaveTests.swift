import XCTest
import UIKit
import CedricCore

/// astra-51: while Keep Mine / Use Theirs is pending, nothing (autosave or Save) writes over the
/// other app's version on disk, and nothing reports Saved. After Keep Mine the text is written.
@MainActor
final class ConflictAutosaveTests: XCTestCase {
    private func spin(until done: () -> Bool, seconds: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func disk(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    /// An opened document with unsaved "mine", the other app's "theirs" on disk, and the choice pending.
    private func pendingConflict() throws -> (TextDocument, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("original\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        doc.saveAutomatically = { true }
        doc.currentText = { "mine\n" }
        doc.text = "mine\n"
        doc.updateChangeCount(.done)
        try Data("theirs\n".utf8).write(to: url)
        var reverted: Bool?
        doc.revert(toContentsOf: url) { reverted = $0 }
        spin { reverted != nil }
        XCTAssertTrue(doc.externalChangePending, "the choice is pending")
        return (doc, url)
    }

    private func close(_ doc: TextDocument) {
        var closed = false
        doc.close { _ in closed = true }
        spin { closed }
    }

    func testAutosaveWaitsForTheConflictChoiceThenWritesAfterKeepMine() throws {
        let (doc, url) = try pendingConflict()
        var saved = 0
        doc.onSaved = { saved += 1 }
        var autosaved: Bool?
        doc.autosave { autosaved = $0 }
        spin { autosaved != nil }
        XCTAssertEqual(try disk(url), "theirs\n", "autosave left their version")
        XCTAssertEqual(autosaved, false, "an autosave that wrote nothing says so")
        XCTAssertTrue(doc.hasUnsavedChanges, "my text is still unsaved")
        XCTAssertEqual(saved, 0, "no saved indicator")
        XCTAssertTrue(doc.externalChangePending, "still pending")
        // Keep Mine saves right after, with no further autosave call.
        doc.keepMineAfterExternalChange()
        spin { (try? self.disk(url)) == "mine\n" }
        XCTAssertEqual(try disk(url), "mine\n", "after Keep Mine the text is written")
        spin { !doc.hasUnsavedChanges }
        XCTAssertFalse(doc.hasUnsavedChanges)
        close(doc)
    }

    func testSaveDuringAPendingChoiceLeavesTheirFileAndKeepsTheChoicePending() throws {
        let (doc, url) = try pendingConflict()
        var saved = 0, held = 0
        doc.onSaved = { saved += 1 }
        doc.onSaveHeldForConflict = { held += 1 }
        var result: Bool?
        doc.save(to: url, for: .forOverwriting) { result = $0 }
        spin { result != nil }
        spin(until: { held > 0 }, seconds: 2)
        XCTAssertEqual(result, false, "Save did not succeed")
        XCTAssertEqual(try disk(url), "theirs\n", "their file is unchanged")
        XCTAssertEqual(saved, 0, "never shown as Saved")
        XCTAssertEqual(held, 1, "the editor is told to bring the chooser forward")
        XCTAssertTrue(doc.externalChangePending, "the choice is still pending")
        XCTAssertTrue(doc.hasUnsavedChanges, "my text is still unsaved")
        close(doc)
    }

    /// Closing with the choice pending still closes, and leaves their version alone.
    func testClosingDuringAPendingChoiceStillCloses() throws {
        let (doc, url) = try pendingConflict()
        close(doc)
        XCTAssertTrue(doc.documentState.contains(.closed))
        XCTAssertEqual(try disk(url), "theirs\n")
    }
}
