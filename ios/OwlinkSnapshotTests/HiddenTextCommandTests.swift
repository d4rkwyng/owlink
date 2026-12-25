import CedricCore
import UIKit
import XCTest

/// astra-133: with the preview alone on screen, ⌥↑, ⌘/, ⌘B and the like changed the text nobody could see.
@MainActor
final class HiddenTextCommandTests: XCTestCase {
    func testCommandsThatChangeTheTextAreOffWhileItIsHidden() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("note.md")
        let doc = TextDocument(fileURL: url)
        doc.text = "one\ntwo\nthree\n"
        doc.language = .forFile(named: "note.md", content: doc.text)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        let edits = [#selector(EditorViewController.deleteLine(_:)), #selector(EditorViewController.moveLineUp(_:)),
                     #selector(EditorViewController.duplicateLine(_:)), #selector(EditorViewController.markdownBoldMenu(_:))]
        for a in edits { XCTAssertTrue(editor.canPerformAction(a, withSender: nil), "\(a)") }
        editor.toggleFocusPreview()
        XCTAssertTrue(editor.focusOn)
        window.layoutIfNeeded()
        for a in edits { XCTAssertFalse(editor.canPerformAction(a, withSender: nil), "\(a)") }
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.toggleFocusPreview), withSender: nil), "the way back")
        editor.exitFocusPreview()
        window.layoutIfNeeded()
        editor.previewOn = false
        editor.layoutPreview()
        for a in edits { XCTAssertTrue(editor.canPerformAction(a, withSender: nil), "\(a), with the text back") }

        // An iPhone's preview takes the text's place too.
        window.traitOverrides.horizontalSizeClass = .compact
        window.updateTraitsIfNeeded()
        editor.togglePreview()
        window.layoutIfNeeded()
        XCTAssertFalse(editor.focusOn)
        XCTAssertTrue(editor.textView.isHidden)
        for a in edits { XCTAssertFalse(editor.canPerformAction(a, withSender: nil), "\(a), behind a phone's preview") }
        editor.togglePreview()
        window.layoutIfNeeded()
        for a in edits { XCTAssertTrue(editor.canPerformAction(a, withSender: nil), "\(a), with the text back again") }
    }

    /// astra-136: the results of Explain Regex and Decode Selection stayed at 13 points.
    func testToolResultsFollowTheTextSize() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.traitOverrides.preferredContentSizeCategory = .large
        let result = ToolResultViewController(title: "Regex", body: "a+  one or more a")
        window.rootViewController = result
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        let text = try XCTUnwrap(result.view.subviews.lazy.compactMap { $0 as? UITextView }.first)
        let before = try XCTUnwrap(text.font).pointSize
        window.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
        window.layoutIfNeeded()
        text.updateTraitsIfNeeded()
        XCTAssertGreaterThan(try XCTUnwrap(text.font).pointSize, before)
    }
}
