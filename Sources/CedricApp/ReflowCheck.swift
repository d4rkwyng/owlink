import AppKit
import CedricCore

/// CEDRIC_CHECK=reflow (Scripts/reflow-check.sh): Text › Text Tools ›
/// Reflow Paragraph. The menu item exists with ⌃⌘H and no shortcut in the
/// app clashes with it or the system's; with the caret in a paragraph the
/// menu fills that paragraph to Settings › Writing's column (60 here) and
/// leaves the other alone, the caret ends the paragraph, and one Undo puts
/// the text back; a selection across paragraphs fills both, widened to
/// whole paragraphs; on a blank line nothing happens and nothing is
/// undoable; a list and a quote keep their markers; the Readable Width
/// setting is the column.
@MainActor
extension DevChecks {
    static func reflowCheck(_ app: AppDelegate) {
        let defaults = UserDefaults.standard
        let savedColumns = defaults.object(forKey: "readableColumns")
        let one = "Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega"
        let two = "Second paragraph that is also long enough to need a break somewhere in the middle of the line"
        let md = "- list item that is long enough to need wrapping onto a second line of text here\n> a quote that is long enough to need wrapping onto a second line of text here, yes\n"
        let text = one + "\n\n" + two + "\n"
        let tab = app.open(write("reflow.txt", text))!
        let mdTab = app.open(write("reflow.md", md))!
        sized(tab)
        sized(mdTab)
        func s(_ t: EditorWindowController) -> NSString { t.textView.string as NSString }
        let wantOne = HardWrap.reflow(one + "\n", columns: 60)
        let wantTwo = HardWrap.reflow(two + "\n", columns: 60)
        var steps: [Step] = []
        steps += [
            sync {
                defaults.set(60, forKey: "readableColumns")
                focus(tab)
                let item = menuItem("h", [.control, .command])
                expect(item?.title == "Reflow Paragraph", "Text › Text Tools › Reflow Paragraph has ⌃⌘H", item?.title ?? "none")
                expect(item.map { app.validateMenuItem($0) } == true, "…and is enabled in a text tab")
                expect(dumpShortcuts(), "no shortcut clashes with another item or the system's")
                expect(Settings.shared.readableColumns == 60, "the column is Settings › Writing's Readable Width column")
                tab.textView.window?.makeFirstResponder(tab.textView)
                tab.textView.setSelectedRange(NSRange(location: 12, length: 0))
                if let item { app.textToolMenu(item) }
            },
            sync {
                expect(s(tab) as String == wantOne + "\n" + two + "\n",
                       "the caret's paragraph is filled and the other left as it was", s(tab) as String)
                let lines = (s(tab) as String).components(separatedBy: "\n")
                expect(lines.prefix(3).allSatisfy { HardWrap.width(of: $0) <= 60 } && lines.count >= 5, "no line of it is wider than the column")
                expect(tab.textView.selectedRange().length == 0 && tab.textView.selectedRange().location == (wantOne as NSString).length - 1,
                       "the caret ends the paragraph", "\(tab.textView.selectedRange())")
                expect(tab.doc.isDirty, "it is an edit")
                tab.textView.undoManager?.undo()
            },
            sync {
                expect(s(tab) as String == text, "one Undo puts the text back")
                expect(tab.textView.undoManager?.canUndo == false, "…and there was only that one step")
                tab.textView.undoManager?.redo()
            },
            sync {
                expect((s(tab) as String).hasPrefix(wantOne), "Redo fills it again")
                tab.textView.undoManager?.undo()
                // A selection from inside the first paragraph to inside the second: both, whole.
                tab.textView.setSelectedRange(NSRange(location: 6, length: (text as NSString).length - 12))
                app.textToolMenu(menuItem("h", [.control, .command])!)
            },
            sync {
                expect(s(tab) as String == wantOne + "\n" + wantTwo, "a selection across two paragraphs fills both, whole", s(tab) as String)
                tab.textView.undoManager?.undo()
                expect(s(tab) as String == text, "…as one Undo")
                // On the blank line between them: nothing.
                tab.textView.setSelectedRange(NSRange(location: (one as NSString).length + 1, length: 0))
                let before = tab.textView.undoManager?.canUndo ?? false
                app.textToolMenu(menuItem("h", [.control, .command])!)
                expect(s(tab) as String == text && (tab.textView.undoManager?.canUndo ?? false) == before,
                       "on a blank line nothing changes and nothing is undoable")
            },
            sync {
                focus(mdTab)
                mdTab.textView.window?.makeFirstResponder(mdTab.textView)
                mdTab.textView.setSelectedRange(NSRange(location: 0, length: (md as NSString).length))
                app.textToolMenu(menuItem("h", [.control, .command])!)
            },
            sync {
                let out = s(mdTab) as String
                expect(out == HardWrap.reflow(md, columns: 60), "a list item and a quote through the menu", out)
                expect(out.contains("\n  ") && out.contains("\n> "), "…the list's lines hang under its text and the quote keeps its >", out)
                mdTab.doc.markSaved()
                tab.doc.markSaved()
                if let savedColumns { defaults.set(savedColumns, forKey: "readableColumns") } else { defaults.removeObject(forKey: "readableColumns") }
            },
        ]
        run(steps)
    }
}
