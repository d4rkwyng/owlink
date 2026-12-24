import XCTest
import UIKit
import CedricCore

/// Cedric's fix or edit in a file that mixes line endings leaves the breaks inside it as they were.
@MainActor
final class FixKeepsLineEndingsTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func editor(_ text: String) throws -> EditorViewController {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: Data(text.utf8), ofType: nil)
        let e = EditorViewController(document: doc, readModeOnOpen: false)
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        w.rootViewController = UINavigationController(rootViewController: e)
        w.makeKeyAndVisible()
        w.layoutIfNeeded()
        window = w
        return e
    }

    /// FIX: straight quotes over two lines made the CRLF between them an LF.
    func testAFixOverACRLFKeepsIt() throws {
        let before = "“a”\n“b”\r\nc\n“d”\n"
        let e = try editor(before)
        func saved() throws -> String { String(decoding: try e.document.serialized(e.textView.text), as: UTF8.self) }
        XCTAssertTrue(e.applyFix(TextEdit(range: NSRange(location: 4, length: 9), replacement: "\"b\"\nc\n\"d\"",
                                          selection: NSRange(location: 4, length: 0)), actionName: "Fix"))
        XCTAssertEqual(try saved(), "“a”\n\"b\"\r\nc\n\"d\"\n")
        e.textView.undoManager?.undo()
        XCTAssertEqual(try saved(), before, "Undo")
        e.textView.undoManager?.redo()
        XCTAssertEqual(try saved(), "“a”\n\"b\"\r\nc\n\"d\"\n", "Redo")
    }
}
