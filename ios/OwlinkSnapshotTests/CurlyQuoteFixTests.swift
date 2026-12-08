import XCTest
import UIKit
import CedricCore

/// "Curly quotes in code won't work. Straighten them?" with ONE curly quote:
/// the fix replaces that one character with a straight quote. The editor's
/// typing rules (auto-pair, wrap a selection) are for typed characters and
/// must not act on the fix's own programmatic replacement.
@MainActor
final class CurlyQuoteFixTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var oldHints: Any?
    private var oldAutoClose: Any?

    override func setUp() async throws {
        oldHints = UserDefaults.standard.object(forKey: AppSettings.Key.owlHints)
        UserDefaults.standard.removeObject(forKey: AppSettings.Key.owlHints)
        // The typing rules the editor applies to a one-character replacement read this; set it, don't inherit it.
        oldAutoClose = AppSettings.defaults.object(forKey: AppSettings.Key.autoCloseBrackets)
        AppSettings.autoCloseBrackets = true
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let oldAutoClose { AppSettings.defaults.set(oldAutoClose, forKey: AppSettings.Key.autoCloseBrackets) } else {
            AppSettings.defaults.removeObject(forKey: AppSettings.Key.autoCloseBrackets)
        }
        if let oldHints { UserDefaults.standard.set(oldHints, forKey: AppSettings.Key.owlHints) } else {
            UserDefaults.standard.removeObject(forKey: AppSettings.Key.owlHints)
        }
    }

    private func editor(_ text: String, fileName: String) -> EditorViewController {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(fileName)
        let doc = TextDocument(fileURL: url)
        doc.text = text
        doc.language = .forFile(named: fileName, content: text)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        editor.textView.becomeFirstResponder()
        windows.append(window)
        return editor
    }

    @discardableResult
    private func wait(_ timeout: TimeInterval = 8, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }

    func testFixingOneCurlyQuoteReplacesItInsteadOfWrappingIt() {
        let editor = editor("let s = \u{201C}hello\n", fileName: "main.swift")
        XCTAssertTrue(wait { editor.owl.visible?.hint.id == RulesHintProvider.smartQuotesID },
                      "smart-quote hint never shown: \(editor.owl.visible?.hint.id ?? "none")")
        editor.applyFix()
        XCTAssertEqual(editor.textView.text, "let s = \"hello\n")
    }
}
