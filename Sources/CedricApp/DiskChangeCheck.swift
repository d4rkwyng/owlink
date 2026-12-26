import AppKit
import CedricCore

/// CEDRIC_CHECK=diskconflict (Scripts/tools-check.sh): another process
/// rewrites an open file, then ⌘S. The save must ask (Keep What’s in
/// This Tab / Reload from Disk / Compare) instead of overwriting, in words
/// that never blame "another app" (DiskConflict); a window becoming key
/// shows the "Changed on disk" bar for a tab with unsaved edits, owl off;
/// a deleted file shows the "deleted" bar and keeps its text unsaved.
@MainActor
extension DevChecks {
    /// Rewrites `url` from another process (as another app would).
    static func rewriteElsewhere(_ url: URL, _ text: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "printf '%s' \"$1\" > \"$2\"", "sh", text, url.path]
        try? p.run()
        p.waitUntilExit()
    }

    static func sheetButton(_ tab: EditorWindowController, _ title: String) -> NSButton? { button(in: tab.window?.attachedSheet, title) }

    private static func button(in window: NSWindow?, _ title: String) -> NSButton? {
        func find(_ v: NSView) -> NSButton? {
            if let b = v as? NSButton, b.title == title { return b }
            for s in v.subviews { if let b = find(s) { return b } }
            return nil
        }
        return window?.contentView.flatMap(find)
    }

    private static func shell(_ script: String, _ url: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", url.path]
        try? p.run()
        p.waitUntilExit()
    }

    /// CEDRIC_CHECK=bigsave (Scripts/tools-check.sh; needs session saving
    /// on, run like closefail): the close dialog's Save on a file of 5 MB
    /// whose bytes must be compared, ⌘W while Keep Mine reads it, and ⌘Q
    /// while ⌘S checks it.
    static func bigSave(_ app: AppDelegate) {
        let body = String(repeating: "0123456789abcde\n", count: 5 << 16)
        let url = write("big-close.txt", body), undoneURL = write("undone.txt", "undone\n")
        var undone: EditorWindowController!
        func disk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "-" }
        var tab: EditorWindowController!
        func openAndType(_ s: String) {
            tab = app.open(url)
            sized(tab)
            focus(tab)
            tab.textView.setSelectedRange(NSRange(location: 0, length: 0))
            type(s)
        }
        func isOpen() -> Bool { app.tabs.contains { $0 === tab } }
        func touch(_ v: String) { shell("xattr -w org.owlink.check \(v) \"$1\"", url) }
        run([
            sync {
                expect(DevEnvironment.values["CEDRIC_NO_SESSION_SAVE"] != "1", "session saving is on for this check")
                // Another tab, so that closing this one isn't closing the last.
                _ = app.open(write("other.txt", "other\n"))
                undone = app.open(undoneURL)
                focus(undone)
                undone.textView.setSelectedRange(NSRange(location: 0, length: 0))
                type("x")
            },
            // Deleted, the edit undone: the only copy, so a close that can't keep it asks.
            sync {
                try? FileManager.default.removeItem(at: undoneURL)
                undone.reloadIfChangedOnDisk()
                undone.textView.undoManager?.undo()
                expect(undone.text == "undone\n" && undone.doc.isDirty, "deleted, then undone: unsaved", undone.text)
                app.store.checkFailWrites = true
                var asked = false
                let answer = Timer(timeInterval: 0.5, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        guard NSApp.modalWindow != nil else { return }
                        guard let cancel = button(in: NSApp.modalWindow, "Cancel") else { NSApp.abortModal(); return }
                        asked = true
                        cancel.performClick(nil)
                    }
                }
                RunLoop.main.add(answer, forMode: .common)
                undone.window?.performClose(nil)
                answer.invalidate()
                app.store.checkFailWrites = false
                expect(asked && app.tabs.contains { $0 === undone }, "deleted, then undone: the close asks, and Cancel keeps the tab")
                if asked { expect(undone.save() && !undone.doc.isDirty, "deleted, then undone: ⌘S writes the file again") }
            },
            sync {
                openAndType("a")
                // Its text can't be kept for Reopen Closed Tab: the close asks.
                app.store.checkFailWrites = true
                touch("1")
                var pressed = false
                let answer = Timer(timeInterval: 0.5, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        guard let save = button(in: NSApp.modalWindow, "Save") else { NSApp.abortModal(); return }
                        pressed = true
                        save.performClick(nil)
                    }
                }
                RunLoop.main.add(answer, forMode: .common)
                tab.window?.performClose(nil)
                expect(pressed, "the close asks, and Save is pressed")
                // The check can end while the dialog closes.
                expect(isOpen() ? tab.offMainCheck != nil : disk() == "a" + body,
                       "the tab stays while its file is checked off the main thread, or is saved already", "open \(isOpen())")
            },
            waitFor("the close dialog's Save: closed once saved") { !isOpen() },
            sync {
                app.store.checkFailWrites = false
                expect(disk() == "a" + body, "…and the file has the text", String(disk().prefix(20)))
                openAndType("b")
                tab.keepMineOverDisk()
                expect(tab.offMainCheck != nil, "Keep Mine reads the file off the main thread")
                tab.window?.performClose(nil)
                expect(!isOpen(), "⌘W meanwhile closes the tab as usual")
                expect(app.store.readBuffer(tab.doc.id) == "ba" + body, "…its text kept for Reopen Closed Tab")
            },
            sync {
                expect(disk() == "a" + body, "…and the file untouched", String(disk().prefix(20)))
                openAndType("c")
                touch("2")
                expect(!tab.save() && tab.offMainCheck != nil, "⌘S is checking")
                expect(app.applicationShouldTerminate(NSApp) == .terminateNow, "⌘Q meanwhile quits")
                expect(app.store.readBuffer(tab.doc.id) == "ca" + body, "…with the unsaved text in the session")
            },
            waitFor("the check has ended") { tab.offMainCheck == nil },
            sync { expect(disk() == "a" + body && tab.doc.isDirty, "…and the file untouched by the quit", String(disk().prefix(20))) },
        ])
    }

    static func diskConflict(_ app: AppDelegate) {
        let url = write("conflict.txt", "mine\n")
        let tab = app.open(url)!
        sized(tab)
        func disk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "-" }
        let compares = app.compareWindows.count
        var realStore: SafetyCopyStore?
        var firstSheet: NSWindow?
        /// The kept versions of this file, newest first.
        func keptTexts() -> [String] {
            let store = OverwrittenVersions.store
            return store.copies(forDocumentPath: SafetyCopyStore.overwrittenPath(url)).map { store.data(for: $0).map { String(decoding: $0, as: UTF8.self) } ?? "-" }
        }
        // Built in parts, not one `[...] + f() + g() + ...` expression:
        // Swift 6.1's type checker (CI, macOS 15) times out on those.
        var steps: [(@escaping () -> Void) -> Void] = [
            sync {
                expect(tab.owl == nil, "the owl is off")
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: 4, length: 0))
                type(" one")
                rewriteElsewhere(url, "theirs\n")
                key("s", [.command])
            },
            sync {
                expect(disk() == "theirs\n", "⌘S didn't overwrite the other app's change", disk())
                expect(tab.window?.attachedSheet != nil, "⌘S asks instead")
                expect(sheetButton(tab, "Keep What’s in This Tab") != nil && sheetButton(tab, "Reload from Disk") != nil
                       && sheetButton(tab, "Compare") != nil, "with Keep What’s in This Tab, Reload from Disk and Compare")
                let texts = sheetTexts(tab)
                expect(texts.first == "“conflict.txt” changed on disk.", "the sheet says the file changed on disk", texts.joined(separator: " | "))
                expect(texts.dropFirst().first?.hasPrefix("The file on disk changed since you opened it.") == true,
                       "…since you opened it", texts.joined(separator: " | "))
                expect(!texts.joined().contains("another app") && !texts.joined().contains("Theirs"),
                       "…without “another app” or “Theirs”", texts.joined(separator: " | "))
                expect(sheetButton(tab, "Keep What’s in This Tab")?.hasDestructiveAction == true
                       && sheetButton(tab, "Keep What’s in This Tab")?.keyEquivalent != "\r",
                       "…Keep is destructive and Return doesn't press it", sheetButton(tab, "Keep What’s in This Tab")?.keyEquivalent ?? "-")
                expect(sheetButton(tab, "Cancel")?.keyEquivalent == "\u{1b}", "…Esc cancels")
                sheetButton(tab, "Compare")?.performClick(nil)
                // Compare reads and diffs off the main thread now (astra-616):
                // nothing opens before this turn ends.
                expect(app.compareWindows.count == compares, "astra-616: Compare with Disk doesn't open within the click (read and diff off the main thread)")
            },
            waitFor("the compare view", 5) { app.compareWindows.count == compares + 1 },
            sync {
                expect(app.compareWindows.count == compares + 1, "Compare opens the compare view")
                expect(disk() == "theirs\n" && tab.doc.isDirty, "and saves nothing")
                app.compareWindows.last?.window?.performClose(nil)
                focus(tab)
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet != nil, "⌘S again still asks")
                sheetButton(tab, "Reload from Disk")?.performClick(nil)
            },
            sync {
                expect(tab.text == "theirs\n" && !tab.doc.isDirty, "Reload from Disk takes the file's text", tab.text)
                tab.textView.undoManager?.undo()
                expect(tab.text == "mine one\n", "Undo brings mine back", tab.text)
                rewriteElsewhere(url, "theirs again\n")
                focus(tab)
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet != nil, "a second change asks again")
                // Saved once more while the sheet is up: Keep was about the version before.
                rewriteElsewhere(url, "theirs a third time\n")
                firstSheet = tab.window?.attachedSheet
                sheetButton(tab, "Keep What’s in This Tab")?.performClick(nil)
            },
            waitFor("Keep asks again about a version saved while the sheet was up", 3) { tab.window?.attachedSheet != nil && tab.window?.attachedSheet !== firstSheet },
            sync {
                expect(disk() == "theirs a third time\n" && keptTexts().isEmpty, "…with that version still in the file", disk())
                sheetButton(tab, "Keep What’s in This Tab")?.performClick(nil)
            },
            sync {
                expect(disk() == "mine one\n" && !tab.doc.isDirty, "Keep What’s in This Tab writes this tab's text", disk())
                expect(keptTexts() == ["theirs a third time\n"], "…and keeps a copy of the version it replaced", "\(keptTexts())")
                expect(tab.noticeBar?.isHidden == false && tab.noticeBar?.label.stringValue.contains("kept for 30 days") == true,
                       "…and says so", tab.noticeBar?.label.stringValue ?? "no notice")
                tab.noticeBar?.button("Open Copy")?.performClick(nil)
            },
            waitFor("Open Copy opens a tab", 5) { app.tabs.last !== tab && app.tabs.last?.text == "theirs a third time\n" },
            sync {
                let opened = app.tabs.last
                expect(opened?.doc.fileURL == nil && opened?.doc.isDirty == true, "the copy opens as an unsaved untitled tab", opened?.doc.displayName ?? "-")
                expect(disk() == "mine one\n", "and the file is left alone", disk())
                if let opened, opened !== tab { opened.window?.performClose(nil) }
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: 8, length: 0))
                type(" two")
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet == nil && disk() == "mine one two\n", "an ordinary ⌘S doesn't ask", disk())
                type(" three")
                rewriteElsewhere(url, "changed while away\n")
                tab.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: tab.window))
            },
            sync {
                expect(tab.diskBar?.isHidden == false, "becoming key shows the Changed on disk bar (owl off)",
                       tab.diskBar?.label.stringValue ?? "no bar")
                expect(tab.text == "mine one two three\n" && tab.doc.isDirty, "and keeps the unsaved edits", tab.text)
            },
            snapshot("disk-changed-bar.png"),
            sync {
                tab.diskBar?.button("Keep Mine")?.performClick(nil)
                expect(tab.diskBar?.isHidden == true, "Keep Mine hides the bar")
                expect(keptTexts().first == "changed while away\n" && keptTexts().count == 2, "…and keeps a copy of the other version", "\(keptTexts())")
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet == nil && disk() == "mine one two three\n", "then ⌘S saves without asking", disk())
                // No copy can be made (a file where the folder goes): asked before anything is replaced.
                let blocked = url.deletingLastPathComponent().appendingPathComponent("no-copies-here")
                try? Data().write(to: blocked)
                realStore = OverwrittenVersions.store
                OverwrittenVersions.store = SafetyCopyStore(directory: blocked)
                rewriteElsewhere(url, "no copy of this\n")
                focus(tab)
                type("!")
                key("s", [.command])
            },
            sync { sheetButton(tab, "Keep What’s in This Tab")?.performClick(nil) },
            waitFor("the question about the copy", 3) { sheetButton(tab, "Replace Without a Copy") != nil },
            sync {
                expect(sheetButton(tab, "Replace Without a Copy") != nil && disk() == "no copy of this\n", "no copy possible: Keep asks before it replaces the file", disk())
                sheetButton(tab, "Cancel")?.performClick(nil)
            },
            sync {
                expect(disk() == "no copy of this\n" && tab.doc.isDirty, "Cancel leaves the file and the unsaved text", disk())
                key("s", [.command])
            },
            sync { sheetButton(tab, "Keep What’s in This Tab")?.performClick(nil) },
            waitFor("the question about the copy again", 3) { sheetButton(tab, "Replace Without a Copy") != nil },
            sync { sheetButton(tab, "Replace Without a Copy")?.performClick(nil) },
            sync {
                expect(disk() == tab.text && !tab.doc.isDirty, "Replace Without a Copy saves", disk())
                if let realStore { OverwrittenVersions.store = realStore }
                rewriteElsewhere(url, "clean reload\n")
                tab.reloadIfChangedOnDisk()
                expect(tab.text == "clean reload\n" && tab.diskBar?.isHidden != false, "a tab without edits just reloads", tab.text)
                try? FileManager.default.removeItem(at: url)
                tab.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: tab.window))
            },
            sync {
                expect(tab.diskBar?.isHidden == false && tab.diskBar?.label.stringValue.contains("was deleted or moved") == true,
                       "a deleted file shows the deleted bar", tab.diskBar?.label.stringValue ?? "no bar")
                expect(tab.text == "clean reload\n" && tab.doc.isDirty && tab.doc.missingOnDisk,
                       "and keeps the text, now unsaved", tab.text)
                tab.diskBar?.button("Save")?.performClick(nil)
            },
            sync {
                expect(disk() == "clean reload\n" && !tab.doc.isDirty && !tab.doc.missingOnDisk && tab.diskBar?.isHidden == true,
                       "Save writes it back where it was", disk())
            },
        ]
        steps += conflictWordingSteps(app)
        steps += ownFailedSaveSteps(app)
        steps += reloadEndingSteps(app)
        steps += linkSteps(app)
        steps += restoredDateSteps(app)
        steps += bigFileSteps(app)
        steps += unresolvedSaveSteps(app)
        run(steps)
    }

    /// pat-01: another process writes the open file in place, keeps its
    /// size and puts its date back (`touch -r`): ⌘S asks. A chmod and
    /// an extended attribute (as a Finder tag is), which move the same
    /// change time, don't make it ask.
    private static func restoredDateSteps(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let url = write("restored-date.txt", "mine\n")
        func disk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "-" }
        func shell(_ script: String) { self.shell(script, url) }
        var tab: EditorWindowController!
        return [
            sync {
                tab = app.open(url)
                sized(tab)
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: 4, length: 0))
                type(" one")
                shell("chmod 600 \"$1\" && xattr -w org.owlink.check v \"$1\"")
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet == nil && disk() == "mine one\n", "⌘S after a chmod and an attribute doesn't ask", disk())
                type(" two")
                let before = DiskStamp.of(url)
                shell("cp -p \"$1\" \"$1.ref\" && printf 'MINE ONE\\n' > \"$1\" && touch -r \"$1.ref\" \"$1\" && rm \"$1.ref\"")
                expect(!DiskStamp.changed(known: before, current: DiskStamp.of(url)) && disk() == "MINE ONE\n", "an edit in place with the date, size and inode kept", disk())
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet != nil && disk() == "MINE ONE\n", "⌘S after it asks and doesn't write over it", disk())
                sheetButton(tab, "Keep What’s in This Tab")?.performClick(nil)
            },
            sync {
                expect(disk() == "mine one two\n" && !tab.doc.isDirty, "Keep What’s in This Tab then writes this tab's text", disk())
            },
        ]
    }

    /// A file of 5 MB whose bytes must be compared: ⌘S, the sheet, Keep
    /// and Keep Mine return at once (`offMainCheck`) and finish when the
    /// file has been read; an edit made meanwhile is saved too, and ⌘W
    /// meanwhile closes the tab once it is saved.
    private static func bigFileSteps(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let body = String(repeating: "0123456789abcde\n", count: 5 << 16)
        let url = write("big-check.txt", body)
        func disk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "-" }
        func shell(_ script: String) { self.shell(script, url) }
        /// The first byte, in place, with the date put back.
        func edit(_ c: String) {
            shell("touch -r \"$1\" \"$1.ref\" && printf '\(c)' | dd of=\"$1\" bs=1 conv=notrunc 2>/dev/null && touch -r \"$1.ref\" \"$1\" && rm \"$1.ref\"")
        }
        let smallURL = write("small-check.txt", "small\n")
        var tab: EditorWindowController!, small: EditorWindowController!
        func idle() -> Bool { tab.offMainCheck == nil }
        return [
            sync {
                tab = app.open(url)
                sized(tab)
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: 0, length: 0))
                type("a")
                shell("xattr -w org.owlink.check v \"$1\"")
                expect(!tab.save() && !idle(), "big file: ⌘S after an attribute compares the bytes off the main thread")
                type("b")
            },
            waitFor("big file: the check is done") { idle() && !tab.doc.isDirty },
            sync {
                expect(tab.window?.attachedSheet == nil && disk() == "ab" + body, "big file: saved, with the edit made meanwhile", String(disk().prefix(20)))
                type("c")
                edit("X")
                expect(!tab.save() && !idle(), "big file: ⌘S after an edit that put the date back is checked off the main thread")
            },
            waitFor("big file: it asks") { idle() && tab.window?.attachedSheet != nil },
            sync {
                expect(disk() == "Xb" + body, "big file: …and wrote nothing", String(disk().prefix(20)))
                shell("chmod 600 \"$1\"")
                sheetButton(tab, "Keep What’s in This Tab")?.performClick(nil)
            },
            waitFor("big file: Keep writes this tab's text") { idle() && !tab.doc.isDirty && disk() == "abc" + body },
            sync {
                type("d")
                edit("Y")
                tab.keepMineOverDisk()
                expect(!idle(), "big file: Keep Mine reads the file off the main thread")
            },
            waitFor("big file: Keep Mine is done") { idle() },
            sync {
                shell("xattr -w org.owlink.check c \"$1\"")
                expect(!tab.save() && !idle(), "big file: ⌘S is checking, to be cancelled")
                tab.offMainCheck?.cancel()
            },
            waitFor("big file: the cancelled check has ended") { idle() },
            sync {
                expect(tab.doc.isDirty && tab.text == "abcd" + body && disk() == "Ybc" + body, "big file: Cancel saves nothing and the tab stays unsaved",
                       String(disk().prefix(20)))
                expect(tab.window?.attachedSheet == nil, "big file: …and nothing asks")
                small = app.open(smallURL)
                focus(small)
                small.textView.setSelectedRange(NSRange(location: 0, length: 0))
                type("s")
                shell("xattr -w org.owlink.check a \"$1\"")
                app.saveAll(nil)
                expect(!idle(), "big file: Save All checks it off the main thread")
                expect((try? String(contentsOf: smallURL, encoding: .utf8)) == "ssmall\n", "big file: …and saves the small one at once")
            },
            waitFor("big file: Save All saved it") { idle() && !tab.doc.isDirty && disk() == "abcd" + body },
            sync {
                small.window?.performClose(nil)
                focus(tab)
                type("e")
                shell("xattr -w org.owlink.check w \"$1\"")
                expect(!tab.save() && !idle(), "big file: ⌘S is checking")
                tab.window?.performClose(nil)
                expect(app.tabs.contains { $0 === tab }, "big file: ⌘W meanwhile waits for it")
            },
            waitFor("big file: closed once saved") { !app.tabs.contains { $0 === tab } },
            sync { expect(disk() == "abcde" + body, "big file: …and the file has the text", String(disk().prefix(20))) },
        ]
    }

    /// 0.5.4 QA (should round 2): the failed-save-to-conflict path through
    /// the tab, not only the writer: a save in place (the folder refuses
    /// a new file) that fails part way is recorded by the tab
    /// (`failedSaveStamp`), and the next ⌘S's sheet says Owlink's own save
    /// didn't finish.
    static func ownFailedSaveSteps(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let url = write("own-failed/own.txt", "original text\n")
        let folder = url.deletingLastPathComponent()
        // Older than the failed save's own write, so that write is a change.
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: url.path)
        var tab: EditorWindowController!
        func detail() -> String { sheetTexts(tab).dropFirst().joined(separator: " ") }
        return [
            sync {
                guard let t = app.open(url) else { expect(false, "own failed save: opened own.txt"); return }
                tab = t
                sized(t)
                focus(t)
                t.textView.setSelectedRange(NSRange(location: 13, length: 0))
                type(" and more")
                expect(chmod(folder.path, 0o555) == 0, "own failed save: the folder refuses new files")
                EditorDocument.checkWriteFaults = DocumentWrite.Faults(failWriteAfter: 4)
                key("s", [.command])
            },
            sync {
                expect(EditorDocument.checkWriteFaults == nil, "own failed save: the save hit the fault")
                expect(sheetTexts(tab).first == "Couldn’t save “own.txt”.", "own failed save: the save failed and says so",
                       sheetTexts(tab).joined(separator: " | "))
                expect(tab.doc.failedSaveStamp != nil, "own failed save: the tab recorded how its save left the file")
                expect((try? String(contentsOf: url, encoding: .utf8)) == "original text\n", "own failed save: …the file put back")
                sheetButton(tab, "Cancel")?.performClick(nil)
            },
            waitFor("own failed save: the alert is gone") { tab.window?.attachedSheet == nil },
            sync { key("s", [.command]) },
            sync {
                expect(detail().hasPrefix("Owlink’s last save of it from this tab didn’t finish"),
                       "own failed save: the next ⌘S says Owlink's own save didn't finish", detail())
                expect(!detail().contains("another app"), "own failed save: …not another app", detail())
                sheetButton(tab, "Cancel")?.performClick(nil)
            },
            waitFor("own failed save: the sheet is gone") { tab.window?.attachedSheet == nil },
            sync {
                chmod(folder.path, 0o755)
                tab.doc.markSaved()
                tab.window?.performClose(nil)
            },
        ]
    }

    /// Sol round 2: an LF file rewritten as CRLF with the same text, the
    /// owl's Reload, then ⌘Z: the same text with no odd breaks either way,
    /// and the tab showed saved though ⌘S would write LF over the CRLF
    /// file. The line ending a save writes counts toward unsaved too.
    static func reloadEndingSteps(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let url = write("reload-ending.txt", "a\nb\n")
        var tab: EditorWindowController!
        return [
            sync {
                guard let t = app.open(url) else { expect(false, "reload ending: opened"); return }
                tab = t
                sized(t)
                focus(t)
                rewriteElsewhere(url, "a\r\nb\r\n")
                expect(t.reloadFromDisk(), "reload ending: reloaded")
                expect(t.doc.lineEnding == .crlf && !t.doc.isDirty, "reload ending: CRLF now, saved",
                       "\(t.doc.lineEnding) dirty=\(t.doc.isDirty)")
                t.textView.undoManager?.undo()
            },
            sync {
                expect(tab.text == "a\nb\n" && tab.doc.lineEnding == .lf, "reload ending: ⌘Z gives the LF text back",
                       "\(tab.doc.lineEnding)")
                expect(tab.doc.isDirty, "reload ending: …unsaved, since ⌘S would write LF over the CRLF file")
                tab.textView.undoManager?.redo()
            },
            sync {
                expect(tab.doc.lineEnding == .crlf && !tab.doc.isDirty, "reload ending: ⌘⇧Z: CRLF as on disk, saved again",
                       "\(tab.doc.lineEnding) dirty=\(tab.doc.isDirty)")
                tab.doc.markSaved()
                tab.window?.performClose(nil)
            },
        ]
    }

    /// The sheet says what Owlink knows: changed since this tab saved it,
    /// or saved from another Owlink tab on the same file (0.5.4 QA #7:
    /// both said "changed by another app").
    static func conflictWordingSteps(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let url = write("conflict-saved.txt", "one\n")
        var tab: EditorWindowController!
        var other: EditorWindowController!
        func detail() -> String { sheetTexts(tab).dropFirst().joined(separator: " ") }
        func cancel() { sheetButton(tab, "Cancel")?.performClick(nil) }
        return [
            sync {
                guard let t = app.open(url) else { expect(false, "opened conflict-saved.txt"); return }
                tab = t
                sized(t)
                focus(t)
                t.textView.setSelectedRange(NSRange(location: 3, length: 0))
                type(" two")
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet == nil && !tab.doc.isDirty, "wording: saved here first")
                type(" three")
                rewriteElsewhere(url, "changed after the save\n")
                key("s", [.command])
            },
            sync {
                expect(detail().hasPrefix("The file on disk changed since Owlink last saved it."), "wording: …since Owlink last saved it", detail())
                cancel()
                // Another tab on the same file saves it (as Save As over it would).
                app.newTab(nil)
                other = app.tabs.last
                focus(other)
                type("from the other tab")
                expect(other.write(to: url), "wording: another tab saves the same file")
                focus(tab)
                key("s", [.command])
            },
            sync {
                expect(detail().hasPrefix("It was saved from another Owlink tab or window"), "wording: …saved from another Owlink tab", detail())
                expect(!detail().contains("another app"), "wording: …not “another app”", detail())
                cancel()
                for t in [tab, other] { t?.doc.markSaved(); t?.window?.performClose(nil) }
            },
        ]
    }

    /// A tab opened through a symbolic link (0.5.4 QA, F2): its stamp is
    /// the target's, with the target's identity. A save through the link
    /// shows no bar; another file with the same date and size, put in
    /// place by an atomic replace or by pointing the link at it, is a
    /// change; a dangling link and a link to a folder keep the text.
    static func linkSteps(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let fm = FileManager.default
        let target = write("link-target.txt", "linked\n")
        let folder = target.deletingLastPathComponent()
        let link = folder.appendingPathComponent("link.txt")
        try? fm.removeItem(at: link)
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: "link-target.txt")
        var tab: EditorWindowController!
        func disk() -> String { (try? String(contentsOf: target, encoding: .utf8)) ?? "-" }
        func becomeKey() { tab.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: tab.window)) }
        /// Another file with `target`'s date and size, `text` the same length.
        func twin(_ name: String, _ text: String) -> URL {
            let u = write(name, text)
            let date = (try? fm.attributesOfItem(atPath: target.path)[.modificationDate]) as? Date
            try? fm.setAttributes([.modificationDate: date as Any], ofItemAtPath: u.path)
            return u
        }
        return [
            sync {
                tab = app.open(link)
                sized(tab)
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: 6, length: 0))
                type("!")
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet == nil && disk() == "linked!\n", "⌘S through a link saves without asking", disk())
                expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) == "link-target.txt", "and keeps the link")
                becomeKey()
            },
            sync {
                expect(tab.diskBar?.isHidden != false && !tab.doc.isDirty, "a save through a link shows no Changed on disk bar")
                // Same date and size, another file renamed over the target.
                let other = twin("link-other.txt", "Linked!\n")
                expect(rename(other.path, target.path) == 0, "replace the target")
                expect(tab.fileChangedOnDisk(link), "an atomic replace with the same date and size is a change")
                tab.reloadIfChangedOnDisk()
                expect(tab.text == "Linked!\n", "and a tab without edits reloads it", tab.text)
                // Same date and size, the link pointed at another file.
                let third = twin("link-third.txt", "LINKED!\n")
                try? fm.removeItem(at: link)
                try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: third.lastPathComponent)
                type(" mine")
                key("s", [.command])
            },
            sync {
                expect(tab.window?.attachedSheet != nil, "⌘S after the link is pointed at a file with the same date and size asks")
                expect((try? String(contentsOfFile: folder.appendingPathComponent("link-third.txt").path, encoding: .utf8)) == "LINKED!\n",
                       "and doesn't write over it")
                sheetButton(tab, "Cancel")?.performClick(nil)
            },
            sync {
                expect(tab.window?.attachedSheet == nil && tab.doc.isDirty, "Cancel leaves the tab unsaved")
                // Dangling: the file the link points at is gone.
                try? fm.removeItem(at: folder.appendingPathComponent("link-third.txt"))
                tab.reloadIfChangedOnDisk()
            },
            sync {
                expect(tab.diskBar?.label.stringValue.contains("was deleted or moved") == true && tab.doc.isDirty
                       && tab.text.contains(" mine"), "a dangling link shows the deleted bar and keeps the text",
                       "\(tab.text) / \(tab.diskBar?.label.stringValue ?? "no bar") / sheet \(tab.window?.attachedSheet != nil)")
                // A link to a folder.
                let sub = folder.appendingPathComponent("link-folder", isDirectory: true)
                try? fm.createDirectory(at: sub, withIntermediateDirectories: true)
                try? fm.removeItem(at: link)
                try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: "link-folder")
                tab.reloadIfChangedOnDisk()
            },
            sync {
                expect(tab.text.contains(" mine") && tab.doc.isDirty, "a link to a folder keeps the text, unsaved", tab.text)
                expect(tab.diskBar?.isHidden == false && tab.diskBar?.label.stringValue.contains("changed on disk") == true,
                       "and shows the Changed on disk bar", tab.diskBar?.label.stringValue ?? "no bar")
            },
        ]
    }
}
