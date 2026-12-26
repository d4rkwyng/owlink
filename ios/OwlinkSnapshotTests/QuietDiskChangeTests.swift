import XCTest
import UIKit
import CedricCore
import Darwin

/// Another program changes an open file without telling iOS (no file coordination, so no `revert`): a save must not
/// replace that version unasked.
@MainActor
final class QuietDiskChangeTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func spin(until done: () -> Bool, seconds: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func open(_ bytes: Data) throws -> (TextDocument, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quiet-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("a.txt")
        try bytes.write(to: url)
        let doc = TextDocument(fileURL: url)
        doc.saveAutomatically = { true }
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        return (doc, url)
    }

    private func edit(_ doc: TextDocument, _ text: String) {
        doc.currentText = { text }
        doc.updateChangeCount(.done)
    }

    private func save(_ doc: TextDocument) -> Bool? {
        var ok: Bool?
        doc.save(to: doc.fileURL, for: .forOverwriting) { ok = $0 }
        spin { ok != nil }
        return ok
    }

    private func close(_ doc: TextDocument) {
        var closed = false
        doc.closeWithoutSaving = true
        doc.close { _ in closed = true }
        spin { closed }
    }

    private func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    func testASaveOverAnotherProgramsVersionAsksAndWritesNothing() throws {
        let (doc, url) = try open(Data("one\n".utf8))
        var asked = 0, errors = 0
        doc.onExternalChange = { asked += 1 }
        doc.onSaveError = { _ in errors += 1 }
        edit(doc, "one\nmine\n")
        let theirs = Data("one\ntheirs\n".utf8)
        try theirs.write(to: url)
        XCTAssertEqual(save(doc), false)
        spin(until: { asked > 0 }, seconds: 3)
        XCTAssertEqual(bytes(url), theirs, "their version is untouched")
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(errors, 0, "a question, not a failed save")
        XCTAssertTrue(doc.externalChangePending)
        XCTAssertTrue(doc.hasUnsavedChanges)
        // Keep Mine writes mine, and theirs is in the safety copies first.
        doc.keepMineAfterExternalChange()
        spin { self.bytes(url) == Data("one\nmine\n".utf8) }
        XCTAssertEqual(bytes(url), Data("one\nmine\n".utf8))
        SaveSafetyStores.flush()
        let copies = SaveSafetyStores.copies.copies(forDocumentPath: doc.recoveryPath)
        XCTAssertTrue(copies.contains { SaveSafetyStores.copies.data(for: $0) == theirs }, "their version has a copy")
        // And the next save is an ordinary one.
        spin { !doc.hasUnsavedChanges }
        edit(doc, "one\nmine\nmore\n")
        XCTAssertEqual(save(doc), true)
        XCTAssertEqual(bytes(url), Data("one\nmine\nmore\n".utf8))
        close(doc)
    }

    /// In place, the same size, and the date put back: only the bytes tell.
    func testAnAutosaveSeesAChangeThatKeepsTheSizeAndTheDate() throws {
        let (doc, url) = try open(Data("one\n".utf8))
        var asked = 0
        doc.onExternalChange = { asked += 1 }
        var before = stat()
        XCTAssertEqual(stat(url.path, &before), 0)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("two\n".utf8))
        try handle.close()
        var times = [before.st_atimespec, before.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, url.path, &times, 0), 0)
        edit(doc, "one\nmine\n")
        var autosaved: Bool?
        doc.autosave { autosaved = $0 }
        spin { autosaved != nil }
        spin(until: { asked > 0 }, seconds: 3)
        XCTAssertEqual(autosaved, false)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(bytes(url), Data("two\n".utf8))
        close(doc)
    }

    /// A change made after a save of ours counts as well, not only one after the open.
    func testAChangeAfterOurOwnSaveIsSeen() throws {
        let (doc, url) = try open(Data("one\n".utf8))
        edit(doc, "two\n")
        XCTAssertEqual(save(doc), true)
        try Data("theirs\n".utf8).write(to: url)
        edit(doc, "three\n")
        XCTAssertEqual(save(doc), false)
        XCTAssertEqual(bytes(url), Data("theirs\n".utf8))
        close(doc)
    }

    /// A sync service puts the same bytes there anew (another inode and date), and a chmod moves the change time: no question.
    func testTheSameBytesPutThereAgainAreNoChange() throws {
        // A BOM, CRLF line endings and no last line break: they come back byte for byte.
        let original = Data([0xEF, 0xBB, 0xBF]) + Data("one\r\ntwo".utf8)
        let (doc, url) = try open(original)
        var asked = 0
        doc.onExternalChange = { asked += 1 }
        try original.write(to: url, options: .atomic)
        XCTAssertEqual(chmod(url.path, 0o600), 0)
        edit(doc, "one\ntwo!")
        XCTAssertEqual(save(doc), true)
        XCTAssertEqual(bytes(url), Data([0xEF, 0xBB, 0xBF]) + Data("one\r\ntwo!".utf8))
        for n in 1...3 {
            edit(doc, "one\ntwo!\(n)")
            XCTAssertEqual(save(doc), true, "save \(n)")
        }
        XCTAssertEqual(asked, 0)
        XCTAssertFalse(doc.externalChangePending)
        close(doc)
    }

    /// A save that failed for another reason leaves the next one free to write.
    func testASaveAfterAFailedOneAsksNothing() throws {
        let (doc, url) = try open(Data("one\n".utf8))
        doc.testFailWrite = { $0 == 1 }
        edit(doc, "two\n")
        XCTAssertEqual(save(doc), false)
        XCTAssertFalse(doc.externalChangePending)
        XCTAssertEqual(bytes(url), Data("one\n".utf8))
        XCTAssertEqual(save(doc), true)
        XCTAssertEqual(bytes(url), Data("two\n".utf8))
        close(doc)
    }

    /// Back saves first; it stops and asks once, without the "isn't saved" alert too.
    func testClosingTheEditorStopsAndAsks() throws {
        let (doc, url) = try open(Data("one\n".utf8))
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        editor.textView.text = "one\nmine\n"
        doc.updateChangeCount(.done)
        let theirs = Data("one\ntheirs\n".utf8)
        try theirs.write(to: url)
        editor.closeDocument()
        func alert() -> UIAlertController? {
            var top: UIViewController? = window.rootViewController
            while let next = top?.presentedViewController { top = next }
            return top as? UIAlertController
        }
        spin { alert() != nil }
        spin(until: { false }, seconds: 1)
        XCTAssertEqual(alert()?.actions.compactMap(\.title), ["Keep Mine", "Use Theirs"])
        XCTAssertFalse(alert()?.presentingViewController is UIAlertController, "one alert")
        XCTAssertEqual(bytes(url), theirs)
        XCTAssertFalse(doc.documentState.contains(.closed))
        close(doc)
    }
}
