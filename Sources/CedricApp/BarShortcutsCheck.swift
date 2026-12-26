import AppKit
import CedricCore

/// CEDRIC_CHECK=barshortcuts (Scripts/tools-check.sh): the shortcuts that
/// are also in a bar's pop-up menu (headings, zoom) work in every tab, with
/// the Context Bar shown and after it is hidden. AppKit lets one menu item
/// have a shortcut: a pop-up in a window takes it from the menu bar's item.
/// With the app active the keys go through AppKit's own lookup.
@MainActor
extension DevChecks {
    static func barShortcutsCheck(_ app: AppDelegate) {
        let start = "Title line\ntext\n"
        let tabs = (1...3).compactMap { app.open(write("bar\($0).md", start)) }
        guard tabs.count == 3 else { expect(false, "three tabs open"); finish(); return }
        // An override, so that the toggles below never write the user's setting.
        Settings.shared.contextBarOverride = Settings.shared.showContextBar
        func inMenu(_ command: String) -> String { ContextBarView.menuItem(command).map(MenuShortcuts.name) ?? "none" }
        func menuBar(_ when: String) {
            let have = ["markdownHeading1Menu:", "markdownHeading2Menu:", "markdownHeading3Menu:", "zoomIn:", "zoomOut:", "zoomReset:"].map(inMenu)
            expect(have == ["⌘1", "⌘2", "⌘3", "⌘=", "⌘-", "⌘0"], "\(when): the menu bar keeps its shortcuts", "\(have)")
        }
        /// Sent even when the menu bar has no such item: a pop-up may answer.
        func press(_ ch: String) {
            guard NSApp.isActive, let w = NSApp.keyWindow else { key(ch, [.command]); return }
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                           isARepeat: false, keyCode: keyCodes[Character(ch)] ?? 0) else { return }
            NSApp.sendEvent(e)
        }
        var steps: [Step] = []
        for (when, shown) in [("Context Bar hidden", false), ("Context Bar shown", true), ("hidden again", false)] {
            steps.append(sync {
                if Settings.shared.showContextBar != shown { app.toggleContextBarMenu(nil) }
                expect(tabs.allSatisfy { ($0.contextBar != nil) == shown }, "\(when): in every tab")
            })
            for (n, tab) in tabs.enumerated() {
                steps.append(sync {
                    tab.window?.makeKeyAndOrderFront(nil)
                    tab.window?.makeFirstResponder(tab.textView)
                    tab.textView.setSelectedRange(NSRange(location: 3, length: 0))
                })
                steps.append(sync {
                    menuBar("\(when), tab \(n + 1)")
                    press("2")
                    expect(tab.text == "## " + start, "\(when), tab \(n + 1): ⌘2 makes a heading", tab.text.debugDescription)
                    let size = tab.textView.font?.pointSize ?? 0
                    press("=")
                    expect((tab.textView.font?.pointSize ?? 0) > size, "\(when), tab \(n + 1): ⌘= makes the text larger", "\(size) → \(tab.textView.font?.pointSize ?? 0)")
                    press("0")
                })
                steps.append(sync { tab.textView.undoManager?.undo(); expect(tab.text == start, "undone", tab.text.debugDescription) })
            }
        }
        run(steps)
    }
}
