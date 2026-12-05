import XCTest
import UIKit
import CedricCore

/// Y2: a file changed elsewhere while Go to Line is open. The Keep Mine /
/// Use Theirs alert could not present over the Go to Line alert and was
/// never retried, so the editor stayed locked.
@MainActor
final class ExternalChangeOverGoToLineTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
    }

    private func spin(until done: () -> Bool, seconds: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// The topmost alert shown over `nav` (Go to Line may be under it).
    private func topAlert(_ nav: UIViewController) -> UIAlertController? {
        var top: UIViewController = nav
        while let next = top.presentedViewController { top = next }
        return top as? UIAlertController
    }

    func testTheChangedElsewhereAlertAppearsEvenWithGoToLineOpen() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("one\ntwo\nthree\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened: Bool?
        doc.open { opened = $0 }
        spin { opened != nil }
        XCTAssertEqual(opened, true)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        editor.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "mine ")
        editor.textViewDidChange(editor.textView)
        XCTAssertTrue(doc.hasUnsavedChanges)

        editor.goToLine()
        spin { nav.presentedViewController is UIAlertController }
        XCTAssertEqual((nav.presentedViewController as? UIAlertController)?.title, "Go to Line", "Go to Line is open")

        // The file changes elsewhere: UIDocument asks to revert.
        var reverted: Bool?
        doc.revert(toContentsOf: url) { reverted = $0 }
        spin { reverted != nil }
        XCTAssertTrue(doc.externalChangePending)

        spin { self.topAlert(nav)?.title?.contains("was changed somewhere else") == true }
        let shown = topAlert(nav)
        XCTAssertEqual(shown?.title?.contains("was changed somewhere else"), true,
                       "Keep Mine / Use Theirs is shown: \(String(describing: shown?.title)); editable=\(editor.textView.isEditable) pending=\(doc.externalChangePending) closing=\(editor.closing)")
        XCTAssertEqual(shown?.actions.map(\.title), ["Keep Mine", "Use Theirs"])
        var closed = false
        shown?.dismiss(animated: false)
        doc.close { _ in closed = true }
        spin { closed }
    }

    /// The alert-after-alert step alone: presenting over Go to Line shows it on top.
    func testPresentWhenFreeReplacesGoToLine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("one\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let nav = UINavigationController(rootViewController: editor)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        editor.goToLine()
        spin { nav.presentedViewController is UIAlertController }
        XCTAssertEqual((nav.presentedViewController as? UIAlertController)?.title, "Go to Line")
        editor.presentWhenFree(UIAlertController(title: "Other alert", message: nil, preferredStyle: .alert))
        spin { self.topAlert(nav)?.title == "Other alert" }
        XCTAssertEqual(topAlert(nav)?.title, "Other alert")
    }
}
