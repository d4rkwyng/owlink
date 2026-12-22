import AppKit
import CedricCore

/// CEDRIC_CHECK=reloadundo (opus-07): a clean tab reloaded because another
/// process wrote its file keeps its undo history, selection length, folds
/// and scroll; ⌘Z brings back the text before the reload (and the edits
/// before that), and the tab is unsaved then. After the reload the window
/// says what the document does: no edited dot, no unsaved mark in the title,
/// in a plain, split, hidden and large tab.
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
            showsSaved(tab, "after the reload")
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
            expect(tab.window?.isDocumentEdited == true && tab.window?.title.hasSuffix(EditedIndicator.mark) == true,
                   "⌘Z of the reload: the window shows it too", tab.window?.title ?? "-")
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
        // The window's edited dot and title in the other kinds of tab. Each
        // file is compared with what was written: the reload saves nothing.
        let splitURL = write("ru/reload-split.txt", "one\ntwo\n")
        let hiddenURL = write("ru/reload-hidden.txt", "one\ntwo\n")
        let frontURL = write("ru/reload-front.txt", "front\n")
        let largeText = String(repeating: "a line of a file over the background reload size\n", count: 90_000)
        let largeURL = write("ru/reload-large.txt", largeText)
        var split: EditorWindowController!, hidden: EditorWindowController!, front: EditorWindowController!, large: EditorWindowController!
        func show(_ t: EditorWindowController) {
            if let w = t.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(t)
        }
        func bytes(_ u: URL) -> Data? { try? Data(contentsOf: u) }
        steps.append(sync {
            split = app.open(splitURL)
            sized(split)
            show(split)
            split.toggleSplit()
            expect(split.splitEditor != nil, "split tab: split")
        })
        steps.append(waitFor("split tab: its watch is armed") { split.fileWatch?.isArmed == true })
        steps.append(sync { otherProcess("printf 'three\\n' >> \"$1\"", splitURL.path) })
        steps.append(waitFor("split tab: reloads", 4) { split.text == "one\ntwo\nthree\n" })
        steps.append(sync {
            showsSaved(split, "split tab, after the reload")
            _ = split.save()
            expect(bytes(splitURL) == Data("one\ntwo\nthree\n".utf8), "split tab: the file's bytes are the other program's")
            hidden = app.open(hiddenURL)
            sized(hidden)
        })
        steps.append(waitFor("hidden tab: its watch is armed") { hidden.fileWatch?.isArmed == true })
        steps.append(sync {
            front = app.open(frontURL)
            show(front)
            expect(!hidden.isShownTab, "hidden tab: not the shown one")
            otherProcess("printf 'three\\n' >> \"$1\"", hiddenURL.path)
        })
        steps.append(waitFor("hidden tab: marked stale", 4) { hidden.diskCheckPending })
        steps.append(sync {
            showsSaved(hidden, "hidden tab, before it is shown")
            show(hidden)
            hidden.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: hidden.window))
        })
        steps.append(waitFor("hidden tab: shown, it reloads", 4) { hidden.text == "one\ntwo\nthree\n" })
        steps.append(sync {
            showsSaved(hidden, "hidden tab, after the reload")
            _ = hidden.save()
            expect(bytes(hiddenURL) == Data("one\ntwo\nthree\n".utf8), "hidden tab: the file's bytes are the other program's")
            expect(DiskReloadPolicy.readsInBackground(fileSize: Int64(largeText.utf8.count)), "large tab: read off the main thread")
            large = app.open(largeURL)
            sized(large)
            show(large)
        })
        steps.append(waitFor("large tab: loaded and watched", 20) { large.text.utf8.count == largeText.utf8.count && large.fileWatch?.isArmed == true })
        steps.append(sync { otherProcess("printf 'three\\n' >> \"$1\"", largeURL.path) })
        steps.append(waitFor("large tab: reloads", 20) { large.text.hasSuffix("three\n") })
        steps.append(sync {
            showsSaved(large, "large tab, after the reload")
            _ = large.save()
            expect(bytes(largeURL) == Data((largeText + "three\n").utf8), "large tab: the file's bytes are the other program's")
        })
        run(steps)
    }

    /// The document is saved, and its window says so.
    private static func showsSaved(_ tab: EditorWindowController, _ when: String) {
        expect(!tab.doc.isDirty && tab.window?.isDocumentEdited == false && tab.window?.title.hasSuffix(EditedIndicator.mark) == false,
               "\(when): clean, with no edited dot and no unsaved mark in the title",
               "dirty \(tab.doc.isDirty), dot \(tab.window?.isDocumentEdited ?? false), title \(tab.window?.title ?? "-")")
    }
}
