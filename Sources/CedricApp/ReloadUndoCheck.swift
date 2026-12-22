import AppKit
import CedricCore

/// CEDRIC_CHECK=reloadundo (opus-07): a clean tab reloaded because another
/// process wrote its file keeps its undo history, selection length, folds
/// and scroll; ⌘Z brings back the text before the reload (and the edits
/// before that), and the tab is unsaved then.
@MainActor
extension DevChecks {
    static func reloadUndoCheck(_ app: AppDelegate) {
        let lines = (1...200).map { "line \($0)" }
        // A foldable Swift-like block is not needed: folds use indentation? Use braces via swift.
        let url = write("ru/reload-undo.txt", lines.joined(separator: "\n") + "\n")
        var tab: EditorWindowController!
        var steps: [(@escaping () -> Void) -> Void] = []
        steps.append(sync {
            tab = app.open(url)
            sized(tab)
            focus(tab)
        })
        steps.append(waitFor("the tab's watch is armed") { tab.fileWatch?.isArmed == true })
        steps.append(sync {
            // An edit, saved: it is in the undo history of a clean tab.
            let ns = tab.text as NSString
            let at = ns.range(of: "line 150").location
            tab.textView.setSelectedRange(NSRange(location: at, length: 0))
            tab.textView.insertText("EDIT ", replacementRange: NSRange(location: at, length: 0))
            _ = tab.save()
            expect(!tab.doc.isDirty, "edited and saved: clean")
            expect(tab.textView.undoManager?.canUndo == true, "edited and saved: Undo is available")
            let ns2 = tab.text as NSString
            let sel = ns2.range(of: "line 20")
            tab.textView.setSelectedRange(sel)
            tab.scrollToLine(10)
            otherProcess("printf 'appended\\n' >> \"$1\"", url.path)
        })
        steps.append(waitFor("outside append: the clean tab reloads", 4) { tab.text.hasSuffix("appended\n") })
        steps.append(sync {
            expect(tab.text.contains("EDIT line 150"), "reloaded text has the saved edit")
            expect(!tab.doc.isDirty, "after the reload: clean")
            expect(tab.textView.undoManager?.canUndo == true, "after the reload: Undo is still available (opus-07)")
            let sel = tab.textView.selectedRange()
            expect(sel.length == ("line 20" as NSString).length, "after the reload: the selection keeps its length", "\(sel)")
            expect((tab.text as NSString).substring(with: sel) == "line 20", "after the reload: the selection is the same text", (tab.text as NSString).substring(with: sel))
            expect(tab.primaryTopLine >= 8 && tab.primaryTopLine <= 12, "after the reload: the scroll position stays", "\(tab.primaryTopLine)")
            tab.textView.undoManager?.undo()
        })
        steps.append(sync {
            expect(!tab.text.hasSuffix("appended\n") && tab.text.contains("EDIT line 150"), "⌘Z: the text before the reload is back", String(tab.text.suffix(30)))
            expect(tab.doc.isDirty, "⌘Z of the reload: the tab is unsaved")
            tab.textView.undoManager?.undo()
        })
        steps.append(sync {
            expect(!tab.text.contains("EDIT line 150"), "⌘Z again: the edit before the save is undone too", String(tab.text.prefix(0)))
        })
        // Folds stay through the reload (opus-07).
        let surl = write("ru/reload-folds.swift", foldingSource)
        var stab: EditorWindowController!
        steps.append(sync {
            stab = app.open(surl)
            sized(stab)
            focus(stab)
            stab.toggleFold(line: 3)
            expect(stab.sessionFolds == [3], "folded a function", "\(stab.sessionFolds ?? [])")
            otherProcess("printf '// appended\\n' >> \"$1\"", surl.path)
        })
        steps.append(waitFor("outside append: the folded clean tab reloads", 4) { stab.text.hasSuffix("// appended\n") })
        steps.append(sync {
            expect(stab.sessionFolds == [3], "after the reload: the fold is still there (opus-07)", "\(stab.sessionFolds ?? [])")
            expect(stab.textView.undoManager?.canUndo == true, "after the reload: Undo is available")
        })
        run(steps)
    }
}
