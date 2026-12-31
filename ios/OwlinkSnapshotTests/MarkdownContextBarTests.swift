import XCTest
import UIKit
import CedricCore

@MainActor
final class MarkdownContextBarTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var previousSetting: Any?

    override func setUp() async throws {
        previousSetting = AppSettings.defaults.object(forKey: AppSettings.Key.showContextBar)
        AppSettings.showContextBar = true
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        if let previousSetting { AppSettings.defaults.set(previousSetting, forKey: AppSettings.Key.showContextBar) }
        else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.showContextBar) }
        AppSettings.post()
    }

    private func editor(_ language: Language, text: String = "x", readMode: Bool = false) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md"))
        doc.language.choose(language)
        doc.text = text
        let editor = EditorViewController(document: doc, readModeOnOpen: readMode)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// TextKit 2 can leave `UITextView.text` stale after a storage edit;
    /// the text storage is the document.
    private func documentText(_ editor: EditorViewController) -> String {
        editor.textView.textStorage.string
    }

    func testBarFollowsLanguageAndSetting() throws {
        let markdown = editor(.markdown)
        let bar = try XCTUnwrap(markdown.contextBar)
        XCTAssertTrue(markdown.textView.inputAccessoryView === bar)
        func buttonIDs(_ view: UIView) -> [String] {
            if let button = view as? UIButton, let id = button.accessibilityIdentifier, id.hasPrefix("contextbar.") { return [id] }
            return view.subviews.flatMap(buttonIDs)
        }
        XCTAssertEqual(buttonIDs(bar), ContextBarSet.items(for: .markdown).map(\.id).map { "contextbar.\($0)" })
        let swift = editor(.swift)
        XCTAssertNil(swift.textView.inputAccessoryView)
        swift.setLanguage(.markdown)
        XCTAssertNotNil(swift.textView.inputAccessoryView)
        AppSettings.showContextBar = false
        XCTAssertNil(markdown.textView.inputAccessoryView)
        XCTAssertNil(swift.textView.inputAccessoryView)
    }

    /// iOS 0.6.3 (19): two Markdown preview toggles at once. The
    /// nav-bar eye is the one; the bottom bar has none, and the ••• menu
    /// keeps its Preview submenu for when the nav bar collapses.
    func testExactlyOnePreviewToggleOnScreen() throws {
        let editor = editor(.markdown)
        let bar = try XCTUnwrap(editor.contextBar)
        XCTAssertNil(bar.buttons["preview"], "the context bar must not carry a second preview toggle")
        XCTAssertFalse(bar.items.contains { $0.id == "preview" || $0.command == "togglePreview:" })
        func previewButtons(_ view: UIView) -> [UIView] {
            let own: [UIView] = (view.accessibilityIdentifier == "contextbar.preview") ? [view] : []
            return own + view.subviews.flatMap(previewButtons)
        }
        XCTAssertEqual(previewButtons(bar).count, 0)
        let eyes = ((editor.navigationItem.rightBarButtonItems ?? []) + (editor.navigationItem.pinnedTrailingGroup?.barButtonItems ?? [])).filter { $0.accessibilityIdentifier == "editor.preview" }
        XCTAssertEqual(eyes.count, 1, "exactly one nav-bar eye")
        XCTAssertNotNil(editor.previewSubmenu(), "the ••• menu keeps its Preview submenu")
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.togglePreview), withSender: nil), "the shortcut and menu command stay")
    }

    func testCommandsUndoAndFence() {
        let editor = editor(.markdown, text: "x\nline\n- task\n```\ncode\n```\n")
        let original = editor.textView.text!
        editor.textView.becomeFirstResponder()
        editor.textView.selectedRange = NSRange(location: 0, length: 1)
        editor.markdownBoldMenu(nil)
        XCTAssertTrue(documentText(editor).hasPrefix("**x**"))
        XCTAssertTrue(editor.document.hasUnsavedChanges)
        XCTAssertEqual(editor.lineIndex.length, (documentText(editor) as NSString).length)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(documentText(editor), original)
        editor.textView.selectedRange = NSRange(location: 2, length: 0)
        editor.markdownHeading2Menu(nil)
        XCTAssertTrue(documentText(editor).contains("## line"))
        editor.textView.undoManager?.undo()
        XCTAssertEqual(documentText(editor), original)
        editor.textView.selectedRange = (original as NSString).range(of: "task")
        editor.toggleCheckboxMenu(nil)
        XCTAssertTrue(documentText(editor).contains("- [ ] task"))
        editor.textView.undoManager?.undo()
        XCTAssertEqual(documentText(editor), original)
        editor.textView.selectedRange = (original as NSString).range(of: "code")
        editor.markdownHeading2Menu(nil)
        XCTAssertEqual(documentText(editor), original)
    }

    func testReadModeAndReadOnlyRefuse() {
        let editor = editor(.markdown, readMode: true)
        editor.textView.selectedRange = NSRange(location: 0, length: 1)
        editor.markdownBoldMenu(nil)
        XCTAssertEqual(editor.textView.text, "x")
        editor.startEditing()
        editor.setEditLock(.documentLocked, true)
        editor.markdownBoldMenu(nil)
        XCTAssertEqual(editor.textView.text, "x")
    }

    func testStatusBarClearsHardwareAccessory() throws {
        let editor = editor(.markdown)
        editor.textView.becomeFirstResponder()
        let bar = try XCTUnwrap(editor.contextBar)
        editor.view.addSubview(bar)
        let height = editor.view.bounds.height
        bar.frame = CGRect(x: 0, y: height - 78, width: editor.view.bounds.width, height: 44)
        let keyboard = CGRect(x: 0, y: height - 34, width: editor.view.bounds.width, height: 34)
        XCTAssertEqual(editor.statusBottom(keyboard: keyboard, homeInset: 34), height - 78, accuracy: 0.5)
        let softwareKeyboard = CGRect(x: 0, y: height - 350, width: editor.view.bounds.width, height: 350)
        XCTAssertEqual(editor.statusBottom(keyboard: softwareKeyboard, homeInset: 34), height - 350, accuracy: 0.5)
        let hiddenKeyboard = CGRect(x: 0, y: height, width: editor.view.bounds.width, height: 350)
        XCTAssertEqual(editor.statusBottom(keyboard: hiddenKeyboard, homeInset: 34), height, accuracy: 0.5)
        bar.removeFromSuperview()
        XCTAssertEqual(editor.statusBottom(keyboard: keyboard, homeInset: 34), height, accuracy: 0.5)
    }

    func testHeadingAccessibilityFollowsCaret() throws {
        let editor = editor(.markdown, text: "Body\n###### Heading\n")
        let bar = try XCTUnwrap(editor.contextBar)
        let heading = try XCTUnwrap(bar.buttons["heading"])
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        bar.refreshInlineSelectionStates()
        XCTAssertEqual(heading.accessibilityValue, String(localized: "Body"))
        editor.textView.selectedRange = NSRange(location: 8, length: 0)
        bar.refreshInlineSelectionStates()
        XCTAssertEqual(heading.accessibilityValue, String(localized: "Heading 6"))
        XCTAssertEqual(bar.accessibilityContainerType, .semanticGroup)
        XCTAssertTrue(heading.showsLargeContentViewer)
        XCTAssertTrue(heading.isPointerInteractionEnabled)
    }

    func testCommandIsSeparateFromTyping() async throws {
        let editor = editor(.markdown)
        editor.textView.becomeFirstResponder()
        editor.textView.selectedRange = NSRange(location: 1, length: 0)
        editor.textView.insertText("y")
        try await Task.sleep(for: .milliseconds(50))
        editor.textView.selectedRange = NSRange(location: 0, length: 1)
        editor.markdownBoldMenu(nil)
        XCTAssertEqual(editor.textView.text, "**x**y")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(editor.textView.text, "xy")
    }

    func testSnapshots() throws {
        let editor = editor(.markdown)
        let env = ProcessInfo.processInfo.environment["OWLINK_SNAPSHOTS"]
        let dir = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("owlink-snapshots")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (device, width) in [("iphone", CGFloat(402)), ("ipad", CGFloat(1032))] {
            for dark in [false, true] {
                let bar = MarkdownContextBar(editor: editor)
                bar.frame = CGRect(x: 0, y: 0, width: width, height: 44)
                bar.applyPalette(EditorTheme.system.palette(systemIsDark: dark))
                bar.layoutIfNeeded()
                let renderer = UIGraphicsImageRenderer(bounds: bar.bounds)
                let image = renderer.image { bar.layer.render(in: $0.cgContext) }
                let mode = dark ? "dark" : "light"
                try XCTUnwrap(image.pngData()).write(to: dir.appendingPathComponent("contextbar-\(device)-\(mode).png"))
                add(XCTAttachment(image: image))
            }
        }
    }
}
