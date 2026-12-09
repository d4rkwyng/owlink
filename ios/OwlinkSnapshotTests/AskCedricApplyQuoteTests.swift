import XCTest
import UIKit
import CedricCore

/// Ask Cedric's Apply on iOS (EditorViewController.apply, behind
/// AskCedricModel.apply): a proposal that replaces ONE quote character is an
/// edit of the file, not typing. The editor's typing rules (auto-pair, wrap a
/// selection) must not act on it; it is one undo step and leaves the new text
/// selected.
@MainActor
final class AskCedricApplyQuoteTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var oldAutoClose: Any?

    override func setUp() async throws {
        // The typing rules read this; set it, don't inherit it.
        oldAutoClose = AppSettings.defaults.object(forKey: AppSettings.Key.autoCloseBrackets)
        AppSettings.autoCloseBrackets = true
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let oldAutoClose { AppSettings.defaults.set(oldAutoClose, forKey: AppSettings.Key.autoCloseBrackets) } else {
            AppSettings.defaults.removeObject(forKey: AppSettings.Key.autoCloseBrackets)
        }
    }

    private func editor(_ text: String) -> EditorViewController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("main.swift")
        let doc = TextDocument(fileURL: url)
        doc.text = text
        doc.language = .forFile(named: "main.swift", content: text)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        editor.textView.becomeFirstResponder()
        windows.append(window)
        return editor
    }

    /// Applies "replace `original` (one character) with `replacement`" as Ask Cedric's Apply button does,
    /// then checks the text, the selection and that one Undo puts it all back.
    private func check(_ text: String, original: String, replacement: String, expected: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        let editor = editor(text)
        editor.askCedric()
        guard let model = editor.askModel else { return XCTFail("no Ask Cedric model", file: file, line: line) }
        let at = (text as NSString).range(of: original)
        let proposal = OwlEditProposal(range: at, original: original, replacement: replacement, reason: "test",
                                       firstLine: 1, lastLine: 1, generation: editor.generation, anchor: .text)
        XCTAssertEqual(model.apply(proposal), .applied, file: file, line: line)
        XCTAssertEqual(editor.textView.text, expected, file: file, line: line)
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: at.location, length: (replacement as NSString).length),
                       "the new text is selected", file: file, line: line)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, text, "one Undo restores it", file: file, line: line)
    }

    func testApplyingOneCurlyQuoteReplacesItAndUndoesInOneStep() {
        check("let s = \u{201C}hello\n", original: "\u{201C}", replacement: "\"", expected: "let s = \"hello\n")
    }

    func testApplyingOneStraightQuoteForAnotherReplacesItAndUndoesInOneStep() {
        check("let s = 'hello\n", original: "'", replacement: "\"", expected: "let s = \"hello\n")
    }
}
