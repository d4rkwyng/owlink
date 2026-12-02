import AppKit
import CedricCore

/// CEDRIC_CHECK=explorer: the 0.6.4 explorer in the running app. Opens a
/// small project in the sidebar and drives it: Finder icons, row height,
/// an auto-folded chain growing as it is expanded and breaking when a
/// file lands in it on disk (FSEvents), the filter field typed into with
/// key events (and its latency), inline rename and its undo, a drag in
/// the tree through the real drop path (validateDrop / acceptDrop) with a
/// tab that has unsaved edits following the file, a drop from outside
/// (copied), drag out (the row's file URL), ⌘⌫ to the Trash and undo,
/// type-select, Quick Look, Open With, the session's expanded folders,
/// and typing in the editor afterwards. Screenshots go to
/// CEDRIC_CHECK_OUT.
@MainActor
extension DevChecks {
    static func explorerCheck(_ name: String, _ app: AppDelegate) -> Bool {
        guard name == "explorer" else { return false }
        runExplorerCheck(app)
        return true
    }

    private static func runExplorerCheck(_ app: AppDelegate) {
        let fm = FileManager.default
        let proj = dir.appendingPathComponent("explore", isDirectory: true)
        for f in ["src/main/java/App.java", "src/main/java/Util.java", "docs/guide.md", "docs/notes.md", "notes/todo.md",
                  "readme.md", "alpha.txt", "data.json", "target/keep.txt"] {
            _ = write("explore/\(f)", "\(f)\n")
        }
        let outsideDrop = write("outside-drop.txt", "dropped from Finder\n")
        let outside = app.open(write("outside.txt", "a single file\n"))
        sized(outside)
        var s: FolderSidebar { FolderSidebar.shared! }
        func node(_ rel: String) -> FolderNode? { FolderSidebar.shared?.shownRoot.descendant(rel) }
        func row(_ rel: String) -> Int { node(rel).map { s.outline.row(forItem: $0.compactHead) } ?? -1 }
        func label(_ r: Int) -> String? { (s.outline.view(atColumn: 0, row: r, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue }
        func rows() -> [String] { (0..<s.outline.numberOfRows).compactMap { (s.outline.item(atRow: $0) as? FolderNode)?.compactName } }
        func tab(_ u: URL) -> EditorWindowController? { app.tabs.first { $0.doc.fileURL?.standardizedFileURL == u.standardizedFileURL } }
        func keyTo(_ w: NSWindow?, _ ch: String, code: UInt16, mods: NSEvent.ModifierFlags = []) {
            guard let w, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch,
                                                 isARepeat: false, keyCode: code) else { return }
            w.sendEvent(e)
        }
        let guide = proj.appendingPathComponent("docs/guide.md")
        let movedGuide = proj.appendingPathComponent("target/guide.md")
        var filterTimes: [Double] = []
        var tabToFollow: EditorWindowController?

        let savedConfirm = UserDefaults.standard.object(forKey: FolderTrashPrompt.defaultsKey)
        var trashAsked: String? {
            get { TrashAnswerer.asked }
            set { TrashAnswerer.asked = newValue }
        }
        func stopAnswering() { TrashAnswerer.stop() }
        /// Answers the Move to Trash question when it comes up (it runs modal).
        func answerTrash(confirm: Bool, suppress: Bool) { TrashAnswerer.start(confirm: confirm, suppress: suppress) }
        func headerTitle(_ s: FolderSidebar, _ title: String) -> Bool {
            guard let actions = s.subviews.first(where: { $0.identifier?.rawValue == "folder-actions" }) as? NSPopUpButton else { return false }
            return actions.menu?.items.contains { $0.action == #selector(FolderSidebar.trashItem(_:)) && $0.title == title } == true
        }

        var steps: [Step] = [
            sync {
                expect(FolderSidebar.shared == nil, "a single file opens with no sidebar (hidden by default)")
                app.openFolder(proj)
            },
            waitFor("the folder is listed") { FolderSidebar.shared?.root.isLoaded == true && s.outline.numberOfRows >= 7 },
            waitFor("Finder icons arrive for the rows", 3) {
                (0..<s.outline.numberOfRows).allSatisfy { (s.outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.imageView?.image != nil }
            },
            sync {
                expect(s.isShown && s.superview != nil, "opening a folder shows the sidebar")
                expect(s.outline.rowHeight == 22, "Finder-like 22 pt rows", "\(s.outline.rowHeight)")
                let img = (s.outline.view(atColumn: 0, row: row("readme.md"), makeIfNecessary: true) as? NSTableCellView)?.imageView?.image
                expect(img != nil && img?.isTemplate == false, "a file row has a Finder icon, not an SF Symbol template")
                let folderImg = (s.outline.view(atColumn: 0, row: row("docs"), makeIfNecessary: true) as? NSTableCellView)?.imageView?.image
                expect(folderImg != nil && folderImg !== img, "a folder row has the folder icon")
                expect(rows() == ["docs", "notes", "src", "target", "alpha.txt", "data.json", "readme.md"], "Finder order", "\(rows())")
                expect(label(row("src")) == "src", "an unexpanded folder reads as itself", label(row("src")) ?? "-")
                s.outline.expandItem(node("src"))
            },
            waitFor("expanding src folds src/main/java into one row") { node("src")?.compactName == "src/main/java" && row("src/main/java/App.java") >= 0 },
            sync {
                expect(label(row("src")) == "src/main/java", "the row shows the chain", label(row("src")) ?? "-")
                expect(s.outline.level(forRow: row("src/main/java/App.java")) == 1, "the chain's files sit one level in")
                expect(Set(s.sessionState.expanded ?? []) == ["src", "src/main", "src/main/java"], "the session keeps the chain's folders",
                       "\(s.sessionState.expanded ?? [])")
            },
            snapshot("explorer-tree.png"),
            // 0.6.4: the filter box is hidden by default; Unfold / Fold on a folded row.
            sync {
                expect(s.filterField.isHidden, "the filter box is hidden by default")
                s.outline.selectRowIndexes([row("src")], byExtendingSelection: false)
                @MainActor func titles() -> [String] { s.contextMenuItems().map(\.title) }
                expect(titles().contains("Unfold") && !titles().contains("Fold"), "a folded row offers Unfold", "\(titles())")
                s.outline.selectRowIndexes([row("docs")], byExtendingSelection: false)
                expect(!titles().contains("Unfold") && !titles().contains("Fold"), "a plain row offers neither", "\(titles())")
                s.outline.selectRowIndexes([row("src")], byExtendingSelection: false)
                if let i = s.contextMenuItems().first(where: { $0.title == "Unfold" }) { s.unfoldRow(i) }
            },
            sync {
                expect(rows().contains("src") && rows().contains("main") && rows().contains("java"), "Unfold splits the chain into rows", "\(rows())")
                expect(s.outline.level(forRow: row("src/main/java")) == 2, "nested one level per folder")
                expect(rows().filter { $0.contains("/") }.isEmpty, "no other row is folded here", "\(rows())")
                if let i = s.contextMenuItems().first(where: { $0.title == "Fold" }) { s.foldRow(i) } else { expect(false, "an unfolded row offers Fold") }
            },
            sync {
                expect(label(row("src")) == "src/main/java", "Fold merges the chain back", label(row("src")) ?? "-")
            },
            // FSEvents: a file in src breaks the chain into src + main/java.
            sync { _ = write("explore/src/Package.swift", "// package\n") },
            waitFor("a new file in src breaks the chain (FSEvents)", 5) { label(row("src")) == "src" && row("src/main") >= 0 },
            sync {
                expect(label(row("src/main")) == "main/java", "the rest of the chain stays folded", label(row("src/main")) ?? "-")
                s.outline.expandItem(node("src/main"))
            },
            // Filter: typed into the field with key events.
            sync {
                // ⌘F with the EDITOR focused is the editor's Find; the filter box stays hidden.
                guard let t = app.currentTab else { expect(false, "an editor tab is current"); return }
                t.hideFindBar()
                s.window?.makeFirstResponder(t.textView)
                expect(s.window?.firstResponder === t.textView, "the editor has the focus")
                keyTo(s.window, "f", code: 3, mods: .command)
                // The non-stealing proof: the real key event, editor focused, left the filter box hidden.
                expect(s.filterField.isHidden, "⌘F with the editor focused does not show the explorer's filter box")
                let fromKey = !t.findBar.isHidden
                if fromKey {
                    expect(true, "the find bar opened from that same ⌘F key event")
                } else {
                    // A synthetic key may not reach the menu item (see FolderCheck): say so, then the action.
                    print("check: FALLBACK used: the synthetic ⌘F did not reach the Find… menu item; sending its action")
                    app.showFind(nil)
                    expect(!t.findBar.isHidden, "FALLBACK: Find…'s action opens the editor's find bar")
                    expect(s.filterField.isHidden, "FALLBACK: and the filter box is still hidden")
                }
                t.hideFindBar()
            },
            sync {
                // ⌘F with the tree focused shows and focuses the box.
                s.window?.makeFirstResponder(s.outline)
                keyTo(s.window, "f", code: 3, mods: .command)
                expect(!s.filterField.isHidden, "⌘F shows the filter box")
                expect(s.window?.firstResponder === s.filterField.currentEditor(), "⌘F focuses it")
                for ch in "util" { keyTo(s.window, String(ch), code: 0) }
            },
            waitFor("the filter shows the match", 5) { s.filterResult != nil && rows().contains("Util.java") && s.filterQuery != nil },
            sync {
                filterTimes.append(s.lastFilterMs)
                expect(s.filterQuery == "util", "the field took the typed keys", s.filterField.stringValue)
                expect(rows() == ["src", "main/java", "Util.java"] || rows() == ["src/main/java", "Util.java"],
                       "only the match and the folders above it", "\(rows())")
                expect(!rows().contains("App.java") && !rows().contains("readme.md"), "the rest is filtered out")
            },
            snapshot("explorer-filter.png"),
            sync {
                // Return in the field opens the first file shown.
                keyTo(s.window, "\r", code: 36)
            },
            waitFor("Return in the filter field opens the match") { tab(proj.appendingPathComponent("src/main/java/Util.java")) != nil },
            sync {
                s.focusFilter()
                s.filterField.stringValue = "zz-no-such"
                s.filterChanged(nil)
            },
            waitFor("no matches says so") { s.filterStatus.stringValue == "No matches" && !s.filterStatus.isHidden },
            sync {
                expect(!s.filterField.isHidden, "text keeps the box visible")
                keyTo(s.window, "\u{1b}", code: 53)
            },
            sync {
                expect(s.filterField.stringValue.isEmpty && s.filterField.isHidden, "Esc clears the text and hides the box")
                expect(s.window?.firstResponder === s.outline, "after Esc the folder outline is the first responder")
                s.toggleFilter(nil)
                expect(!s.filterField.isHidden, "the header button shows the box")
                s.toggleFilter(nil)
                expect(s.filterField.isHidden, "the header button hides it again")
                expect(s.filterResult == nil && rows().contains("readme.md"), "clearing the filter brings the tree back", "\(rows())")
                expect(node("src").map { s.outline.isItemExpanded($0) } == true, "with the folders that were open")
            },
            // Inline rename, then undo.
            { next in
                s.outline.selectRowIndexes([row("alpha.txt")], byExtendingSelection: false)
                s.window?.makeFirstResponder(s.outline)
                s.renameItem(nil)
                guard let editor = s.window?.firstResponder as? NSTextView else { expect(false, "rename opens an inline editor"); next(); return }
                expect(editor.selectedRange() == NSRange(location: 0, length: 5), "the extension is left unselected", "\(editor.selectedRange())")
                editor.insertText("beta", replacementRange: editor.selectedRange())
                keyTo(s.window, "\r", code: 36)
                next()
            },
            waitFor("renamed on disk and in the tree") { fm.fileExists(atPath: proj.appendingPathComponent("beta.txt").path) && row("beta.txt") >= 0 },
            sync {
                expect(!fm.fileExists(atPath: proj.appendingPathComponent("alpha.txt").path), "the old name is gone")
                s.window?.makeFirstResponder(s.outline)
                expect(s.fileUndo.canUndo && s.fileUndo.undoActionName == "Rename", "Undo Rename is offered", s.fileUndo.undoActionName)
                s.outline.undo(nil)
            },
            waitFor("undo puts the old name back") { fm.fileExists(atPath: proj.appendingPathComponent("alpha.txt").path) && row("alpha.txt") >= 0 },
            // A tab with unsaved edits follows its file when it is dragged.
            sync { s.outline.expandItem(node("docs")) },
            waitFor("docs is listed") { node("docs/guide.md") != nil },
            sync {
                guard let g = node("docs/guide.md") else { expect(false, "docs/guide.md in the tree"); return }
                s.onOpen?(g)
            },
            waitFor("guide.md opens") { tab(guide) != nil },
            sync {
                guard let t = tab(guide), let w = t.window else { return }
                tabToFollow = t
                w.makeFirstResponder(t.textView)
                t.textView.setSelectedRange(NSRange(location: 0, length: 0))
                TypingCheck.type(w, "UNSAVED ")
                expect(t.doc.isDirty && t.text.hasPrefix("UNSAVED "), "typed edits are unsaved", t.text)
            },
            sync {
                // The real drop path: validateDrop retargets a file row to its
                // folder, acceptDrop moves.
                s.outline.expandItem(node("target"))
                guard node("target") != nil else { expect(false, "target in the tree"); return }
                let info = ExplorerFakeDrag(urls: [guide], source: s.outline, mask: [.move, .copy])
                let targetRow = node("target")!
                let op = s.outlineView(s.outline, validateDrop: info, proposedItem: targetRow, proposedChildIndex: -1)
                expect(op == .move, "a drag inside the tree moves", "\(op.rawValue)")
                let refusedOp = s.outlineView(s.outline, validateDrop: ExplorerFakeDrag(urls: [proj.appendingPathComponent("docs")], source: s.outline, mask: [.move]),
                                              proposedItem: node("docs/notes.md"), proposedChildIndex: -1)
                expect(refusedOp == [], "a folder can't go into itself (dropped on a file inside it)")
                expect(s.outlineView(s.outline, acceptDrop: info, item: targetRow, childIndex: -1), "the drop is taken")
            },
            waitFor("the file moved on disk and in the tree") { fm.fileExists(atPath: movedGuide.path) && row("target/guide.md") >= 0 },
            sync {
                guard let t = tabToFollow else { expect(false, "the tab is still there"); return }
                expect(!fm.fileExists(atPath: guide.path), "nothing left at the old path")
                expect(t.doc.fileURL?.standardizedFileURL == movedGuide.standardizedFileURL, "the open tab follows the moved file",
                       t.doc.fileURL?.path ?? "-")
                expect(t.doc.isDirty && t.text.hasPrefix("UNSAVED "), "its unsaved edits are kept", t.text)
                expect(t.window?.title.contains("guide.md") == true, "its title still names the file", t.window?.title ?? "-")
                expect(app.tabs.contains { $0 === t }, "no tab closed or reopened")
                expect(row("target/guide.md") >= 0 && s.selectedNode?.url.lastPathComponent == "guide.md", "the moved row is selected")
            },
            snapshot("explorer-moved.png"),
            sync {
                guard let t = tabToFollow else { return }
                expect(t.save(), "⌘S saves the moved tab")
            },
            waitFor("its edits are written to the new path") {
                (try? String(contentsOf: movedGuide, encoding: .utf8))?.hasPrefix("UNSAVED docs/guide.md") == true
            },
            sync {
                expect(!fm.fileExists(atPath: guide.path), "and nothing is written at the old path")
                s.window?.makeFirstResponder(s.outline)
                expect(s.fileUndo.undoActionName == "Move", "Undo Move is offered", s.fileUndo.undoActionName)
                s.outline.undo(nil)
            },
            waitFor("undo moves it back, the tab following") {
                fm.fileExists(atPath: guide.path) && tabToFollow?.doc.fileURL?.standardizedFileURL == guide.standardizedFileURL
            },
            // From outside the app: copied, the original left alone.
            sync {
                let info = ExplorerFakeDrag(urls: [outsideDrop], source: nil, mask: [.copy, .move, .generic])
                let op = s.outlineView(s.outline, validateDrop: info, proposedItem: node("target"), proposedChildIndex: -1)
                expect(op == .copy, "a drop from Finder copies", "\(op.rawValue)")
                _ = s.outlineView(s.outline, acceptDrop: info, item: node("target"), childIndex: -1)
            },
            waitFor("the dropped file is copied in") { fm.fileExists(atPath: proj.appendingPathComponent("target/outside-drop.txt").path) },
            sync {
                expect(fm.fileExists(atPath: outsideDrop.path), "the original stays where it was")
                let w = node("readme.md").flatMap { s.outlineView(s.outline, pasteboardWriterForItem: $0) } as? NSURL
                expect((w as URL?)?.lastPathComponent == "readme.md" && (w as URL?)?.isFileURL == true, "a dragged row carries its file URL")
            },
            // Move to Trash asks first (Derek, 0.6.4), VS Code style.
            // Several rows: the count; Cancel trashes nothing.
            sync {
                Settings.shared.confirmMoveToTrash = true
                s.updateHeaderMenu()
                expect(headerTitle(s, "Move to Trash…") , "the menu item has its ellipsis while it asks first")
                s.outline.selectRowIndexes([row("data.json"), row("readme.md")], byExtendingSelection: false)
                s.window?.makeFirstResponder(s.outline)
                answerTrash(confirm: false, suppress: false)
                keyTo(s.window, "\u{8}", code: 51, mods: .command)
                expect(trashAsked == "Move 2 items to the Trash?", "two rows: the question gives the count", trashAsked ?? "no prompt")
            },
            sync {
                let both = fm.fileExists(atPath: proj.appendingPathComponent("data.json").path)
                    && fm.fileExists(atPath: proj.appendingPathComponent("readme.md").path)
                expect(both && row("data.json") >= 0 && s.fileUndo.undoActionName != "Move to Trash", "Cancel moves nothing to the Trash")
                expect(Settings.shared.confirmMoveToTrash, "Cancel leaves the setting on")
            },
            // One row, "Don't ask again" checked, Move to Trash.
            sync {
                s.outline.selectRowIndexes([row("data.json")], byExtendingSelection: false)
                s.window?.makeFirstResponder(s.outline)
                answerTrash(confirm: true, suppress: true)
                keyTo(s.window, "\u{8}", code: 51, mods: .command)
                expect(trashAsked == "Move “data.json” to the Trash?", "one row: the question names it", trashAsked ?? "no prompt")
            },
            waitFor("⌘⌫ moves it to the Trash") { !fm.fileExists(atPath: proj.appendingPathComponent("data.json").path) && row("data.json") < 0 },
            sync {
                expect(!Settings.shared.confirmMoveToTrash, "Don't ask again turns the setting off")
                s.updateHeaderMenu()
                expect(headerTitle(s, "Move to Trash"), "then the menu item has no ellipsis")
                expect(s.fileUndo.undoActionName == "Move to Trash", "Undo Move to Trash is offered", s.fileUndo.undoActionName)
                s.outline.undo(nil)
            },
            waitFor("undo puts it back") { fm.fileExists(atPath: proj.appendingPathComponent("data.json").path) && row("data.json") >= 0 },
            // Asked never again: ⌘⌫ goes straight to the Trash, undo still works.
            sync {
                trashAsked = nil
                s.outline.selectRowIndexes([row("data.json")], byExtendingSelection: false)
                s.window?.makeFirstResponder(s.outline)
                answerTrash(confirm: false, suppress: false)   // would cancel, if it asked
                keyTo(s.window, "\u{8}", code: 51, mods: .command)
                expect(trashAsked == nil, "with Don't ask again, no prompt", trashAsked ?? "")
            },
            waitFor("then ⌘⌫ trashes at once") { !fm.fileExists(atPath: proj.appendingPathComponent("data.json").path) && row("data.json") < 0 },
            sync {
                stopAnswering()
                s.outline.undo(nil)
            },
            waitFor("and undo still puts it back") { fm.fileExists(atPath: proj.appendingPathComponent("data.json").path) && row("data.json") >= 0 },
            // 0.6.5: a file open in a tab, trashed from the tree and put back with
            // ⌘Z: the tab is clean again (its bytes are the file's), never left
            // with the unsaved dot. An edited buffer stays unsaved.
            sync {
                _ = write("explore/undo-clean.txt", "clean on disk\n")
                _ = write("explore/undo-edited.txt", "edited on disk\n")
            },
            waitFor("the two undo files are listed") { row("undo-clean.txt") >= 0 && row("undo-edited.txt") >= 0 },
            sync {
                let cleanURL = proj.appendingPathComponent("undo-clean.txt"), editedURL = proj.appendingPathComponent("undo-edited.txt")
                guard let clean = app.open(cleanURL), let edited = app.open(editedURL) else { expect(false, "undo fixtures open"); return }
                edited.textView.insertText("typed ", replacementRange: NSRange(location: 0, length: 0))
                expect(!clean.doc.isDirty && edited.doc.isDirty, "before: one clean tab, one with an edit")
                s.outline.selectRowIndexes(IndexSet([row("undo-clean.txt"), row("undo-edited.txt")]), byExtendingSelection: false)
                s.window?.makeFirstResponder(s.outline)
                keyTo(s.window, "\u{8}", code: 51, mods: .command)
            },
            waitFor("both files are trashed, the tabs show the deleted bar") {
                !fm.fileExists(atPath: proj.appendingPathComponent("undo-clean.txt").path) && row("undo-clean.txt") < 0
                    && tab(proj.appendingPathComponent("undo-clean.txt"))?.doc.missingOnDisk == true
            },
            sync {
                s.outline.undo(nil)
            },
            waitFor("⌘Z puts both back") {
                fm.fileExists(atPath: proj.appendingPathComponent("undo-clean.txt").path) && row("undo-clean.txt") >= 0
                    && tab(proj.appendingPathComponent("undo-clean.txt"))?.doc.missingOnDisk == false
            },
            sync {
                let c = tab(proj.appendingPathComponent("undo-clean.txt")), e = tab(proj.appendingPathComponent("undo-edited.txt"))
                expect(c?.doc.isDirty == false && c?.window?.title == "undo-clean.txt" && c?.diskBar?.isHidden != false,
                       "undo: the restored file's tab is clean, no dot, no bar", "dirty \(String(describing: c?.doc.isDirty)) title \(c?.window?.title ?? "-")")
                expect(c?.text == "clean on disk\n", "…and its text is the file's", c?.text.debugDescription ?? "-")
                expect(e?.doc.isDirty == true && e?.text == "typed edited on disk\n", "undo: the tab with a real edit stays unsaved", e?.text.debugDescription ?? "-")
                c?.window?.close(); e?.doc.markSaved(); e?.window?.close()
            },
            // A file that goes missing and returns with other bytes takes the
            // changed-on-disk path: a clean tab reloads, an edited one gets the bar.
            sync {
                let u1 = write("explore/back-clean.txt", "one\n"), u2 = write("explore/back-edit.txt", "two\n")
                guard let t1 = app.open(u1), let t2 = app.open(u2) else { expect(false, "changed-back fixtures open"); return }
                t2.textView.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
                let away = dir.appendingPathComponent("away", isDirectory: true)
                try? fm.createDirectory(at: away, withIntermediateDirectories: true)
                for u in [u1, u2] { try? fm.moveItem(at: u, to: away.appendingPathComponent(u.lastPathComponent)) }
                t1.reloadIfChangedOnDisk(); t2.reloadIfChangedOnDisk()
                expect(t1.doc.missingOnDisk && t2.doc.missingOnDisk && t1.doc.isDirty, "changed-back: both tabs show the missing bar")
                _ = write("explore/back-clean.txt", "one, rewritten elsewhere\n")
                _ = write("explore/back-edit.txt", "two, rewritten elsewhere\n")
                t1.reloadIfChangedOnDisk(); t2.reloadIfChangedOnDisk()
                expect(t1.text == "one, rewritten elsewhere\n" && !t1.doc.isDirty && !t1.doc.missingOnDisk,
                       "changed-back: the clean tab reloads the new bytes, clean", t1.text.debugDescription)
                expect(t2.text == "mine two\n" && t2.doc.isDirty && t2.doc.changedOnDisk && t2.diskBar?.isHidden == false,
                       "changed-back: the edited tab keeps its text, unsaved, with the Changed on disk bar", t2.text.debugDescription)
                t1.window?.close(); t2.doc.markSaved(); t2.window?.close()
            },
            sync {
                // Settings › General turns the question back on.
                Settings.shared.confirmMoveToTrash = true
                s.updateHeaderMenu()
                expect(headerTitle(s, "Move to Trash…"), "turned back on, the ellipsis returns")
            },
            // Type-select.
            sync {
                s.outline.deselectAll(nil)
                s.window?.makeFirstResponder(s.outline)
                keyTo(s.window, "r", code: 15)
                keyTo(s.window, "e", code: 14)
            },
            waitFor("type-select selects readme.md") { s.selectedNode?.name == "readme.md" },
            // Open With and Quick Look.
            sync {
                let m = s.openWithMenu(for: proj.appendingPathComponent("readme.md"))
                expect(m.items.contains { $0.action != nil && $0.target != nil }, "Open With lists apps", "\(m.items.map(\.title))")
                s.toggleQuickLook()
            },
            waitFor("Space shows Quick Look", 5) { quickLookPanel()?.isVisible == true },
            { next in
                if let p = quickLookPanel() {
                    DevHooks.write(window: p, to: out.appendingPathComponent("explorer-quicklook.png").path) {
                        print("check: snapshot \(out.appendingPathComponent("explorer-quicklook.png").path)")
                        next()
                    }
                } else { next() }
            },
            sync { s.toggleQuickLook() },
            waitFor("Space again closes it") { quickLookPanel()?.isVisible != true },
            // QA 2026-12-01 (B2, 0.6.3): the sidebar went blank after
            // switching from an image tab to a text tab. Open an image from
            // the tree, switch to a text tab: the tree is docked there and drawn.
            sync {
                let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
                if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: proj.appendingPathComponent("picture.png"))
                }
                s.refresh(nil)
            },
            waitFor("picture.png is listed") { row("picture.png") >= 0 },
            sync { if let p = node("picture.png") { s.onOpen?(p) } },
            waitFor("the image opens in a viewer tab", 5) { app.viewerTab(for: proj.appendingPathComponent("picture.png")) != nil },
            waitFor("the tree docks beside the image") {
                app.viewerTab(for: proj.appendingPathComponent("picture.png"))?.sidebarHost?.split === s.superview
            },
            sync {
                guard let t = tab(guide) ?? outside, let w = t.window else { expect(false, "a text tab to switch to"); return }
                w.makeKeyAndOrderFront(nil)
                app.folderSidebarFollow(t)
            },
            waitFor("after the switch the tree is docked in the text tab") {
                guard let t = tab(guide) ?? outside else { return false }
                return s.superview === t.split && s.window === t.window
            },
            { next in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    MainActor.assumeIsolated {
                        expect(s.isShown && s.frame.width > 100 && s.outline.numberOfRows > 0 && s.scroll.frame.height > 100,
                               "the tree keeps its size and rows after the image tab",
                               "\(s.frame) rows=\(s.outline.numberOfRows) split=\((s.superview as? NSSplitView).map { "\($0.bounds) collapsed=\($0.isSubviewCollapsed(s)) panes=\($0.arrangedSubviews.map(\.frame)) visible=\(s.window?.isVisible ?? false)" } ?? "none")")
                        if let w = s.window, let root = w.contentView?.superview ?? w.contentView {
                            w.displayIfNeeded()
                            let rows = (0..<min(4, s.outline.numberOfRows)).map { s.outline.convert(s.outline.rect(ofRow: $0), to: root) }
                            var bg = NSColor.windowBackgroundColor
                            s.effectiveAppearance.performAsCurrentDrawingAppearance { bg = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? bg }
                            if let rep = DevHooks.render(root, root.bounds) {
                                let ink = RenderDump.inkCount(rep, rows, root: root, bg: bg)
                                expect(ink >= 30, "the tree is drawn after switching from an image tab (QA B2)", "ink=\(ink)")
                            } else { expect(false, "render the window") }
                        }
                        next()
                    }
                }
            },
            snapshot("explorer-after-image-tab.png"),
            // The editor still takes typing.
            sync {
                guard let t = tab(guide) ?? outside, let w = t.window else { expect(false, "a text tab"); return }
                w.makeKeyAndOrderFront(nil)
                w.makeFirstResponder(t.textView)
                t.textView.setSelectedRange(NSRange(location: (t.text as NSString).length, length: 0))
                TypingCheck.type(w, "typed after the explorer")
                expect(t.text.hasSuffix("typed after the explorer"), "typing in the editor still works", String(t.text.suffix(40)))
            },
            snapshot("explorer-typing.png"),
            // View › Hide Folder Sidebar: hidden, the stream stopped.
            sync {
                app.toggleFolderSidebarMenu(nil)
                expect(!s.isShown && !s.isWatching, "the View menu toggle hides it")
                app.toggleFolderSidebarMenu(nil)
                expect(s.isShown, "and shows it again")
                print(String(format: "explorer: metric filter_keystroke_ms=%.1f", filterTimes.first ?? -1))
                for t in app.tabs { t.doc.markSaved() }
                stopAnswering()
                UserDefaults.standard.set(savedConfirm, forKey: FolderTrashPrompt.defaultsKey)
            },
        ]
        steps.append(sync { _ = outside })
        run(steps, gap: 0.2)
    }

    static func quickLookPanel() -> NSPanel? {
        guard let c = NSClassFromString("QLPreviewPanel") as AnyObject?,
              c.perform(NSSelectorFromString("sharedPreviewPanelExists")) != nil else { return nil }
        return c.perform(NSSelectorFromString("sharedPreviewPanel"))?.takeUnretainedValue() as? NSPanel
    }
}

/// A drag as NSOutlineView hands it to its data source: file URLs on a
/// pasteboard of its own, a source (the tree itself, or nil from another
/// app) and the operations the source allows.
@MainActor
final class ExplorerFakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("cedric-explorer-check-\(UUID().uuidString)"))
    let source: Any?
    let mask: NSDragOperation

    init(urls: [URL], source: Any?, mask: NSDragOperation) {
        self.source = source
        self.mask = mask
        super.init()
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { mask }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination: Bool = false
    var numberOfValidItemsForDrop: Int = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

/// Answers the folder sidebar's Move to Trash question for the explorer
/// check: a timer that runs in the modal panel's run loop mode too.
@MainActor
enum TrashAnswerer {
    static var asked: String?
    static var confirm = false
    static var suppress = false
    static var timer: Timer?

    static func start(confirm c: Bool, suppress s: Bool) {
        stop()
        asked = nil
        confirm = c
        suppress = s
        let t = Timer(timeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        RunLoop.main.add(t, forMode: .modalPanel)
        RunLoop.main.add(t, forMode: .default)
        timer = t
    }

    static func stop() { timer?.invalidate(); timer = nil }

    static func tick() {
        guard let a = FolderSidebar.presentedTrashAlert, NSApp.modalWindow === a.window else { return }
        asked = a.messageText
        if suppress { a.suppressionButton?.state = .on }
        stop()
        NSApp.stopModal(withCode: confirm ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }
}
