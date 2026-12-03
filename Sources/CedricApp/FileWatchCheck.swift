import AppKit
import CedricCore

/// CEDRIC_CHECK=filewatch (0.6.5): another process changes an open file and
/// the tab shows it WITHOUT the app being re-activated or the window
/// becoming key again (no `windowDidBecomeKey`, no `reloadIfChangedOnDisk`
/// call from here): a dirty tab gets the "Changed on disk" bar, a clean tab
/// reloads, a file replaced by rename (the atomic save other editors do) is
/// still seen and keeps being watched, Owlink's own save is not flagged,
/// a deleted file shows its bar, a moved document is watched at its new
/// path, a hidden tab only marks itself stale (and checks when shown), and
/// closing 20 tabs leaves no watch or descriptor behind.
@MainActor
extension DevChecks {
    static func openFDCount() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }

    /// `sh -c`: the other process (append, or write a temp file and rename it over).
    static func otherProcess(_ script: String, _ args: String...) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh"] + args
        try? p.run()
        p.waitUntilExit()
    }

    static func fileWatchCheck(_ app: AppDelegate) {
        let dirtyURL = write("fw/dirty.txt", "one\ntwo\n")
        let cleanURL = write("fw/clean.txt", "alpha\nbeta\n")
        let atomicDirtyURL = write("fw/atomic-dirty.txt", "x\ny\n")
        let atomicCleanURL = write("fw/atomic-clean.txt", "p\nq\n")
        let ownURL = write("fw/own.txt", "mine\n")
        let goneURL = write("fw/gone.txt", "bye\n")
        let movedURL = write("fw/moved.txt", "before\n")
        let hiddenURL = write("fw/hidden.txt", "h\n")
        let frontURL = write("fw/front.txt", "f\n")
        func read(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "-" }
        func barText(_ t: EditorWindowController) -> String { t.diskBar?.isHidden == false ? t.diskBar?.label.stringValue ?? "" : "" }
        var dirty: EditorWindowController!, clean: EditorWindowController!, atomicDirty: EditorWindowController!
        var atomicClean: EditorWindowController!, own: EditorWindowController!, gone: EditorWindowController!
        var moved: EditorWindowController!, hidden: EditorWindowController!, front: EditorWindowController!
        var t0 = Date()
        var elapsed: [String: Double] = [:]
        func mark(_ name: String) { elapsed[name] = Date().timeIntervalSince(t0) }
        var ownFires = 0
        let liveBefore = FileChangeWatch.liveWatches, openBefore = FileChangeWatch.openDescriptors

        var steps: [(@escaping () -> Void) -> Void] = []
        steps.append(sync {
            clean = app.open(cleanURL); atomicDirty = app.open(atomicDirtyURL); atomicClean = app.open(atomicCleanURL)
            own = app.open(ownURL); gone = app.open(goneURL); moved = app.open(movedURL); hidden = app.open(hiddenURL)
            front = app.open(frontURL); dirty = app.open(dirtyURL)
            for t in [clean, atomicDirty, atomicClean, own, gone, moved, hidden, front, dirty] { sized(t) }
        })
        steps.append(waitFor("every open tab has its watch armed") {
            [clean, atomicDirty, atomicClean, own, gone, moved, hidden, front, dirty].allSatisfy { $0?.fileWatch?.isArmed == true }
        })
        steps.append(sync {
            expect(FileChangeWatch.liveWatches - liveBefore == 9 && FileChangeWatch.openDescriptors - openBefore == 9,
                   "one watch and one descriptor per open tab", "\(FileChangeWatch.liveWatches - liveBefore) / \(FileChangeWatch.openDescriptors - openBefore)")
            // 1. A dirty tab: the bar, no reactivation.
            for t in [dirty!, atomicDirty!] {
                if let w = t.window, let g = w.tabGroup { g.selectedWindow = w }
                focus(t)
                t.textView.setSelectedRange(NSRange(location: 0, length: 0))
                type("typed ")
            }
            if let w = dirty.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(dirty)
            expect(dirty.doc.isDirty && dirty.diskBar?.isHidden != false, "dirty tab: dirty, no bar yet")
            t0 = Date()
            otherProcess("printf 'three\\n' >> \"$1\"", dirtyURL.path)
        })
        steps.append(waitFor("dirty tab: the Changed on disk bar appears with no re-activation", 3) { barText(dirty).contains("changed on disk") })
        steps.append(sync {
            mark("dirty")
            expect(elapsed["dirty"]! < 1.5, "dirty tab: the bar came within 1.5 s", "\(elapsed["dirty"]!)")
            expect(dirty.text == "typed one\ntwo\n" && dirty.doc.isDirty && dirty.doc.changedOnDisk, "dirty tab: unsaved edits kept", dirty.text)
            expect(read(dirtyURL) == "one\ntwo\nthree\n", "dirty tab: the other process's bytes are on disk", read(dirtyURL))
            expect(dirty.fileWatchChecks >= 1, "dirty tab: the watch ran the check", "\(dirty.fileWatchChecks)")
        })
        steps.append(snapshot("filewatch-dirty-bar.png"))
        // 2. A clean tab reloads.
        steps.append(sync {
            if let w = clean.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(clean)
            expect(!clean.doc.isDirty, "clean tab: clean")
            t0 = Date()
            otherProcess("printf 'gamma\\n' >> \"$1\"", cleanURL.path)
        })
        steps.append(waitFor("clean tab: reloads with no re-activation", 3) { clean.text == "alpha\nbeta\ngamma\n" })
        steps.append(sync {
            mark("clean")
            expect(elapsed["clean"]! < 1.5, "clean tab: reloaded within 1.5 s", "\(elapsed["clean"]!)")
            expect(!clean.doc.isDirty && clean.diskBar?.isHidden != false, "clean tab: stays clean, no bar", barText(clean))
        })
        // 3. Atomic replace by another editor: temp file + rename over.
        steps.append(sync {
            if let w = atomicDirty.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(atomicDirty)
            t0 = Date()
            otherProcess("printf 'replaced\\n' > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"", atomicDirtyURL.path)
        })
        steps.append(waitFor("atomic replace, dirty tab: the bar appears", 3) { barText(atomicDirty).contains("changed on disk") })
        steps.append(sync {
            mark("atomicDirty")
            expect(atomicDirty.text == "typed x\ny\n" && atomicDirty.doc.isDirty, "atomic replace, dirty tab: unsaved edits kept", atomicDirty.text)
            expect(atomicDirty.fileWatch?.isArmed == true, "atomic replace: the watch is re-armed on the new file")
            atomicDirty.diskBar?.button("Reload")?.performClick(nil)
            expect(atomicDirty.text == "replaced\n", "atomic replace, dirty tab: Reload takes the new file", atomicDirty.text)
            if let w = atomicClean.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(atomicClean)
            t0 = Date()
            otherProcess("printf 'swapped\\n' > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"", atomicCleanURL.path)
        })
        steps.append(waitFor("atomic replace, clean tab: reloads", 3) { atomicClean.text == "swapped\n" })
        steps.append(sync {
            mark("atomicClean")
            // A second replace after the re-arm is seen too (the new inode is watched).
            t0 = Date()
            otherProcess("printf 'swapped again\\n' > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"", atomicCleanURL.path)
        })
        steps.append(waitFor("second atomic replace after the re-arm: reloads", 3) { atomicClean.text == "swapped again\n" })
        steps.append(sync { mark("atomicClean2"); expect(!atomicClean.doc.isDirty, "atomic replace, clean tab: stays clean") })
        // 4. Own save: the watch fires, nothing is flagged.
        steps.append(sync {
            if let w = own.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(own)
            own.textView.setSelectedRange(NSRange(location: 4, length: 0))
            type(" saved")
            ownFires = own.fileWatch?.fireCount ?? 0
            key("s", [.command])
        })
        steps.append(waitFor("own save: the watch saw the write", 3) { (own.fileWatch?.fireCount ?? 0) > ownFires })
        steps.append(sync {
            expect(read(ownURL) == "mine saved\n" && !own.doc.isDirty, "own save: written, tab clean", read(ownURL))
            expect(own.diskBar?.isHidden != false && !own.doc.changedOnDisk, "own save: not flagged as changed on disk", barText(own))
            expect(own.text == "mine saved\n", "own save: text untouched", own.text)
        })
        // 5. Deleted file.
        steps.append(sync {
            if let w = gone.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(gone)
            try? FileManager.default.removeItem(at: goneURL)
        })
        steps.append(waitFor("deleted file: the deleted bar appears", 3) { barText(gone).contains("was deleted or moved") })
        steps.append(sync {
            expect(gone.text == "bye\n" && gone.doc.missingOnDisk, "deleted file: text kept")
            // It comes back (other process recreates it): the bar goes and the tab reloads/clean again.
            otherProcess("printf 'bye\\n' > \"$1\"", goneURL.path)
        })
        steps.append(waitFor("deleted file: back untouched, the bar goes", 5) { !gone.doc.missingOnDisk && gone.diskBar?.isHidden != false })
        // 6. The document moves: the watch follows the new path.
        steps.append(sync {
            if let w = moved.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(moved)
            let new = movedURL.deletingLastPathComponent().appendingPathComponent("moved-renamed.txt")
            try? FileManager.default.moveItem(at: movedURL, to: new)
            moved.doc.fileURL = new   // what folderItemRenamed does
            expect(moved.fileWatch?.url == new, "moved: the watch is on the new path", moved.fileWatch?.url.path ?? "none")
        })
        // The open of the new path runs off the main thread: the watch is armed a moment after the retarget.
        steps.append(waitFor("moved: the watch is armed on the new path", 3) { moved.fileWatch?.isArmed == true })
        steps.append(sync {
            let new = movedURL.deletingLastPathComponent().appendingPathComponent("moved-renamed.txt")
            otherProcess("printf 'after\\n' >> \"$1\"", new.path)
        })
        steps.append(waitFor("moved: a change at the new path reloads the tab", 3) { moved.text == "before\nafter\n" })
        steps.append(sync {
            // The old path means nothing now.
            let old = moved.fileWatch?.fireCount ?? 0
            otherProcess("printf 'ghost\\n' > \"$1\"", movedURL.path)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated { expect((moved.fileWatch?.fireCount ?? 0) == old, "moved: nothing watches the old path") }
            }
        })
        steps.append(sync {})
        steps.append(sync {})
        // 7. Hidden tab: marked stale, nothing read; checked when shown.
        steps.append(sync {
            if let w = front.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(front)
            expect(!hidden.isShownTab, "hidden tab: not the shown one")
            let checks = hidden.fileWatchChecks, defers = hidden.fileWatchDeferrals
            otherProcess("printf 'more\\n' >> \"$1\"", hiddenURL.path)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                MainActor.assumeIsolated {
                    expect(hidden.fileWatchDeferrals > defers && hidden.fileWatchChecks == checks && hidden.diskCheckPending,
                           "hidden tab: the event only marked it stale", "defers \(hidden.fileWatchDeferrals - defers), checks \(hidden.fileWatchChecks - checks), pending \(hidden.diskCheckPending)")
                    expect(hidden.text == "h\n", "hidden tab: no read yet", hidden.text)
                }
            }
        })
        steps.append(waitFor("hidden tab: pending", 3) { hidden.diskCheckPending })
        steps.append(sync {})
        steps.append(sync {})
        steps.append(sync {
            if let w = hidden.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(hidden)
            hidden.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: hidden.window))
        })
        steps.append(waitFor("hidden tab: shown, it takes the file", 3) { hidden.text == "h\nmore\n" })
        steps.append(sync { expect(!hidden.diskCheckPending, "hidden tab: no longer pending") })
        // 8. Close tears down; 20 tabs opened and closed leave nothing.
        steps.append(sync {
            let all = [clean, atomicDirty, atomicClean, own, gone, moved, hidden, front, dirty].compactMap { $0 }
            for t in all { t.window?.close() }
        })
        steps.append(waitFor("closed tabs: their watches are gone", 3) { FileChangeWatch.liveWatches == liveBefore })
        var fdBase = 0, urls20: [URL] = [], tabs20: [EditorWindowController] = []
        steps.append(sync {
            expect(FileChangeWatch.openDescriptors == openBefore, "close: no watch descriptors left", "\(FileChangeWatch.openDescriptors - openBefore)")
            fdBase = openFDCount()
            urls20 = (0..<20).map { write("fw/many-\($0).txt", "tab \($0)\n") }
            tabs20 = urls20.compactMap { app.open($0) }
            for t in tabs20 { sized(t) }
        })
        steps.append(waitFor("20 tabs: every one watched", 5) { tabs20.count == 20 && tabs20.allSatisfy { $0.fileWatch?.isArmed == true } })
        var fdOpen = 0
        steps.append(sync {
            fdOpen = openFDCount()
            expect(FileChangeWatch.liveWatches == liveBefore + 20 && FileChangeWatch.openDescriptors == openBefore + 20,
                   "20 tabs: 20 watches, 20 descriptors", "\(FileChangeWatch.liveWatches - liveBefore) / \(FileChangeWatch.openDescriptors - openBefore)")
            for t in tabs20 { t.window?.close() }
        })
        steps.append(waitFor("20 tabs closed: no watches left", 5) { FileChangeWatch.liveWatches == liveBefore && FileChangeWatch.openDescriptors == openBefore })
        steps.append(sync {
            let fdEnd = openFDCount()
            print("check: filewatch fds: before \(fdBase), with 20 tabs \(fdOpen), after close \(fdEnd); watch descriptors \(FileChangeWatch.openDescriptors - openBefore)")
            expect(fdEnd <= fdBase, "20 tabs closed: the process holds no more descriptors than before", "before \(fdBase), open \(fdOpen), after \(fdEnd)")
            expect(fdOpen - fdBase >= 20, "…and the 20 tabs did hold them (the count sees them)", "\(fdOpen - fdBase)")
            let summary = elapsed.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.2f", $0.value)) s" }.joined(separator: ", ")
            print("check: filewatch latency (change to bar/reload): \(summary)")
        })
        run(steps)
    }
}
