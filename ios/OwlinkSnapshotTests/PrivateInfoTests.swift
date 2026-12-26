import XCTest
import UIKit
import CedricCore

/// More › Check for Private Info…: the list, Hide and Hide All.
@MainActor
final class PrivateInfoIOSTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private func editor(_ text: String) -> EditorViewController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("notes.txt")
        let doc = TextDocument(fileURL: url)
        doc.text = text
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        self.window = window
        return editor
    }

    private func list(_ editor: EditorViewController) async -> PrivateInfoViewController {
        let list = PrivateInfoViewController(editor: editor)
        list.loadViewIfNeeded()
        await list.checking?.value
        return list
    }

    func testHideAllLeavesPossibleNamesAndIsOneUndoStep() async throws {
        let text = "Patient John Okafor was seen on Monday.\nMail a@example.com or b@example.com.\nCard 4111 1111 1111 1111\n"
        let editor = editor(text)
        let list = await list(editor)
        let report = try XCTUnwrap(list.report), all = report.findings
        // Some simulators don't have the data of the system's name finder: the list says so instead.
        let names = report.namesMissing ? [] : ["private.name"]
        XCTAssertEqual(report.namesMissing, !PrivateInfo.findsNames)
        XCTAssertEqual(all.map(\.id), names + ["private.email", "private.email", "private.card"])
        XCTAssertEqual(list.tableView(list.tableView, numberOfRowsInSection: 0), names.count + 3)

        list.hide(all.filter(\.safeForAll))
        XCTAssertEqual(editor.textView.text, "Patient John Okafor was seen on Monday.\nMail [email] or [email].\nCard [card number]\n")
        await list.checking?.value
        XCTAssertEqual(list.report?.findings.map(\.id), names)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, text)
    }

    /// The text changed under the list: nothing else is replaced, and the list is made again.
    func testAStaleFindingIsNotHidden() async throws {
        let editor = editor("Mail a@example.com now\n")
        let list = await list(editor)
        let old = try XCTUnwrap(list.report).findings
        XCTAssertTrue(editor.applyTextEdits([(NSRange(location: 0, length: 0), "Please: ")], selection: NSRange(location: 0, length: 0), actionName: "Typing"))
        list.hide(old)
        XCTAssertEqual(editor.textView.text, "Please: Mail a@example.com now\n")
        await list.checking?.value
        XCTAssertEqual(list.report?.findings.first?.range, NSRange(location: 13, length: 13))
    }
}
