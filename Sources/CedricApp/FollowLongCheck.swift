import AppKit
import CedricCore

/// In-app steps for a long followed file and the saves that read no big
/// file on the main thread; part of CEDRIC_CHECK=follow and =diskconflict.
@MainActor
extension DevChecks {
    /// Writes `s` over `url` at `offset`, in place, and puts the date back.
    private static func editKeepingDate(_ url: URL, at offset: Int, _ s: String) {
        var before = stat()
        guard stat(url.path, &before) == 0 else { return }
        let fd = open(url.path, O_WRONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let bytes = Array(s.utf8)
        _ = pwrite(fd, bytes, bytes.count, off_t(offset))
        close(fd)
        var times = [before.st_atimespec, before.st_mtimespec]
        _ = utimensat(AT_FDCWD, url.path, &times, 0)
    }

    private static func append(_ url: URL, _ s: String) {
        guard let fh = try? FileHandle(forWritingTo: url) else { return }
        _ = try? fh.seekToEnd()
        try? fh.write(contentsOf: Data(s.utf8))
        try? fh.close()
    }

    /// A 20 MB log: ⌘S while following saves nothing and asks nothing;
    /// after Follow, ⌘S compares the whole file off the main thread and
    /// writes byte for byte, and an edit in its middle with the date put
    /// back (astra-471) makes it ask.
    static func followLongFile(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let line = String(repeating: "x", count: 63) + "\n"
        let body = String(repeating: line, count: (20 << 20) / 64)
        let url = write("follow-long.log", body), middle = 12 << 20
        func bytes() -> Data { (try? Data(contentsOf: url)) ?? Data() }
        var tab: EditorWindowController!, edited = Data()
        func stopAndType(_ s: String) {
            tab.toggleFollow()
            focus(tab)
            tab.textView.setSelectedRange(NSRange(location: (tab.text as NSString).length, length: 0))
            type(s)
        }
        return [
            sync {
                tab = app.open(url)
                sized(tab)
                focus(tab)
            },
            waitFor("long log: open", 15) { tab.text.utf8.count == body.utf8.count },
            sync {
                tab.toggleFollow()
                _ = tab.tail?.isWatching
                append(url, "one\n")
                tab.tail?.poll()
            },
            waitFor("long log: the append shows", 15) { tab.text.hasSuffix("one\n") },
            sync {
                let inode = DiskStamp.of(url)?.identity
                expect(tab.save() && tab.offMainCheck == nil, "long log: ⌘S while following has nothing to save and reads nothing")
                expect(tab.window?.attachedSheet == nil && tab.isFollowing && DiskStamp.of(url)?.identity == inode, "long log: …asks nothing, and the file is untouched")
                stopAndType("mine\n")
                expect(!tab.save() && tab.offMainCheck != nil, "long log: ⌘S after Follow compares the file off the main thread")
            },
            waitFor("long log: saved", 15) { tab.offMainCheck == nil && !tab.doc.isDirty },
            sync {
                expect(tab.window?.attachedSheet == nil && bytes() == Data((body + "one\nmine\n").utf8), "long log: …and writes byte for byte")
                tab.toggleFollow()
                _ = tab.tail?.isWatching
                append(url, "two\n")
                tab.tail?.poll()
            },
            waitFor("long log: the next append shows", 15) { tab.text.hasSuffix("two\n") },
            sync {
                stopAndType("more\n")
                editKeepingDate(url, at: middle, "EDIT")
                edited = bytes()
                expect(!tab.save() && tab.offMainCheck != nil, "long log: ⌘S after an edit in the middle is checked off the main thread")
            },
            waitFor("long log: it asks", 15) { tab.offMainCheck == nil && tab.window?.attachedSheet != nil },
            sync {
                expect(bytes() == edited && tab.doc.isDirty, "long log: …and wrote nothing")
                sheetButton(tab, "Cancel")?.performClick(nil)
            },
        ]
    }

    /// ⌘S on a clean 5 MB tab whose file's change time moved is left to the
    /// background look; after a reload that failed it is checked and asks.
    /// And a file whose folder is gone fails with the text kept as unsaved.
    static func unresolvedSaveSteps(_ app: AppDelegate) -> [(@escaping () -> Void) -> Void] {
        let body = String(repeating: "0123456789abcde\n", count: 5 << 16)
        let url = write("clean-big.txt", body)
        let folder = dir.appendingPathComponent("volume"), gone = dir.appendingPathComponent("volume-gone")
        let inside = folder.appendingPathComponent("note.txt")
        func disk(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "-" }
        var tab: EditorWindowController!
        // A link pointed at a big file and back while that one is read, with
        // Follow on and off in between (the same stamp as before).
        let near = write("follow-link-a.txt", "the first file\n"), far = write("follow-link-b.txt", String(repeating: "other\n", count: 1 << 20))
        let link = dir.appendingPathComponent("follow-link.txt")
        func point(at target: URL) {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        }
        return [
            sync {
                point(at: near)
                tab = app.open(link)
                focus(tab)
                point(at: far)
                tab.reloadIfChangedOnDisk(inBackground: true)
                expect(tab.catchUpReads == 1, "link: the other file is being read")
                point(at: near)
                tab.toggleFollow()
                tab.toggleFollow()
            },
            waitFor("link: that read is done", 15) { tab.catchUpReads == 0 },
            sync { expect(tab.text == "the first file\n" && !tab.isFollowing, "link: the other file's text is dropped", String(tab.text.prefix(20))) },
            sync {
                tab = app.open(url)
                sized(tab)
                focus(tab)
                editKeepingDate(url, at: 0, "X")
                expect(tab.save() && tab.offMainCheck == nil, "clean big file: ⌘S has nothing to save and doesn't wait for a comparison")
                expect(tab.window?.attachedSheet == nil, "clean big file: …and asks nothing")
            },
            waitFor("clean big file: the change is found in the background and reloads", 15) { tab.text.hasPrefix("X123") && !tab.doc.isDirty },
            sync {
                editKeepingDate(url, at: 0, "Y")
                _ = chmod(url.path, 0)
                expect(!tab.reloadFromDisk(), "failed reload: the file can't be read")
                _ = chmod(url.path, 0o644)
                expect(!tab.doc.isDirty && tab.doc.reloadFailed && tab.text.hasPrefix("X123"), "failed reload: the old text is on screen in a clean tab")
                if let w = tab.window, let sheet = w.attachedSheet { w.endSheet(sheet) }
            },
            // The ask needs the error's sheet gone: until it is, ⌘S only beeps.
            waitFor("failed reload: the error is dismissed", 15) { tab.window?.attachedSheet == nil && tab.catchUpReads == 0 },
            sync {
                // The file can be read again, so a look since may have reloaded it: the same state once more.
                editKeepingDate(url, at: 0, "W")
                tab.doc.reloadFailed = true
                expect(!tab.doc.isDirty && !tab.text.hasPrefix("W"), "failed reload: an older text than the file's, clean")
                expect(!tab.save() && tab.offMainCheck != nil, "failed reload: ⌘S checks the file")
            },
            waitFor("failed reload: …and asks", 15) { tab.offMainCheck == nil && tab.window?.attachedSheet != nil },
            sync {
                expect(disk(url).hasPrefix("W123"), "failed reload: nothing was written", String(disk(url).prefix(10)))
                sheetButton(tab, "Cancel")?.performClick(nil)
                // Keep Mine, and another program writes while it is read.
                tab.keepMineOverDisk()
                expect(tab.doc.isDirty && tab.offMainCheck != nil, "Keep Mine on a big file: the clean tab is unsaved at once")
                editKeepingDate(url, at: 0, "Z")
            },
            waitFor("Keep Mine on a big file: read", 15) { tab.offMainCheck == nil },
            sync { expect(!tab.save() && tab.offMainCheck != nil, "Keep Mine on a big file: ⌘S after a write since checks it") },
            waitFor("Keep Mine on a big file: …and asks", 15) { tab.offMainCheck == nil && tab.window?.attachedSheet != nil },
            sync {
                expect(disk(url).hasPrefix("Z123"), "Keep Mine on a big file: the other program's bytes survive", String(disk(url).prefix(10)))
                sheetButton(tab, "Cancel")?.performClick(nil)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? Data("kept\n".utf8).write(to: inside)
                tab = app.open(inside)
                focus(tab)
                try? FileManager.default.moveItem(at: folder, to: gone)
                expect(!tab.save(), "missing folder: ⌘S fails")
                expect(tab.doc.isDirty && tab.text == "kept\n", "missing folder: …and the text is kept as unsaved")
                expect(!FileManager.default.fileExists(atPath: folder.path), "missing folder: …with nothing made in its place")
                if let w = tab.window, let sheet = w.attachedSheet { w.endSheet(sheet) }
                try? FileManager.default.moveItem(at: gone, to: folder)
            },
            waitFor("missing folder: the error is dismissed", 15) { tab.window?.attachedSheet == nil },
            sync { expect(tab.save() && !tab.doc.isDirty && disk(inside) == "kept\n", "missing folder: back again, ⌘S saves", disk(inside)) },
            // Gone, then another file in its place and Keep Mine before
            // anything noticed it: the next looks don't make the tab clean.
            sync {
                try? FileManager.default.removeItem(at: inside)
                tab.reloadIfChangedOnDisk()
                expect(tab.doc.missingOnDisk && tab.doc.isDirty, "kept over a file that is back: the file is gone")
                try? Data("somebody else's\n".utf8).write(to: inside)
                tab.keepMineOverDisk()
                tab.reloadIfChangedOnDisk()
                expect(tab.doc.isDirty && tab.text == "kept\n", "kept over a file that is back: the tab stays unsaved", tab.text)
                try? Data("and again\n".utf8).write(to: inside)
                tab.reloadIfChangedOnDisk()
                expect(tab.doc.isDirty && tab.text == "kept\n", "kept over a file that is back: …and is never reloaded over", tab.text)
            },
            // Keep Open on the deleted bar, then another file, then (no choice made) one more.
            sync {
                tab.reloadFromDisk()
                expect(!tab.doc.isDirty && tab.text == "and again\n", "Keep Open: starts clean", tab.text)
                try? FileManager.default.removeItem(at: inside)
                tab.reloadIfChangedOnDisk()
                tab.diskBar?.button("Keep Open")?.performClick(nil)
                try? Data("another file\n".utf8).write(to: inside)
                tab.reloadIfChangedOnDisk()
                expect(tab.doc.isDirty && tab.text == "and again\n", "Keep Open: another file doesn't replace the text", tab.text)
                expect(tab.doc.changedOnDisk && tab.diskBar?.isHidden == false, "Keep Open: …the Changed on disk bar asks")
                tab.reloadFromDisk()
                try? FileManager.default.removeItem(at: inside)
                tab.reloadIfChangedOnDisk()
                try? Data("recreated\n".utf8).write(to: inside)
                tab.reloadIfChangedOnDisk()
                expect(!tab.doc.isDirty && tab.text == "recreated\n", "no choice made: a file deleted and written again reloads", tab.text)
            },
            // In its own turn, as a key press is: undo groups by event, and
            // the reload above is an undoable edit too.
            sync {
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: 0, length: 0))
                type("x")
            },
            // Edited, then the file goes and comes back; then it goes and the edit is undone.
            sync {
                let away = folder.appendingPathComponent("note-away.txt")
                @MainActor func move(_ a: URL, _ b: URL) { try? FileManager.default.moveItem(at: a, to: b); tab.reloadIfChangedOnDisk() }
                move(inside, away)
                expect(tab.doc.missingOnDisk && tab.text == "xrecreated\n", "undone while gone: edited, and the file is gone", tab.text)
                move(away, inside)
                expect(!tab.doc.missingOnDisk && tab.doc.isDirty, "undone while gone: the file back leaves the edited tab unsaved")
                move(inside, away)
                tab.textView.undoManager?.undo()
            },
            // In the next turn: an undo made in code, not by a key, reaches textDidChange there.
            sync {
                let away = folder.appendingPathComponent("note-away.txt")
                expect(tab.text == "recreated\n" && tab.doc.isDirty && tab.window?.title.hasSuffix(EditedIndicator.mark) == true,
                       "undone while gone: the only copy of the text is unsaved", "\(tab.window?.title ?? "-"), text \(tab.text.debugDescription)")
                try? FileManager.default.moveItem(at: away, to: inside)
                tab.reloadIfChangedOnDisk()
                expect(!tab.doc.missingOnDisk && !tab.doc.isDirty, "undone while gone: the same file back, clean again")
            },
        ]
    }
}
