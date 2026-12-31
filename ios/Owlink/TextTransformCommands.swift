import UIKit
import CedricCore

// Text › Text Tools on iOS (the Mac's EditorTools.applyTextTool): the shared
// core's transforms, applied to the selection, or to the whole document
// when nothing is selected, as one undo step. XML Pretty Print is the
// Mac's only (iOS Foundation has no XMLDocument).
extension EditorViewController {
    /// The Mac's order, groups and key equivalents (⌃⌘ + a letter; ⇧ for
    /// the inverse).
    static let textTransformGroups: [[(tool: TextTool, input: String, modifiers: UIKeyModifierFlags)]] = [
        [
            (.sortAscending, "s", [.control, .command]),
            (.sortDescending, "s", [.control, .command, .shift]),
            (.sortNumeric, "s", [.control, .command, .alternate]),
            (.removeDuplicateLines, "r", [.control, .command]),
            (.reverseLines, "r", [.control, .command, .shift]),
            (.joinLines, "j", [.control, .command]),
            (.trimTrailingWhitespace, "w", [.control, .command]),
            (.reflowParagraph, "h", [.control, .command]),
        ],
        [
            (.uppercase, "u", [.control, .command]),
            (.lowercase, "l", [.control, .command]),
            (.titleCase, "t", [.control, .command]),
        ],
        [
            (.jsonPrettyPrint, "j", [.control, .command, .alternate]),
            (.jsonMinify, "j", [.control, .command, .alternate, .shift]),
        ],
        [
            (.base64Encode, "b", [.control, .command]),
            (.base64Decode, "b", [.control, .command, .shift]),
            (.urlEncode, "e", [.control, .command]),
            (.urlDecode, "e", [.control, .command, .shift]),
        ],
    ]

    static let textTransformActions: Set<Selector> = [#selector(textToolMenu(_:))]

    /// The menu bar's Text Tools transforms: one inline group per group,
    /// the tool's raw value as the command's property list.
    static func textTransformKeyCommands() -> [UIMenu] {
        textTransformGroups.map { group in
            UIMenu(options: .displayInline, children: group.map { entry in
                UIKeyCommand(title: entry.tool.displayName, action: #selector(textToolMenu(_:)), input: entry.input,
                             modifierFlags: entry.modifiers, propertyList: entry.tool.rawValue)
            })
        }
    }

    @objc func textToolMenu(_ sender: Any?) {
        guard let raw = (sender as? UICommand)?.propertyList as? String, let tool = TextTool(rawValue: raw) else { return }
        applyTextTool(tool)
    }

    /// The ⋯ menu's Text Tools submenu (under More ›): the transforms,
    /// disabled when the text can't be edited, then, as on the Mac, Explain
    /// Regex and Decode Selection. Those two only read the selection, so a
    /// read-only document keeps them; each is enabled when the selection
    /// looks like its kind.
    func textToolsMenu() -> UIMenu {
        let editable = lineEditable
        var groups = Self.textTransformGroups.map { group in
            UIMenu(options: .displayInline, children: group.map { entry in
                let action = UIAction(title: entry.tool.displayName) { [weak self] _ in self?.applyTextTool(entry.tool) }
                action.accessibilityIdentifier = "tools.transform.\(entry.tool.rawValue)"
                if !editable { action.attributes = .disabled }
                return action
            })
        }
        let states = textToolStates(selection: textView.selectedRange)
        let explain = UIAction(title: String(localized: "Explain Regex")) { [weak self] _ in self?.explainRegex() }
        explain.accessibilityIdentifier = "tools.transform.explainRegex"
        if !states.explain { explain.attributes = .disabled }
        let decode = UIAction(title: String(localized: "Decode Selection")) { [weak self] _ in self?.decodeSelection() }
        decode.accessibilityIdentifier = "tools.transform.decode"
        if !states.decode { decode.attributes = .disabled }
        groups.append(UIMenu(options: .displayInline, children: [explain, decode]))
        return UIMenu(title: String(localized: "Text Tools"), image: UIImage(systemName: "textformat"), children: groups)
    }

    /// Applies a text tool to the selection, or the whole document if
    /// nothing is selected, as one undo step. Line tools widen a partial
    /// selection to whole lines. A tool that fails (not JSON, not Base64…)
    /// says why and leaves the text as it is.
    func applyTextTool(_ tool: TextTool) {
        guard lineEditable else { return }
        let ns = textView.textStorage.string as NSString
        var range = textView.selectedRange
        guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return }
        let hadSelection = range.length > 0
        let wholeDocument = !tool.isParagraphBased && (range.length == 0 || range.length == ns.length)
        if tool.isParagraphBased {
            // The paragraph at the caret, or every paragraph a selection touches: never the whole document.
            guard let paragraphs = HardWrap.paragraphRange(for: range, in: ns) else { return }
            range = paragraphs
        } else if range.length == 0 {
            range = NSRange(location: 0, length: ns.length)
        } else if tool.isLineBased {
            range = TextTools.wholeLines(range, in: ns)
        }
        let input = ns.substring(with: range)
        let output: String
        do {
            output = TextCodec.normalizeLineEndings(try TextTools.apply(tool, to: input, columns: AppSettings.readableColumns))
        } catch {
            let alert = UIAlertController(title: String(localized: "\(tool.displayName) failed"),
                                          message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
            present(alert, animated: true)
            return
        }
        guard output != input else { return }
        let newRange = NSRange(location: range.location, length: (output as NSString).length)
        var selection = wholeDocument ? NSRange(location: 0, length: 0) : newRange
        if tool.isParagraphBased, !hadSelection {
            // The caret ends the paragraph (before its final newline).
            let end = newRange.location + newRange.length - (output.hasSuffix("\n") ? 1 : 0)
            selection = NSRange(location: max(end, newRange.location), length: 0)
        }
        let edit = tool.isParagraphBased ? HardWrap.changedLines(at: range.location, from: input, to: output) : (range, output)
        applyTextEdit(TextEdit(range: edit.0, replacement: edit.1, selection: selection),
                      actionName: tool.displayName)
    }
}
