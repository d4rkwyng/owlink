import XCTest
import UIKit
import CedricCore

/// Text › Text Tools' transforms on iOS (TextTransformCommands): in the
/// ••• menu's Text Tools submenu and the menu bar's, applied as on the Mac.
@MainActor
final class TextTransformTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func editor(_ text: String, readOnly: Bool = false) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.text = text
        let editor = EditorViewController(document: doc, readModeOnOpen: readOnly)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// The Mac's order and groups, without XML Pretty Print (macOS only).
    private static let groups: [[TextTool]] = [
        [.sortAscending, .sortDescending, .sortNumeric, .removeDuplicateLines, .reverseLines, .joinLines, .trimTrailingWhitespace, .reflowParagraph],
        [.uppercase, .lowercase, .titleCase],
        [.jsonPrettyPrint, .jsonMinify],
        [.base64Encode, .base64Decode, .urlEncode, .urlDecode],
    ]
    private static var tools: [TextTool] { groups.flatMap { $0 } }

    /// The ••• submenu's last group: the two that read the selection.
    private static let selectionToolIDs = ["tools.transform.explainRegex", "tools.transform.decode"]
    private static let transformIDs = tools.map { "tools.transform.\($0.rawValue)" }

    private func actions(_ elements: [UIMenuElement]) -> [UIAction] {
        elements.flatMap { e -> [UIAction] in
            if let m = e as? UIMenu { return actions(m.children) }
            return (e as? UIAction).map { [$0] } ?? []
        }
    }

    private func keyCommands(_ elements: [UIMenuElement]) -> [UIKeyCommand] {
        elements.flatMap { e -> [UIKeyCommand] in
            if let m = e as? UIMenu { return keyCommands(m.children) }
            return (e as? UIKeyCommand).map { [$0] } ?? []
        }
    }

    private func moreTextTools(_ editor: EditorViewController) throws -> UIMenu {
        try XCTUnwrap(allSubmenus(editor.moreMenuItems()).first { $0.title == "Text Tools" }, "no Text Tools submenu in the ••• menu")
    }

    private func menuAction(_ editor: EditorViewController, _ tool: TextTool) throws -> UIAction {
        try XCTUnwrap(actions(try moreTextTools(editor).children).first { $0.accessibilityIdentifier == "tools.transform.\(tool.rawValue)" },
                      "\(tool.rawValue) missing")
    }

    private func waitForAlert(_ editor: EditorViewController) -> UIAlertController? {
        for _ in 0..<50 where editor.presentedViewController == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return editor.presentedViewController as? UIAlertController
    }

    // MARK: Menus

    /// Every tool, in the Mac's order and groups, under More › Text Tools
    /// (not a new top-level row), titled as the core names it.
    func testOverflowMenuListsEveryToolInTheMacsOrder() throws {
        let editor = editor("b\na\n")
        let menu = try moreTextTools(editor)
        let groups = menu.children.compactMap { $0 as? UIMenu }
        XCTAssertEqual(groups.count, menu.children.count)
        XCTAssertTrue(groups.allSatisfy { $0.options.contains(.displayInline) })
        XCTAssertEqual(groups.map { actions($0.children).compactMap(\.accessibilityIdentifier) },
                       Self.groups.map { $0.map { "tools.transform.\($0.rawValue)" } } + [Self.selectionToolIDs])
        XCTAssertEqual(actions(menu.children).map(\.title), Self.tools.map(\.displayName) + ["Explain Regex", "Decode Selection"])
        XCTAssertFalse(actions(menu.children).contains { $0.title == TextTool.xmlPrettyPrint.displayName })
        // Every transform is enabled; with nothing selected, only Explain
        // Regex and Decode Selection are not.
        XCTAssertEqual(actions(menu.children).filter { $0.attributes.contains(.disabled) }.compactMap(\.accessibilityIdentifier),
                       Self.selectionToolIDs)
        // Inside More ›, not a row of the ••• menu itself.
        let top = editor.moreMenuItems().compactMap { $0 as? UIMenu }.flatMap(\.children).compactMap { ($0 as? UIMenu)?.title }
        XCTAssertFalse(top.contains("Text Tools"))
        let more = try XCTUnwrap(allSubmenus(editor.moreMenuItems()).first { $0.title == "More" })
        XCTAssertTrue(more.children.compactMap { $0 as? UIMenu }.flatMap(\.children).contains { ($0 as? UIMenu)?.title == "Text Tools" })
    }

    private func selectionTool(_ editor: EditorViewController, _ id: String) throws -> UIAction {
        try XCTUnwrap(actions(try moreTextTools(editor).children).first { $0.accessibilityIdentifier == id }, "\(id) missing")
    }

    /// Explain Regex and Decode Selection close the ••• submenu, as on the
    /// Mac: one inline group after the transforms, each enabled only while
    /// the selection looks like its kind.
    func testOverflowMenuEndsWithExplainRegexAndDecodeSelection() throws {
        let jwt = "eyJhbGciOiJub25lIn0.eyJzdWIiOiIxIn0."
        let text = "^[a-z]+$ \(jwt) ordinary"
        let ns = text as NSString
        let editor = editor(text)
        let last = try XCTUnwrap(try moreTextTools(editor).children.last as? UIMenu)
        XCTAssertTrue(last.options.contains(.displayInline))
        XCTAssertEqual(last.children.count, 2)
        XCTAssertEqual(last.children.compactMap { ($0 as? UIAction)?.accessibilityIdentifier }, Self.selectionToolIDs)
        XCTAssertEqual(last.children.map(\.title), ["Explain Regex", "Decode Selection"])

        func enabled(_ id: String) throws -> Bool { !(try selectionTool(editor, id).attributes.contains(.disabled)) }
        // Nothing selected.
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        XCTAssertFalse(try enabled("tools.transform.explainRegex"))
        XCTAssertFalse(try enabled("tools.transform.decode"))
        // A regex.
        editor.textView.selectedRange = ns.range(of: "^[a-z]+$")
        XCTAssertTrue(try enabled("tools.transform.explainRegex"))
        XCTAssertFalse(try enabled("tools.transform.decode"))
        // Something that decodes.
        editor.textView.selectedRange = ns.range(of: jwt)
        XCTAssertFalse(try enabled("tools.transform.explainRegex"))
        XCTAssertTrue(try enabled("tools.transform.decode"))
        // Plain text.
        editor.textView.selectedRange = ns.range(of: "ordinary")
        XCTAssertFalse(try enabled("tools.transform.explainRegex"))
        XCTAssertFalse(try enabled("tools.transform.decode"))
        // Neither changes the text or leaves an undo step.
        XCTAssertEqual(editor.textView.text, text)
        XCTAssertFalse(editor.textView.undoManager?.canUndo ?? false)
    }

    /// The menu items open the same results as the commands they call.
    func testOverflowExplainRegexAndDecodeSelectionPresentTheirResults() throws {
        let jwt = "eyJhbGciOiJub25lIn0.eyJzdWIiOiIxIn0."
        let text = "^[a-z]+$ \(jwt) ordinary"
        let ns = text as NSString
        let jwtTitle = try XCTUnwrap(Decode.decode(jwt)?.title)
        let cases = [
            ("tools.transform.explainRegex", "^[a-z]+$", String(localized: "Regex, explained")),
            ("tools.transform.decode", jwt, jwtTitle),
        ]
        for (id, selection, title) in cases {
            let editor = editor(text)
            editor.textView.selectedRange = ns.range(of: selection)
            try selectionTool(editor, id).performWithSender(nil, target: nil)
            for _ in 0..<50 where editor.presentedViewController == nil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            XCTAssertNotNil(editor.presentedViewController, id)
            XCTAssertEqual(editor.textView.text, text, id)
            let navigation = try XCTUnwrap(editor.presentedViewController as? UINavigationController, id)
            let result = try XCTUnwrap(navigation.topViewController as? ToolResultViewController, id)
            XCTAssertEqual(result.title, title, id)
        }
    }

    /// They are not edits: a read-only document keeps them, enabled by the
    /// selection alone, while every transform is disabled.
    func testReadOnlyKeepsExplainRegexAndDecodeSelection() throws {
        let jwt = "eyJhbGciOiJub25lIn0.eyJzdWIiOiIxIn0."
        let text = "^[a-z]+$ \(jwt) ordinary"
        let ns = text as NSString
        let editor = editor(text, readOnly: true)
        XCTAssertFalse(editor.lineEditable)
        func disabled() throws -> [String] {
            actions(try moreTextTools(editor).children).filter { $0.attributes.contains(.disabled) }.compactMap(\.accessibilityIdentifier)
        }
        editor.textView.selectedRange = ns.range(of: "^[a-z]+$")
        XCTAssertEqual(try disabled(), Self.transformIDs + ["tools.transform.decode"])
        editor.textView.selectedRange = ns.range(of: jwt)
        XCTAssertEqual(try disabled(), Self.transformIDs + ["tools.transform.explainRegex"])
        editor.textView.selectedRange = ns.range(of: "ordinary")
        XCTAssertEqual(try disabled(), Self.transformIDs + Self.selectionToolIDs)
    }

    /// The menu bar's Text Tools: the transforms with the Mac's key
    /// equivalents, then Explain Regex, Decode Selection and Find TODOs.
    func testMenuBarListsEveryToolWithTheMacsKeys() throws {
        let insertions = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true)
        let menu = try XCTUnwrap(allSubmenus(insertions.map(\.menu)).first { $0.title == "Text Tools" })
        let keys = keyCommands(menu.children)
        XCTAssertEqual(keys.map(\.title), Self.tools.map(\.displayName))
        XCTAssertEqual(keys.map { $0.propertyList as? String }, Self.tools.map(\.rawValue))
        XCTAssertTrue(keys.allSatisfy { $0.action == #selector(EditorViewController.textToolMenu(_:)) })
        let groups = menu.children.compactMap { $0 as? UIMenu }
        XCTAssertEqual(groups.map { keyCommands($0.children).compactMap { $0.propertyList as? String } }.filter { !$0.isEmpty },
                       Self.groups.map { $0.map(\.rawValue) })
        XCTAssertEqual(groups.last?.children.compactMap { ($0 as? UICommand)?.title }, ["Explain Regex", "Decode Selection", "Find TODOs"])
        let cc: UIKeyModifierFlags = [.control, .command]
        let want: [(TextTool, String, UIKeyModifierFlags)] = [
            (.sortAscending, "s", cc), (.sortDescending, "s", cc.union(.shift)), (.sortNumeric, "s", cc.union(.alternate)),
            (.removeDuplicateLines, "r", cc), (.reverseLines, "r", cc.union(.shift)), (.joinLines, "j", cc),
            (.trimTrailingWhitespace, "w", cc), (.reflowParagraph, "h", cc), (.uppercase, "u", cc), (.lowercase, "l", cc), (.titleCase, "t", cc),
            (.jsonPrettyPrint, "j", cc.union(.alternate)), (.jsonMinify, "j", cc.union([.alternate, .shift])),
            (.base64Encode, "b", cc), (.base64Decode, "b", cc.union(.shift)),
            (.urlEncode, "e", cc), (.urlDecode, "e", cc.union(.shift)),
        ]
        XCTAssertEqual(want.count, keys.count)
        for (key, (tool, input, modifiers)) in zip(keys, want) {
            XCTAssertEqual(key.propertyList as? String, tool.rawValue)
            XCTAssertEqual(key.input, input, tool.rawValue)
            XCTAssertEqual(key.modifierFlags, modifiers, tool.rawValue)
        }
        // No clash with another key command of the menu bar or the editor.
        let editor = editor("a\n")
        let all = keyCommands(insertions.map(\.menu)) + (editor.keyCommands ?? []) + (editor.textView.keyCommands ?? [])
        for key in keys {
            let same = all.filter { $0.input == key.input && $0.modifierFlags == key.modifierFlags }
            XCTAssertEqual(same.map(\.title), [key.title], "\(key.title): its key is taken twice")
        }
    }

    /// The key command's sender carries the tool.
    func testKeyCommandAppliesItsTool() throws {
        let editor = editor("b\na\n")
        let insertions = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true)
        let key = try XCTUnwrap(keyCommands(insertions.map(\.menu)).first { $0.propertyList as? String == TextTool.sortAscending.rawValue })
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.textToolMenu(_:)), withSender: key))
        editor.textToolMenu(key)
        XCTAssertEqual(editor.textView.text, "a\nb\n")
    }

    // MARK: What a tool applies to

    /// Nothing selected: the whole document, the caret at the start after.
    func testNoSelectionAppliesToWholeDocument() throws {
        // (Reflow Paragraph takes the caret's paragraph, not the document: testReflowParagraph...)
        for tool in Self.tools where !tool.isParagraphBased {
            let text = tool == .base64Decode ? "aG9vdA==" : tool == .urlDecode ? "a%20b" : tool == .jsonPrettyPrint || tool == .jsonMinify
                ? "{ \"b\": [1, 2],\n\"a\": 1 }\n" : "pear  \n10 apple\nPear  \n2 fig\npear  \n"
            let editor = editor(text)
            editor.textView.selectedRange = NSRange(location: 3, length: 0)
            try menuAction(editor, tool).performWithSender(nil, target: nil)
            let want = try TextTools.apply(tool, to: text)
            XCTAssertNotEqual(want, text, tool.rawValue)
            XCTAssertEqual(editor.textView.text, want, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 0, length: 0), tool.rawValue)
            XCTAssertNil(editor.presentedViewController, tool.rawValue)
        }
    }

    /// A partial selection: a line tool takes the whole lines it touches
    /// and only those; the result is selected.
    func testLineToolWidensSelectionToWholeLines() throws {
        let text = "zebra\ncherry\nbanana\napple\nlast\n"
        let ns = text as NSString
        let editor = editor(text)
        // From inside "cherry" to inside "apple".
        let from = ns.range(of: "erry").location, to = ns.range(of: "pple").location
        editor.textView.selectedRange = NSRange(location: from, length: to - from)
        editor.applyTextTool(.sortAscending)
        let lines = ns.lineRange(for: NSRange(location: from, length: to - from))
        XCTAssertEqual(ns.substring(with: lines), "cherry\nbanana\napple\n")
        let sorted = try TextTools.apply(.sortAscending, to: ns.substring(with: lines))
        XCTAssertEqual(sorted, "apple\nbanana\ncherry\n")
        XCTAssertEqual(editor.textView.text, ns.replacingCharacters(in: lines, with: sorted))
        XCTAssertEqual(editor.textView.text, "zebra\napple\nbanana\ncherry\nlast\n")
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: lines.location, length: (sorted as NSString).length))
        // Not what the whole document sorted would be.
        XCTAssertNotEqual(editor.textView.text, try TextTools.apply(.sortAscending, to: text))
    }

    /// A tool that isn't line-based takes the selection exactly.
    func testOtherToolsTakeTheSelectionExactly() throws {
        let text = "one two three\n"
        let editor = editor(text)
        let range = (text as NSString).range(of: "two")
        editor.textView.selectedRange = range
        editor.applyTextTool(.uppercase)
        XCTAssertEqual(editor.textView.text, "one TWO three\n")
        XCTAssertEqual(editor.textView.selectedRange, range)
        editor.applyTextTool(.base64Encode)
        XCTAssertEqual(editor.textView.text, "one VFdP three\n")
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: range.location, length: 4))
    }

    // MARK: Reflow Paragraph

    /// The caret's paragraph is filled to Settings › Writing's column, the others
    /// stay as they are, the caret ends the paragraph, and one undo puts it all back.
    func testReflowParagraphFillsTheCaretsParagraphAsOneUndoStep() throws {
        let text = "alpha beta gamma delta epsilon zeta eta theta\niota kappa\n\nnext paragraph stays on\ntwo lines\n"
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "readableColumns")
        defer { if let saved { defaults.set(saved, forKey: "readableColumns") } else { defaults.removeObject(forKey: "readableColumns") } }
        AppSettings.readableColumns = 60
        let editor = editor(text)
        let undo = try XCTUnwrap(editor.textView.undoManager)
        editor.textView.selectedRange = NSRange(location: 8, length: 0)
        editor.applyTextTool(.reflowParagraph)
        XCTAssertEqual(editor.textView.text, "alpha beta gamma delta epsilon zeta eta theta iota kappa\n\nnext paragraph stays on\ntwo lines\n")
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 56, length: 0), "the caret ends the paragraph")
        XCTAssertEqual(undo.undoActionName, TextTool.reflowParagraph.displayName)
        undo.undo()
        XCTAssertEqual(editor.textView.text, text)
        XCTAssertFalse(undo.canUndo, "one undo step")
        // A selection across both paragraphs fills both.
        editor.textView.selectedRange = NSRange(location: 4, length: text.count - 8)
        editor.applyTextTool(.reflowParagraph)
        XCTAssertEqual(editor.textView.text, "alpha beta gamma delta epsilon zeta eta theta iota kappa\n\nnext paragraph stays on two lines\n")
        // On a blank line nothing happens.
        let blank = self.editor("one\n\ntwo\n")
        blank.textView.selectedRange = NSRange(location: 4, length: 0)
        blank.applyTextTool(.reflowParagraph)
        XCTAssertEqual(blank.textView.text, "one\n\ntwo\n")
        XCTAssertFalse(blank.textView.undoManager?.canUndo ?? false)
    }

    // MARK: Undo

    /// One undo step, named for the tool, puts the text and the selection
    /// back; redo applies it again.
    func testOneUndoRestoresTheText() throws {
        let text = "c\nb\na\nb\n"
        for tool in [TextTool.sortAscending, .removeDuplicateLines, .reverseLines, .joinLines, .uppercase, .base64Encode, .urlEncode] {
            let editor = editor(text)
            let undo = try XCTUnwrap(editor.textView.undoManager)
            XCTAssertFalse(undo.canUndo, tool.rawValue)
            editor.applyTextTool(tool)
            let want = try TextTools.apply(tool, to: text)
            XCTAssertEqual(editor.textView.text, want, tool.rawValue)
            XCTAssertTrue(undo.canUndo, tool.rawValue)
            XCTAssertEqual(undo.undoActionName, tool.displayName, tool.rawValue)
            undo.undo()
            XCTAssertEqual(editor.textView.text, text, tool.rawValue)
            XCTAssertFalse(undo.canUndo, "\(tool.rawValue): more than one undo step")
            undo.redo()
            XCTAssertEqual(editor.textView.text, want, tool.rawValue)
            undo.undo()
            XCTAssertEqual(editor.textView.text, text, tool.rawValue)
        }
    }

    /// The selection, in UTF-16 units after an emoji (two units), through
    /// the transform, undo and redo: the result is selected, undo selects
    /// what was selected before, redo the result again.
    func testUndoAndRedoRestoreTheSelection() throws {
        let text = "🦉 owl hoots\nnext\n"
        let ns = text as NSString
        let before = ns.range(of: "owl")
        XCTAssertEqual(before, NSRange(location: 3, length: 3))
        for tool in [TextTool.uppercase, .base64Encode] {
            let editor = editor(text)
            let undo = try XCTUnwrap(editor.textView.undoManager)
            editor.textView.selectedRange = before
            editor.applyTextTool(tool)
            let output = try TextTools.apply(tool, to: "owl")
            let after = NSRange(location: before.location, length: (output as NSString).length)
            let want = ns.replacingCharacters(in: before, with: output)
            XCTAssertEqual(editor.textView.text, want, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, after, tool.rawValue)
            undo.undo()
            XCTAssertEqual(editor.textView.text, text, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, before, tool.rawValue)
            undo.redo()
            XCTAssertEqual(editor.textView.text, want, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, after, tool.rawValue)
            undo.undo()
            XCTAssertEqual(editor.textView.text, text, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, before, tool.rawValue)
        }
        XCTAssertEqual(try TextTools.apply(.base64Encode, to: "owl"), "b3ds")
        // A line tool: the whole lines the selection touches, then the
        // selection as it was.
        let editor = editor("🦉 b\n🦉 a\nlast\n")
        let undo = try XCTUnwrap(editor.textView.undoManager)
        let partial = NSRange(location: 3, length: 5)
        editor.textView.selectedRange = partial
        editor.applyTextTool(.sortAscending)
        XCTAssertEqual(editor.textView.text, "🦉 a\n🦉 b\nlast\n")
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 0, length: 10))
        undo.undo()
        XCTAssertEqual(editor.textView.text, "🦉 b\n🦉 a\nlast\n")
        XCTAssertEqual(editor.textView.selectedRange, partial)
        undo.redo()
        XCTAssertEqual(editor.textView.text, "🦉 a\n🦉 b\nlast\n")
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 0, length: 10))
    }

    // MARK: Line endings

    private func wait(_ what: String, _ start: (@escaping (Bool) -> Void) -> Void) {
        let done = expectation(description: what)
        var ok = false
        start { ok = $0; done.fulfill() }
        wait(for: [done], timeout: 20)
        XCTAssertTrue(ok, what)
    }

    /// A file on disk with `bytes`, opened in an editor.
    private func opened(_ bytes: String) throws -> (URL, TextDocument, EditorViewController) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TextTransformTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("mixed.txt")
        try Data(bytes.utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        wait("open") { doc.open(completionHandler: $0) }
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return (url, doc, editor)
    }

    private func bytes(_ editor: EditorViewController) throws -> [UInt8] {
        [UInt8](try editor.document.serialized(editor.textView.textStorage.string))
    }

    func testDecodeNormalizesCRLFThroughUndoRedoAndReopen() throws {
        let cases: [(TextTool, String)] = [(.base64Decode, "YQ0KYg=="), (.urlDecode, "a%0D%0Ab")]
        let decodedText = "a\nb\nTAIL\n"
        let decodedBytes = Array("a\r\nb\r\nTAIL\r\n".utf8)
        let decodedSelection = NSRange(location: 0, length: 3)
        for (tool, token) in cases {
            let original = "\(token)\r\nTAIL\r\n"
            let originalText = "\(token)\nTAIL\n"
            let (url, doc, editor) = try opened(original)
            let undo = try XCTUnwrap(editor.textView.undoManager)
            let tokenSelection = (originalText as NSString).range(of: token)
            XCTAssertEqual(doc.lineEnding, .crlf, tool.rawValue)
            XCTAssertEqual(editor.textView.text, originalText, tool.rawValue)
            XCTAssertEqual(try bytes(editor), Array(original.utf8), tool.rawValue)
            editor.textView.selectedRange = tokenSelection

            editor.applyTextTool(tool)
            XCTAssertEqual(editor.textView.text, decodedText, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, decodedSelection, tool.rawValue)
            XCTAssertEqual(try bytes(editor), decodedBytes, tool.rawValue)

            undo.undo()
            XCTAssertEqual(editor.textView.text, originalText, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, tokenSelection, tool.rawValue)
            XCTAssertEqual(try bytes(editor), Array(original.utf8), tool.rawValue)
            undo.redo()
            XCTAssertEqual(editor.textView.text, decodedText, tool.rawValue)
            XCTAssertEqual(editor.textView.selectedRange, decodedSelection, tool.rawValue)
            XCTAssertEqual(try bytes(editor), decodedBytes, tool.rawValue)

            wait("save \(tool.rawValue)") { doc.save(to: url, for: .forOverwriting, completionHandler: $0) }
            XCTAssertEqual(editor.textView.text, decodedText, tool.rawValue)
            XCTAssertEqual([UInt8](try Data(contentsOf: url)), decodedBytes, tool.rawValue)
            wait("close \(tool.rawValue)") { doc.close(completionHandler: $0) }

            let reopened = TextDocument(fileURL: url)
            wait("reopen \(tool.rawValue)") { reopened.open(completionHandler: $0) }
            XCTAssertEqual(reopened.text, decodedText, tool.rawValue)
            XCTAssertEqual([UInt8](try reopened.serialized(reopened.text)), decodedBytes, tool.rawValue)
            wait("close reopened \(tool.rawValue)") { reopened.close(completionHandler: $0) }
        }
    }

    /// Trim Trailing Whitespace keeps every line, so a file that mixes
    /// line endings keeps each one as it was (as the Mac does): byte for
    /// byte through the transform, undo, redo, a save and a reload.
    func testTrimTrailingWhitespaceKeepsMixedLineEndings() throws {
        let cases: [(original: String, trimmed: String)] = [
            ("a \nb \r\nc \n", "a\nb\r\nc\n"),
            ("a\t\r\nb  \nc \r\n\r\nd \re  ", "a\r\nb\nc\r\n\r\nd\re"),
        ]
        for (original, trimmed) in cases {
            let (url, doc, editor) = try opened(original)
            XCTAssertTrue(doc.mixedLineEndings, original.debugDescription)
            let undo = try XCTUnwrap(editor.textView.undoManager)
            XCTAssertEqual(try bytes(editor), Array(original.utf8))
            editor.applyTextTool(.trimTrailingWhitespace)
            XCTAssertEqual(try bytes(editor), Array(trimmed.utf8), "transform")
            XCTAssertEqual(undo.undoActionName, TextTool.trimTrailingWhitespace.displayName)
            undo.undo()
            XCTAssertEqual(try bytes(editor), Array(original.utf8), "undo")
            XCTAssertFalse(undo.canUndo)
            undo.redo()
            XCTAssertEqual(try bytes(editor), Array(trimmed.utf8), "redo")
            undo.undo()
            XCTAssertEqual(try bytes(editor), Array(original.utf8), "second undo")
            undo.redo()
            XCTAssertEqual(try bytes(editor), Array(trimmed.utf8), "second redo")
            // Saved, and read back by a document of its own.
            wait("save") { doc.save(to: url, for: .forOverwriting, completionHandler: $0) }
            XCTAssertEqual([UInt8](try Data(contentsOf: url)), Array(trimmed.utf8), "saved")
            let again = TextDocument(fileURL: url)
            wait("reopen") { again.open(completionHandler: $0) }
            XCTAssertTrue(again.mixedLineEndings)
            XCTAssertEqual(again.text, editor.textView.text)
            XCTAssertEqual([UInt8](try again.serialized(again.text)), Array(trimmed.utf8), "reloaded")
            // Undo after the save: the file's first bytes again, and saved.
            undo.undo()
            XCTAssertEqual(try bytes(editor), Array(original.utf8), "undo after save")
            wait("save undone") { doc.save(to: url, for: .forOverwriting, completionHandler: $0) }
            XCTAssertEqual([UInt8](try Data(contentsOf: url)), Array(original.utf8), "saved undone")
            wait("close again") { again.close(completionHandler: $0) }
            wait("close") { doc.close(completionHandler: $0) }
        }
    }

    /// A partial selection: only the lines it touches are trimmed, and
    /// every break, inside the edit and after it, stays its own kind.
    func testTrimSelectionKeepsMixedLineEndings() throws {
        let original = "a \r\nb \nc \r\nd \ne \r\n"
        let (_, doc, editor) = try opened(original)
        let undo = try XCTUnwrap(editor.textView.undoManager)
        // LF text "a \nb \nc \nd \ne \n": from "b" into "c".
        XCTAssertEqual(editor.textView.text, "a \nb \nc \nd \ne \n")
        editor.textView.selectedRange = NSRange(location: 3, length: 4)
        editor.applyTextTool(.trimTrailingWhitespace)
        XCTAssertEqual(editor.textView.text, "a \nb\nc\nd \ne \n")
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 3, length: 4))
        XCTAssertEqual(try bytes(editor), Array("a \r\nb\nc\r\nd \ne \r\n".utf8))
        undo.undo()
        XCTAssertEqual(try bytes(editor), Array(original.utf8))
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: 3, length: 4))
        undo.redo()
        XCTAssertEqual(try bytes(editor), Array("a \r\nb\nc\r\nd \ne \r\n".utf8))
        // A tool that rewrites lines (not line-keeping) still gives its
        // breaks the file's most common kind (CRLF here), as before.
        XCTAssertEqual(doc.lineEnding, .crlf)
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.applyTextTool(.reverseLines)
        XCTAssertEqual(try bytes(editor), Array("e \r\nd \r\nc\r\nb\r\na \r\n".utf8))
        wait("close") { doc.close(completionHandler: $0) }
    }

    /// A tool that changes nothing leaves no undo step.
    func testNoChangeLeavesNoUndoStep() throws {
        let editor = editor("a\nb\n")
        editor.applyTextTool(.sortAscending)
        XCTAssertEqual(editor.textView.text, "a\nb\n")
        XCTAssertFalse(try XCTUnwrap(editor.textView.undoManager).canUndo)
    }

    // MARK: Errors

    /// Input the tool refuses: the text stays, nothing to undo, and an
    /// alert says why in the core error's words.
    func testInvalidInputLeavesTextAndShowsTheError() throws {
        let cases: [(TextTool, String)] = [(.jsonPrettyPrint, "{ \"a\": }\n"), (.jsonMinify, "[1, 2"), (.base64Decode, "not base64!"),
                                           (.urlDecode, "100%zz")]
        for (tool, text) in cases {
            let editor = editor(text)
            var thrown: Error?
            XCTAssertThrowsError(try TextTools.apply(tool, to: text), tool.rawValue) { thrown = $0 }
            let message = try XCTUnwrap(thrown).localizedDescription
            XCTAssertFalse(message.isEmpty)
            try menuAction(editor, tool).performWithSender(nil, target: nil)
            XCTAssertEqual(editor.textView.text, text, tool.rawValue)
            XCTAssertFalse(try XCTUnwrap(editor.textView.undoManager).canUndo, tool.rawValue)
            let alert = try XCTUnwrap(waitForAlert(editor), "\(tool.rawValue): no alert")
            XCTAssertEqual(alert.title, "\(tool.displayName) failed")
            XCTAssertEqual(alert.message, message, tool.rawValue)
            XCTAssertEqual(alert.actions.map(\.title), ["OK"])
            editor.dismiss(animated: false)
        }
    }

    // MARK: Read-only

    /// A read-only document: disabled in both menus, and nothing happens
    /// if one is applied anyway.
    func testReadOnlyDisablesAndRefuses() throws {
        let text = "b\na\n"
        let editor = editor(text, readOnly: true)
        XCTAssertFalse(editor.lineEditable)
        XCTAssertFalse(editor.canPerformAction(#selector(EditorViewController.textToolMenu(_:)), withSender: nil))
        let all = actions(try moreTextTools(editor).children)
        // The transforms; Explain Regex and Decode Selection, which follow
        // them, are not edits (testReadOnlyKeepsExplainRegexAndDecodeSelection).
        XCTAssertEqual(all.compactMap(\.accessibilityIdentifier), Self.transformIDs + Self.selectionToolIDs)
        let items = Array(all.prefix(Self.tools.count))
        XCTAssertEqual(items.count, Self.tools.count)
        XCTAssertTrue(items.allSatisfy { $0.attributes.contains(.disabled) })
        let insertions = MenuBar.insertions(hasFind: true, hasSpelling: true, hasAppSettings: true)
        for tool in Self.tools {
            editor.applyTextTool(tool)
            try menuAction(editor, tool).performWithSender(nil, target: nil)
            let key = try XCTUnwrap(keyCommands(insertions.map(\.menu)).first { $0.propertyList as? String == tool.rawValue })
            editor.textToolMenu(key)
            XCTAssertEqual(editor.textView.text, text, tool.rawValue)
        }
        XCTAssertNil(editor.presentedViewController)
        XCTAssertFalse(editor.textView.undoManager?.canUndo ?? false)
        // Editable: enabled.
        let editable = self.editor(text)
        XCTAssertTrue(editable.canPerformAction(#selector(EditorViewController.textToolMenu(_:)), withSender: nil))
    }
}
