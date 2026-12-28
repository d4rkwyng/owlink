import XCTest
import UIKit
import CedricCore

/// A binary property list on iOS: this open path (`TextDocument.load`) does not decode it to XML
/// (the Mac's DocumentRead does), so it must never be editable text that a save writes over the
/// file. Two layers: the open refuses it (or shows it read-only), and a save never overwrites it.
@MainActor
final class BinaryPlistSafetyTests: XCTestCase {
    /// A binary plist holding one long string: no NUL or control byte in the first 8 KB, so the
    /// binary-looking check alone does not catch it (the case that matters).
    private func plistBytes(length: Int = 9000) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: String(repeating: "a", count: length), format: .binary, options: 0)
    }

    private func writeTemp(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("p.plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func testPrecondition_theLongStringPlistLooksLikeText() throws {
        let data = try plistBytes()
        XCTAssertTrue(PlistFile.isBinaryPlist(data.prefix(8)))
        XCTAssertFalse(TextCodec.looksBinary(data), "if this ever fails, the test no longer covers the magic check")
    }

    func testOpenRefusesABinaryPlistThatLooksLikeText() throws {
        let data = try plistBytes()
        let doc = TextDocument(fileURL: try writeTemp(data))
        XCTAssertThrowsError(try doc.load(fromContents: data, ofType: nil)) { error in
            guard case TextDocument.OpenError.binary = error else { return XCTFail("expected .binary, got \(error)") }
        }
    }

    func testOpenAsTextAnywayIsNeverEditable() throws {
        let data = try plistBytes()
        let doc = TextDocument(fileURL: try writeTemp(data))
        doc.openBinaryAnyway = true
        try doc.load(fromContents: data, ofType: nil)
        XCTAssertFalse(EditGate(readModeOnOpen: false, binary: doc.openBinaryAnyway).isEditable)
    }

    /// Opened as text, edited and saved through UIDocument: nothing is written and the file is
    /// still the same valid binary plist (also covers the ordinary NUL-bearing plist).
    func testSaveNeverWritesTextOverABinaryPlist() async throws {
        for length in [9000, 100] {
            let data = try plistBytes(length: length)
            let url = try writeTemp(data)
            let doc = TextDocument(fileURL: url)
            doc.openBinaryAnyway = true
            try doc.load(fromContents: data, ofType: nil)
            doc.text = "edited text, not a property list"
            let ok = await withCheckedContinuation { c in doc.save(to: url, for: .forOverwriting) { c.resume(returning: $0) } }
            XCTAssertFalse(ok, "the save is refused (length \(length))")
            let after = try Data(contentsOf: url)
            XCTAssertEqual(after, data, "file bytes unchanged (length \(length))")
            var format = PropertyListSerialization.PropertyListFormat.xml
            let object = try PropertyListSerialization.propertyList(from: after, options: [], format: &format)
            XCTAssertEqual(format, .binary)
            XCTAssertEqual(object as? String, String(repeating: "a", count: length))
        }
    }

    // MARK: Share, alert wording, last-session reopen, Reopen with Encoding

    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.isHidden = true }
        windows = []
        DocumentOpening.outcomeForTests = nil
    }

    private func openedAnyway(_ data: Data) throws -> (TextDocument, URL) {
        let url = try writeTemp(data)
        let doc = TextDocument(fileURL: url)
        doc.openBinaryAnyway = true
        try doc.load(fromContents: data, ofType: nil)
        return (doc, url)
    }

    private func outcome(for url: URL, binaryOK: Bool = false) -> DocumentOpening.Outcome? {
        var result: DocumentOpening.Outcome?
        DocumentOpening.open(url, binaryOK: binaryOK, expecting: nil) { result = $0 }
        for _ in 0..<200 where result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if case .opened(let doc)? = result {
            var closed = false
            doc.close { _ in closed = true }
            for _ in 0..<100 where !closed { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        return result
    }

    /// ios-bplist-03: what Share… sends for a plist opened read-only as text is the file's own
    /// bytes (a valid binary plist), never the decoded text under the .plist name.
    func testShareBytesForABinaryPlistOpenedAsTextAreTheFilesOwnBytes() throws {
        for length in [9000, 100] {
            let data = try plistBytes(length: length)
            let (doc, _) = try openedAnyway(data)
            let shared = try XCTUnwrap(try doc.shareBytes(doc.text), "length \(length)")
            XCTAssertEqual(shared, data, "length \(length): not the file's own bytes")
            var format = PropertyListSerialization.PropertyListFormat.xml
            _ = try PropertyListSerialization.propertyList(from: shared, options: [], format: &format)
            XCTAssertEqual(format, .binary)
        }
        // Bytes that are not valid UTF-8 and hold CR LF pairs: still the file's own bytes.
        let blob = Data([0x0D, 0x0A, 0x80, 0xFE, 0x0D, 0x41] + Array(repeating: 0x61, count: 9000))
        let rough = try PropertyListSerialization.data(fromPropertyList: ["k": blob], format: .binary, options: 0)
        let (roughDoc, _) = try openedAnyway(rough)
        XCTAssertEqual(try roughDoc.shareBytes(roughDoc.text), rough)
        // An ordinary text document is unchanged: what Save writes.
        let text = TextDocument(fileURL: try writeTemp(Data("Owls\n".utf8)))
        try text.load(fromContents: Data("Owls\n".utf8), ofType: nil)
        XCTAssertEqual(try text.shareBytes("Owls\nHoot\n"), Data("Owls\nHoot\n".utf8))
    }

    /// The same through the editor's Share… (the share sheet's file).
    func testShareSheetSendsTheOriginalPlistUnderItsName() throws {
        let data = try plistBytes()
        let (doc, url) = try openedAnyway(data)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        XCTAssertFalse(editor.editGate.isEditable)
        editor.shareDocumentCopy()
        // A binary file's share is read off the main thread behind a short "Preparing to share" alert (astra-566).
        for _ in 0..<50 where !(editor.presentedViewController is UIActivityViewController) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let activity = try XCTUnwrap(editor.presentedViewController as? UIActivityViewController, "no share sheet")
        let file = try XCTUnwrap(editor.sharedCopyItems.first)
        XCTAssertEqual(file.lastPathComponent, url.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: file), data, "the shared .plist is not the file's own bytes")
        activity.completionWithItemsHandler?(nil, false, nil, nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        editor.dismiss(animated: false)
    }

    /// ios-bplist-02: the refusal says whether it was a binary property list, including a text
    /// file that merely begins with `bplist00`.
    func testRefusalTellsABinaryPlistFromOtherBinary() throws {
        let plist = try writeTemp(try plistBytes())
        guard case .binary(let isPlist)? = outcome(for: plist) else { return XCTFail("a bplist is refused as binary") }
        XCTAssertTrue(isPlist)
        let lookalike = try writeTemp(Data("bplist00 is just how this note starts.\n".utf8))
        guard case .binary(let lookalikeIsPlist)? = outcome(for: lookalike) else { return XCTFail("a bplist00 text file is refused") }
        XCTAssertTrue(lookalikeIsPlist)
        let other = try writeTemp(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x00, 0x0D] + Array(repeating: 0, count: 64)))
        guard case .binary(let otherIsPlist)? = outcome(for: other) else { return XCTFail("NULs are refused as binary") }
        XCTAssertFalse(otherIsPlist)
    }

    func testBinaryAlertWordingMatchesWhatHappens() {
        for plist in [true, false] {
            for reopening in [true, false] {
                let message = DocumentOpening.binaryAlertMessage(plist: plist, reopening: reopening)
                XCTAssertFalse(message.contains("Saving it may damage"), "saving is refused, not risky")
                XCTAssertFalse(message.contains("Open it as text anyway"))
                XCTAssertTrue(message.contains("read-only"), "\(plist) \(reopening): \(message)")
                XCTAssertTrue(message.contains("never saved over"), "\(plist) \(reopening): \(message)")
                XCTAssertEqual(message.contains("last quit"), reopening)
            }
        }
        XCTAssertTrue(DocumentOpening.binaryAlertMessage(plist: true, reopening: false).contains("bplist00"))
    }

    /// ios-bplist-02: the last-session reopen of a binary plist is no longer silent: the browser
    /// explains why it did not come back, and the record is forgotten as for any failed reopen.
    func testLastSessionReopenOfABinaryPlistExplainsItself() throws {
        let url = try writeTemp(try plistBytes())
        RecoveryOffer.skipLaunchOffer()
        let browser = DocumentBrowserViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = browser
        window.makeKeyAndVisible()
        windows.append(window)
        browser.reopenLastDocument(at: url)
        for _ in 0..<200 where !(browser.presentedViewController is UIAlertController) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let prompt = try XCTUnwrap(browser.presentedViewController as? UIAlertController, "a silent reopen failure")
        XCTAssertTrue(prompt.title?.contains("binary property list") == true, prompt.title ?? "nil")
        XCTAssertTrue(prompt.message?.contains("last quit") == true)
        XCTAssertNotNil(prompt.actions.first { $0.title == "Open as Text" })
        browser.presentedViewController?.dismiss(animated: false)
        RecoveryOffer.reopenCancelled()
    }

    /// astra-308: Create Document with nowhere to write (a full disk, say) looked like a cancel: nothing was said.
    func testANewDocumentThatCannotBeMadeSaysSo() throws {
        RecoveryOffer.skipLaunchOffer()
        let folder = DocumentBrowserViewController.newDocumentsFolder
        defer { DocumentBrowserViewController.newDocumentsFolder = folder }
        // A file where the folder should be.
        DocumentBrowserViewController.newDocumentsFolder = try writeTemp(Data("x".utf8))
        let browser = DocumentBrowserViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = browser
        window.makeKeyAndVisible()
        windows.append(window)
        var handed: (URL?, UIDocumentBrowserViewController.ImportMode)?
        browser.documentBrowser(browser, didRequestDocumentCreationWithHandler: { handed = ($0, $1) })
        XCTAssertNotNil(handed, "the browser hears back")
        XCTAssertNil(handed?.0)
        for _ in 0..<100 where !(browser.presentedViewController is UIAlertController) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let alert = try XCTUnwrap(browser.presentedViewController as? UIAlertController, "nothing was said")
        XCTAssertEqual(alert.title, "Couldn’t create the document")
        XCTAssertFalse(alert.message?.isEmpty ?? true)
        browser.presentedViewController?.dismiss(animated: false)
    }

    /// Reopen with Encoding… tests for `bplist00` as the open does: a binary plist is refused.
    func testReopenWithEncodingRefusesABinaryPlist() throws {
        let data = try plistBytes()
        let (doc, _) = try openedAnyway(data)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        let before = editor.textView.text
        XCTAssertFalse(before?.isEmpty ?? true, "precondition: the editor holds the text")
        XCTAssertFalse(editor.reopen(with: .utf8))
        XCTAssertEqual(editor.textView.text, before)
    }
}
