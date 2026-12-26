import AppKit
import CedricCore

/// CEDRIC_CHECK=replaceinfiles (Scripts/tools-check.sh). A temp tree with
/// a git-ignored folder, a binary, a 21 MB file, a mixed-ending file, a
/// CRLF file (mode 0640), a Latin-1 file, and one file open in a tab with
/// unsaved typing. Drives Edit › Replace in Files… with its shortcut, types
/// the query and replacement as key events, previews, unchecks a file and
/// one match with mouse clicks, clicks Replace All (slowed down: the tab
/// is edited at once, the files are written off the main thread with
/// progress, controls and undo locked meanwhile), then Edit › Undo
/// Replace in Files; checks the bytes on disk and the tab's text at each
/// step.
/// Set by a main-queue block that ran while ReplaceInFiles.writing was true:
/// the UI's run loop turned during the background writes.
@MainActor private var replaceTickedWhileWriting = false
@MainActor private var replacePreviewReady = false

@MainActor
extension DevChecks {
    static func replaceInFilesCheck(_ app: AppDelegate) {
        let root = dir.appendingPathComponent("rif").resolvingSymlinksInPath()
        ReplaceInFiles.store = ReplaceUndoStore(root: dir.appendingPathComponent("replace-undo"))
        func put(_ rel: String, _ data: Data) -> URL {
            let u = root.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: u)
            return u
        }
        _ = put(".git/HEAD", Data("ref: refs/heads/main\n".utf8))
        _ = put(".gitignore", Data("ignored/\n".utf8))
        let ignored = put("ignored/x.txt", Data("owl ignored\n".utf8))
        _ = put("blob.bin", Data("owl".utf8) + Data([0, 1, 2, 0]))
        _ = put("huge.log", Data("owl ".utf8) + Data(repeating: 0x6E, count: 21 * 1024 * 1024))
        let originals: [String: Data] = [
            "crlf.txt": Data("owl one\r\nowl two\r\n".utf8),
            "latin.txt": "café owl\n".data(using: .isoLatin1)!,
            "partial.txt": Data("owl A owl B\n".utf8),
            "unchecked.txt": Data("owl stays\n".utf8),
            "mixed.txt": Data("owl\r\nowl\n".utf8),
            "open.txt": Data("owl disk\n".utf8),
        ]
        var url: [String: URL] = [:]
        for (k, v) in originals { url[k] = put(k, v) }
        chmod(url["crlf.txt"]!.path, 0o640)
        func bytes(_ k: String) -> Data? { try? Data(contentsOf: url[k]!) }
        func mode(_ k: String) -> mode_t { var st = stat(); stat(url[k]!.path, &st); return st.st_mode & 0o7777 }

        let tab = app.open(url["open.txt"]!)!
        sized(tab)
        tab.window?.setContentSize(NSSize(width: 1300, height: 760))
        var panel: FindInFilesPanel { app.findInFiles! }
        func row(_ path: String, line: Int? = nil) -> Int {
            for r in 0..<panel.table.numberOfRows {
                guard let n = panel.table.item(atRow: r) as? ResultNode, n.relativePath == path else { continue }
                if line == nil, n.kind != .match { return r }
                if let line, n.kind == .match, n.edit?.line == line || n.result?.line == line { return r }
            }
            return -1
        }
        /// A real click on the check box in row `r`.
        func clickBox(_ r: Int) -> NSButton? {
            guard r >= 0, let cell = panel.table.view(atColumn: 0, row: r, makeIfNecessary: true) as? ResultCell, let box = cell.box else { return nil }
            panel.table.scrollRowToVisible(r)
            click(box, at: NSPoint(x: box.bounds.midX, y: box.bounds.midY))
            return box
        }

        var steps: [Step] = []
        let steps1: [Step] = [
            sync {
                focus(tab)
                // Unsaved typing in the open tab: the replace must edit this buffer, not the file behind it.
                tab.textView.setSelectedRange(NSRange(location: 0, length: 0))
                type("owl ")
                expect(tab.text == "owl owl disk\n" && tab.doc.isDirty, "typing made the open tab dirty", tab.text.debugDescription)
                expect(menuItem(action: #selector(AppDelegate.undoReplaceInFilesMenu(_:))).map { !app.validateMenuItem($0) } == true,
                       "Undo Replace in Files is disabled before any replace")
            },
            sync {
                key("f", [.command, .option, .shift])
                if app.findInFiles?.isShown != true {
                    // The macOS 15 VM (app active) sometimes drops the synthetic ⌥⇧⌘F; a real one works there.
                    print("check: note: synthetic ⌥⇧⌘F not taken; sending Replace in Files…'s action")
                    app.replaceInFilesMenu(nil)
                }
                let p = app.findInFiles
                expect(p?.isShown == true && p?.window === tab.window, "⌥⇧⌘F docks the panel")
                expect(p?.replaceMode == true && p?.replaceField.superview?.isHidden == false, "…in replace mode, the Replace field shown")
                expect(p?.previewButton.isHidden == false, "Preview Replace… is shown")
                p?.folderField.stringValue = root.path
                expect(p.map { (tab.window?.firstResponder as? NSView)?.isDescendant(of: $0) == true } == true, "the query field has focus")
            },
            sync {
                expect(!panel.previewButton.isEnabled, "Preview Replace… is off while the query is empty")
                type("owl")
            },
            sync {
                expect(panel.queryField.stringValue == "owl", "typed query reached the field", panel.queryField.stringValue)
                // Typing (not only Return or a search) re-validates the buttons.
                expect(panel.previewButton.isEnabled, "typing a query in a fresh panel enables Preview Replace…")
                /// What Tab (or ⇧Tab) in the field being edited goes to.
                @MainActor func afterTab(_ command: Selector) -> NSView? {
                    let w = tab.window
                    (w?.firstResponder as? NSTextView)?.doCommand(by: command)
                    return ((w?.firstResponder as? NSTextView)?.delegate as? NSView) ?? w?.firstResponder as? NSView
                }
                let next = afterTab(#selector(NSResponder.insertTab(_:)))
                expect(next === panel.replaceField, "Tab goes from Find to Replace", next.map { $0.className } ?? "nothing")
                tab.window?.makeFirstResponder(panel.replaceField)
                let back = afterTab(#selector(NSResponder.insertBacktab(_:)))
                expect(back === panel.queryField, "⇧Tab goes back to Find", back.map { $0.className } ?? "nothing")
                // Without the Replace row, Tab goes past it; with it back, to it again.
                panel.replaceBox.performClick(nil)
                tab.window?.makeFirstResponder(panel.queryField)
                let past = afterTab(#selector(NSResponder.insertTab(_:)))
                expect(past.map { $0 !== panel.replaceField && $0.isDescendant(of: panel) } == true, "Tab stays in the panel with Replace off",
                       past.map { $0.className } ?? "nothing")
                panel.replaceBox.performClick(nil)
                tab.window?.makeFirstResponder(panel.queryField)
                expect(afterTab(#selector(NSResponder.insertTab(_:))) === panel.replaceField, "Tab goes to Replace once it is turned on again")
                tab.window?.makeFirstResponder(panel.replaceField)
                type("hoot")
                expect(panel.replaceField.stringValue == "hoot", "typed replacement reached the field", panel.replaceField.stringValue)
            },
            sync {
                // Return in the Replace field: search, then the preview, held in
                // "Preparing preview…" so Edit › Find in Files can be tried there.
                ReplaceInFiles.planDelayForChecks = 1.5
                replacePreviewReady = false
                panel.onPreviewReady = { panel.onPreviewReady = nil; replacePreviewReady = true }
                key("\r")
            },
            until("the preview is being prepared", timeout: 10) {
                !panel.previewing && !panel.mayChangeFields && panel.status.stringValue == String(localized: "Preparing preview…")
            },
            sync {
                // astra-688: Edit › Find in Files with a selection, while the plan
                // is made, must leave the fields the plan is made from.
                let ns = tab.text as NSString
                let disk = ns.range(of: "disk")
                expect(disk.location != NSNotFound, "the open tab has 'disk' to select", tab.text.debugDescription)
                tab.textView.setSelectedRange(disk)
                app.findInFilesMenu(nil)
                expect(panel.queryField.stringValue == "owl", "Edit › Find in Files during Preparing preview… leaves the Find field (astra-688)",
                       panel.queryField.stringValue)
                expect(panel.folderField.stringValue == root.path, "…and the Folder field (astra-665)", panel.folderField.stringValue)
                expect(panel.replaceField.stringValue == "hoot", "…and the Replace field", panel.replaceField.stringValue)
            },
            until("the preview is ready", timeout: 10) { replacePreviewReady },
            sync { ReplaceInFiles.planDelayForChecks = 0 },
            sync {
                let p = panel
                expect(p.previewing, "Return in the Replace field shows the preview", p.status.stringValue)
                guard let plan = p.plan else { return }
                let files = plan.files.map(\.relativePath).sorted()
                print("check: preview files \(files), skipped \(plan.skipped.map { "\($0.relativePath):\($0.reason)" })")
                expect(files == ["crlf.txt", "latin.txt", "open.txt", "partial.txt", "unchecked.txt"],
                       "preview: the five replaceable files (not the ignored, binary, 21 MB or mixed-ending ones)", "\(files)")
                expect(!p.results.contains { $0.url.path.hasPrefix(root.appendingPathComponent("ignored").path) }, "the git-ignored folder isn't searched")
                expect(plan.files.first { $0.relativePath == "open.txt" }?.disk == nil, "the open tab is planned from its unsaved text")
                expect(plan.replacementCount == 8, "8 replacements planned", "\(plan.replacementCount)")
                let s = p.summary.stringValue
                expect(!p.summary.isHidden && s.contains("8 replacements in 5 files") && s.contains("1 binary") && s.contains("1 over 20 MB")
                       && s.contains("1 mixed line endings"), "the summary counts replacements and every skip", s)
                // The list and the summary agree: every skipped file, with its reason.
                let listed = p.skippedFiles.map { "\($0.relativePath):\($0.reason)" }
                expect(listed == ["blob.bin:binary", "huge.log:tooLarge", "mixed.txt:mixedLineEndings"], "every skipped file is listed with its reason", "\(listed)")
                expect(row("Skipped (3)") >= 0 && ["blob.bin", "huge.log", "mixed.txt"].allSatisfy { row($0) >= 0 },
                       "the skipped list shows the binary, the 21 MB and the mixed-ending files")
                if let cell = p.table.view(atColumn: 0, row: row("huge.log"), makeIfNecessary: true) as? ResultCell {
                    let a = cell.label.attributedStringValue
                    let style = a.length > 0 ? a.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle : nil
                    expect(cell.label.maximumNumberOfLines == 1 && style?.lineBreakMode == .byTruncatingTail,
                           "a long skipped row stays on one line, cut at the end (it wrapped onto the next row)")
                }
                expect(!p.replaceAllButton.isHidden && p.replaceAllButton.isEnabled, "Replace All is offered")
                // Nothing written yet.
                expect(originals.allSatisfy { bytes($0.key) == $0.value }, "preview writes nothing")
                if let r = Optional(row("crlf.txt", line: 1)), r >= 0, let cell = p.table.view(atColumn: 0, row: r, makeIfNecessary: true) as? ResultCell {
                    let a = cell.label.attributedStringValue
                    expect(a.string == "1: owl one".replacingOccurrences(of: "owl", with: "owlhoot"), "a match row shows before → after", a.string)
                    var struck = false
                    a.enumerateAttribute(.strikethroughStyle, in: NSRange(location: 0, length: a.length)) { v, _, _ in if v != nil { struck = true } }
                    expect(struck, "…with the removed text struck through")
                }
            },
        ]
        steps += steps1
        let steps2: [Step] = [
            sync { tab.window?.appearance = NSAppearance(named: .aqua); panel.table.reloadData(); panel.table.expandItem(nil, expandChildren: true) },
            snapshot("replaceinfiles-preview-light.png"),
            sync { tab.window?.appearance = NSAppearance(named: .darkAqua); panel.table.reloadData(); panel.table.expandItem(nil, expandChildren: true) },
            snapshot("replaceinfiles-preview-dark.png"),
            sync { tab.window?.appearance = nil },
            sync {
                // Uncheck a whole file, then one match of another, with clicks.
                let box = clickBox(row("unchecked.txt"))
                expect(box != nil, "unchecked.txt has a check box")
            },
            // macOS 26 and later run a button's action a run-loop turn after the click.
            sync {
                expect(panel.nodes.first { $0.relativePath == "unchecked.txt" }?.children.allSatisfy { !$0.checked } == true,
                       "clicking a file's box unchecks its matches")
            },
            sync {
                _ = clickBox(row("partial.txt", line: 1).advanced(by: 1))
            },
            sync {
                let partial = panel.nodes.first { $0.relativePath == "partial.txt" }
                expect(partial?.children.map(\.checked) == [true, false], "clicking a match's box unchecks only that match",
                       "\(partial?.children.map(\.checked) ?? [])")
                expect(partial?.fileState == .mixed, "…and its file's box shows mixed")
                expect(panel.summary.stringValue.contains("6 replacements in 4 files") && panel.summary.stringValue.contains("2 unchecked"),
                       "the summary follows the boxes", panel.summary.stringValue)
            },
            sync {
                // Slowed down (0.3 s per file per stage, 3 files on disk: at least 2.7 s) to watch the app while it writes.
                ReplaceInFiles.writeDelayForChecks = 0.3
                replaceTickedWhileWriting = false
                click(panel.replaceAllButton, at: NSPoint(x: panel.replaceAllButton.bounds.midX, y: panel.replaceAllButton.bounds.midY))
                if !panel.replacing && panel.previewing {
                    print("check: note: synthetic click on Replace All not taken; pressing it")
                    panel.replaceAllButton.performClick(nil)
                }
                // Back from the click at once: the tab is edited here, the files are written in the background.
                expect(panel.replacing && ReplaceInFiles.writing, "Replace All returns while the files are written in the background")
                expect(tab.text == "hoot hoot disk\n", "the open tab's buffer is edited on the main thread first", tab.text.debugDescription)
                expect(["crlf.txt", "latin.txt", "partial.txt"].allSatisfy { bytes($0) == originals[$0] }, "…before any file on disk is written")
                expect(!panel.replaceAllButton.isEnabled && !panel.cancelPreviewButton.isEnabled && panel.undoButton.isHidden && !panel.replaceBox.isEnabled,
                       "while writing: Replace All, Cancel, Undo Replace and the Replace box are off")
                expect(menuItem(action: #selector(AppDelegate.undoReplaceInFilesMenu(_:))).map { !app.validateMenuItem($0) } == true,
                       "while writing: Edit › Undo Replace in Files is disabled")
                // A main-queue block queued now must run before the writes end:
                // the main thread is not blocked by them.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { if ReplaceInFiles.writing { replaceTickedWhileWriting = true } }
                }
            },
            // Not a fixed wait: a busy machine (the VM) can fire a timer late,
            // after the writes are done. Wait for the state itself.
            until("progress shows while the files are written", timeout: 5) {
                ReplaceInFiles.writing && panel.writeProgress.doubleValue > 0 && replaceTickedWhileWriting
            },
            sync {
                expect(replaceTickedWhileWriting && ReplaceInFiles.writing,
                       "the main thread runs while the files are written", panel.status.stringValue)
                let st = panel.status.stringValue
                expect(!panel.writeProgress.isHidden && panel.writeProgress.doubleValue > 0 && st.contains(" of 3 files"),
                       "progress is shown", "\(st) \(panel.writeProgress.doubleValue)")
                // Unchecking now changes nothing: the plan is taken.
                _ = clickBox(row("latin.txt"))
            },
            sync {
                expect(panel.nodes.first { $0.relativePath == "latin.txt" }?.children.allSatisfy(\.checked) == true, "boxes are locked while writing")
            },
            snapshot("replaceinfiles-writing.png"),
        ]
        steps += steps2
        let steps3: [Step] = [
            until("the writes land", timeout: 10) { !ReplaceInFiles.writing && !panel.replacing },
            sync {
                ReplaceInFiles.writeDelayForChecks = 0
                expect(ReplaceInFiles.lastWriteOnMain == false, "the files were read, backed up and written off the main thread")
                expect(panel.writeProgress.isHidden, "the progress bar goes when done")
                expect(!panel.previewing, "Replace All ends the preview", panel.summary.stringValue)
                print("check: after replace: \(panel.summary.stringValue)")
                expect(bytes("crlf.txt") == Data("hoot one\r\nhoot two\r\n".utf8), "CRLF file: replaced, CRLF kept",
                       String(decoding: bytes("crlf.txt") ?? Data(), as: UTF8.self).debugDescription)
                expect(mode("crlf.txt") == 0o640, "…and its mode 0640 kept", String(mode("crlf.txt"), radix: 8))
                expect(bytes("latin.txt") == "café hoot\n".data(using: .isoLatin1), "Latin-1 file: replaced, still Latin-1")
                expect(bytes("partial.txt") == Data("hoot A owl B\n".utf8), "the unchecked match is left", String(decoding: bytes("partial.txt") ?? Data(), as: UTF8.self))
                expect(bytes("unchecked.txt") == originals["unchecked.txt"], "the unchecked file is untouched")
                expect(bytes("mixed.txt") == originals["mixed.txt"], "the mixed-ending file is untouched")
                expect((try? Data(contentsOf: ignored)) == Data("owl ignored\n".utf8), "the git-ignored file is untouched")
                expect(bytes("open.txt") == originals["open.txt"], "the open tab's file on disk is untouched")
                expect(tab.text == "hoot hoot disk\n" && tab.doc.isDirty, "the open tab's buffer is replaced, unsaved", tab.text.debugDescription)
                expect(tab.textView.undoManager?.undoActionName == ReplaceInFiles.actionName, "…as one undo step named Replace in Files")
                expect(!panel.undoButton.isHidden, "Undo Replace is offered in the panel")
                let undoDirs = (try? FileManager.default.contentsOfDirectory(at: ReplaceInFiles.store.root, includingPropertiesForKeys: nil)) ?? []
                var st = stat()
                let priv = undoDirs.count == 1 && stat(undoDirs[0].path, &st) == 0 && st.st_mode & 0o777 == 0o700
                expect(priv, "originals backed up in one owner-only folder", "\(undoDirs)")
            },
            until("the results are searched again after the replace", timeout: 10) { panel.running == nil && panel.lastSummary != nil },
            sync {
                let files = Set(panel.results.map(\.relativePath))
                expect(!files.contains("crlf.txt") && !files.contains("latin.txt") && files.contains("unchecked.txt") && files.contains("partial.txt"),
                       "after Replace All the list shows the files as they are now (replaced matches gone)", "\(files.sorted())")
                expect(panel.nodes.allSatisfy { $0.children.allSatisfy { $0.result.map { $0.text.contains("owl") } ?? true } },
                       "…no stale rows")
                expect(panel.summary.stringValue.contains("Replaced") || panel.summary.stringValue.contains("replace"), "…the replace's report stays",
                       panel.summary.stringValue)
            },
            snapshot("replaceinfiles-replaced.png"),
            sync {
                let item = menuItem(action: #selector(AppDelegate.undoReplaceInFilesMenu(_:)))
                expect(item.map { app.validateMenuItem($0) } == true, "Edit › Undo Replace in Files is enabled")
                ReplaceInFiles.lastUndoOnMain = nil
                expect(choose(#selector(AppDelegate.undoReplaceInFilesMenu(_:))), "Edit › Undo Replace in Files runs")
            },
            until("the undo lands", timeout: 10) { !ReplaceInFiles.writing && !panel.replacing && ReplaceInFiles.lastUndoOnMain != nil },
            sync {
                let item = menuItem(action: #selector(AppDelegate.undoReplaceInFilesMenu(_:)))
                expect(ReplaceInFiles.lastUndoOnMain == false, "undo: the files were hashed and restored off the main thread")
                for k in ["crlf.txt", "latin.txt", "partial.txt", "unchecked.txt", "mixed.txt", "open.txt"] {
                    expect(bytes(k) == originals[k], "undo: \(k) is byte-for-byte the original")
                }
                expect(mode("crlf.txt") == 0o640, "undo: mode still 0640")
                expect(tab.text == "owl owl disk\n", "undo: the tab is back to its unsaved text", tab.text.debugDescription)
                expect(item.map { app.validateMenuItem($0) } == false, "Undo Replace in Files is disabled again")
                expect(panel.summary.stringValue.contains("in 4 files"), "the panel reports the undo", panel.summary.stringValue)
            },
            until("the results are searched again after the undo", timeout: 10) { panel.running == nil && panel.lastSummary != nil },
            sync {
                let files = Set(panel.results.map(\.relativePath))
                expect(files.isSuperset(of: ["crlf.txt", "latin.txt", "partial.txt", "unchecked.txt"]), "after the undo the list shows the matches again",
                       "\(files.sorted())")
                expect(panel.summary.stringValue.contains("in 4 files"), "…and the undo's report stays", panel.summary.stringValue)
            },
        ]
        steps += steps3
        let steps4: [Step] = [
            sync {
                // Find users see the panel as before: no Replace row once Replace is off.
                click(panel.replaceBox, at: NSPoint(x: 4, y: panel.replaceBox.bounds.midY))
            },
            sync {
                if panel.replaceMode {
                    print("check: note: synthetic click not taken by the Replace box; pressing it")
                    panel.replaceBox.performClick(nil)
                }
                expect(!panel.replaceMode && panel.replaceField.superview?.isHidden == true, "turning Replace off hides the Replace row")
            },
            // 0.2.1: Edit › Undo Replace in Files with the panel hidden shows
            // its progress and its result in the tab.
            sync {
                app.hideFindInFiles()
                expect(app.findInFiles?.isShown != true, "panel hidden")
                let files = ["partial.txt", "unchecked.txt"].compactMap { url[$0] }
                let cands = files.map { FileReplace.Candidate(url: $0, relativePath: $0.lastPathComponent, searchStamp: DiskStamp.of($0)) }
                guard let plan = try? FileReplace.plan(ReplaceQuery(query: "owl", template: "OWL"), root: root, candidates: cands) else {
                    expect(false, "hidden panel: plan"); return
                }
                app.applyReplace(plan) { _ in }
            },
            until("hidden panel: the replace lands", timeout: 10) { !ReplaceInFiles.writing && ReplaceInFiles.last != nil },
            sync {
                expect(bytes("partial.txt") == Data("OWL A OWL B\n".utf8), "hidden panel: replaced on disk")
                ReplaceInFiles.writeDelayForChecks = 0.4
                expect(choose(#selector(AppDelegate.undoReplaceInFilesMenu(_:))), "hidden panel: Edit › Undo Replace in Files runs")
                expect(tab.noticeBar?.isHidden == false && tab.noticeBar?.label.stringValue.hasPrefix("Undoing Replace in Files…") == true,
                       "hidden panel: the tab says the undo is under way", tab.noticeBar?.label.stringValue ?? "-")
            },
            until("hidden panel: progress per file", timeout: 5) { tab.noticeBar?.label.stringValue.contains(" of 2 files") == true },
            snapshot("replaceinfiles-undo-hidden-progress.png"),
            until("hidden panel: the undo lands", timeout: 10) { !ReplaceInFiles.writing },
            sync {
                ReplaceInFiles.writeDelayForChecks = 0
                let text = tab.noticeBar?.label.stringValue ?? "-"
                expect(tab.noticeBar?.isHidden == false && text.hasPrefix("Undid Replace in Files in 2 files"), "hidden panel: then the result", text)
                expect(bytes("partial.txt") == originals["partial.txt"] && bytes("unchecked.txt") == originals["unchecked.txt"],
                       "hidden panel: the files are back")
                expect(tab.noticeBar?.button("Dismiss") != nil, "hidden panel: with Dismiss")
                tab.noticeBar?.button("Dismiss")?.performClick(nil)
                expect(tab.noticeBar?.isHidden == true, "hidden panel: Dismiss closes it")
            },
        ]
        steps += steps4
        steps += replaceAliasSteps(app, root: root)
        steps += replaceExactTextSteps(app, root: root)
        steps += replaceStaleTabSteps(app, root: root)
        steps += replaceStaleAliasSteps(app, root: root)
        steps += replaceLegacyStampSteps(app, root: root)
        steps += replaceWave10Steps(app)
        run(steps)
    }

    /// Astra batch 17v must 4: a tab opened under another spelling of the
    /// same file (case, NFD for an NFC name, the Data volume's firmlinked
    /// path to the folder, a hard link: one file by device and inode) is
    /// that file's tab. Path resolution turns the first three into the
    /// listed spelling on APFS; only identity finds the hard link. Planning takes its unsaved text, and Replace All edits
    /// the tab's buffer and never writes the file, both when the plan came
    /// from the tab and when it came from disk while the tab was open.
    static func replaceAliasSteps(_ app: AppDelegate, root: URL) -> [Step] {
        let caseDisk = root.appendingPathComponent("alias-case.txt"), caseTab = root.appendingPathComponent("ALIAS-CASE.TXT")
        let nfcDisk = root.appendingPathComponent("caf\u{E9}-alias.txt"), nfdTab = root.appendingPathComponent("cafe\u{301}-alias.txt")
        // The Data volume's firmlinked path to the same folder: realpath keeps it, so only identity says it is the same file.
        let firm = URL(fileURLWithPath: "/System/Volumes/Data" + (CLIHandoff.realpath(root.path) ?? root.path))
        let firmDisk = root.appendingPathComponent("alias-firm.txt"), firmTab = firm.appendingPathComponent("alias-firm.txt")
        // A hard link: the same file by another path, which no path resolution turns into the listed one.
        let linkDisk = root.appendingPathComponent("alias-link.txt"), linkTab = root.appendingPathComponent("alias-link-2.txt")
        let applyDisk = root.appendingPathComponent("alias-apply.txt"), applyTab = firm.appendingPathComponent("Alias-Apply.TXT")
        let dirtyDisk = root.appendingPathComponent("alias-dirty.txt"), dirtyTab = firm.appendingPathComponent("ALIAS-dirty.txt")
        let onlyDisk = root.appendingPathComponent("alias-only.txt"), onlyTab = root.appendingPathComponent("alias-only-2.txt")
        let disk = Data("owl alias\n".utf8)
        func read(_ u: URL) -> Data? { try? Data(contentsOf: u) }
        var tabs: [EditorWindowController] = []
        let q = ReplaceQuery(query: "owl", template: "hoot")
        return [
            sync {
                // Made only now, after the main check's previews (they'd show up there).
                for u in [caseDisk, nfcDisk, firmDisk, linkDisk, applyDisk, dirtyDisk, onlyDisk] { try? disk.write(to: u) }
                for (a, b) in [(linkDisk, linkTab), (onlyDisk, onlyTab)] { link(a.path, b.path) }
                let same = [(caseDisk, caseTab), (nfcDisk, nfdTab), (firmDisk, firmTab), (linkDisk, linkTab), (applyDisk, applyTab), (dirtyDisk, dirtyTab), (onlyDisk, onlyTab)].allSatisfy {
                    Beneath.FileID(path: $0.0.path, followLast: true) == Beneath.FileID(path: $0.1.path, followLast: true)
                }
                expect(same, "alias: each tab spelling is the same file as the listed one (APFS)",
                       [(caseDisk, caseTab), (nfcDisk, nfdTab), (firmDisk, firmTab), (linkDisk, linkTab), (applyDisk, applyTab), (dirtyDisk, dirtyTab)].map {
                           "\($0.1.path)=\(Beneath.FileID(path: $0.0.path, followLast: true) == Beneath.FileID(path: $0.1.path, followLast: true))"
                       }.joined(separator: " "))
                guard same else { tabs = []; return }
                tabs = [caseTab, nfdTab, firmTab, linkTab, applyTab, dirtyTab, onlyTab].compactMap { app.open($0) }
                expect(tabs.count == 7, "alias: seven tabs opened under the other spellings")
                expect(zip(tabs, [caseTab, nfdTab, firmTab, linkTab, applyTab, dirtyTab]).allSatisfy { FolderTree.sameBytes($0.0.doc.fileURL?.path ?? "", $0.1.path) },
                       "alias: …and they keep that spelling", tabs.map { $0.doc.fileURL?.path ?? "-" }.joined(separator: ", "))
            },
            until("alias: the tabs are read", timeout: 10) { tabs.count == 7 && tabs.allSatisfy { $0.text == "owl alias\n" } },
            sync {
                // Unsaved text in the first four; the last two hold the disk's text (planned from disk below).
                for t in tabs.prefix(4) { t.textView.insertText("owl unsaved ", replacementRange: NSRange(location: 0, length: 0)) }
                expect(tabs.prefix(4).allSatisfy { $0.doc.isDirty && $0.text == "owl unsaved owl alias\n" }, "alias: four tabs hold unsaved text")
                // Planning, from the listed spelling: the tab's text, not the disk's.
                let listed = [caseDisk, nfcDisk, firmDisk, linkDisk]
                let cands = listed.map { FileReplace.Candidate(url: $0, relativePath: $0.lastPathComponent, searchStamp: DiskStamp.of($0)) }
                guard let plan = try? FileReplace.plan(q, root: root, candidates: cands, buffers: app.openBuffers(for: listed)) else {
                    expect(false, "alias: plan"); return
                }
                expect(plan.files.count == 4 && plan.files.allSatisfy { $0.disk == nil && $0.sourceText == "owl unsaved owl alias\n" && $0.edits.count == 2 },
                       "alias: planning takes each alias tab's unsaved text (case, NFD, firmlinked path, hard link)",
                       plan.files.map { "\($0.relativePath) disk=\($0.disk != nil) \($0.sourceText.debugDescription)" }.joined(separator: "; "))
                app.applyReplace(plan) { _ in }
            },
            until("alias: the tab-planned replace lands", timeout: 10) { !ReplaceInFiles.writing },
            sync {
                expect(tabs.prefix(4).allSatisfy { $0.text == "hoot unsaved hoot alias\n" && $0.doc.isDirty },
                       "alias: Replace All edits the alias tabs' buffers", tabs.prefix(4).map(\.text.debugDescription).joined(separator: ", "))
                expect([caseDisk, nfcDisk, firmDisk, linkDisk].allSatisfy { read($0) == disk }, "alias: …and writes none of their files on disk")
                // Planned from disk (no buffers) while the last two are open under the firmlinked path,
                // the sixth with unsaved text typed after the plan.
                let cs = [applyDisk, dirtyDisk].map { FileReplace.Candidate(url: $0, relativePath: $0.lastPathComponent, searchStamp: DiskStamp.of($0)) }
                guard let plan = try? FileReplace.plan(q, root: root, candidates: cs), plan.files.count == 2, plan.files.allSatisfy({ $0.disk != nil }) else {
                    expect(false, "alias: disk plan"); return
                }
                tabs[5].textView.insertText("typed ", replacementRange: NSRange(location: 0, length: 0))
                app.applyReplace(plan) { _ in }
            },
            until("alias: the disk-planned replace lands", timeout: 10) { !ReplaceInFiles.writing },
            sync {
                expect(tabs[4].text == "hoot alias\n", "alias: apply finds the open alias tab and edits its buffer", tabs[4].text.debugDescription)
                expect(read(applyDisk) == disk, "alias: …never the file behind it",
                       String(decoding: read(applyDisk) ?? Data(), as: UTF8.self).debugDescription)
                expect(tabs[5].text == "typed owl alias\n" && tabs[5].doc.isDirty && read(dirtyDisk) == disk,
                       "alias: a dirty alias tab changed since the plan is skipped: its buffer kept, its file not written",
                       "\(tabs[5].text.debugDescription) disk=\(String(decoding: read(dirtyDisk) ?? Data(), as: UTF8.self).debugDescription)")
                // Apply on its own: a plan from the tab's text for the listed path, the tab open as a hard link.
                tabs[6].textView.insertText("owl unsaved ", replacementRange: NSRange(location: 0, length: 0))
                let c = FileReplace.Candidate(url: onlyDisk, relativePath: onlyDisk.lastPathComponent, searchStamp: DiskStamp.of(onlyDisk))
                guard let plan = try? FileReplace.plan(q, root: root, candidates: [c], buffers: [onlyDisk.standardizedFileURL.path: OpenBuffer(text: tabs[6].text, fileID: tabs[6].doc.diskStamp.identity)]),
                      plan.files.first?.disk == nil else { expect(false, "alias: tab plan for apply"); return }
                app.applyReplace(plan) { _ in }
            },
            until("alias: the apply-only replace lands", timeout: 10) { !ReplaceInFiles.writing },
            sync {
                expect(tabs[6].text == "hoot unsaved hoot alias\n" && read(onlyDisk) == disk,
                       "alias: apply edits the tab open as another path to the file (a hard link), not the disk",
                       "\(tabs[6].text.debugDescription) disk=\(String(decoding: read(onlyDisk) ?? Data(), as: UTF8.self).debugDescription)")
            },
        ]
    }

    /// Sol 21v-3 (class i): the preview replaces "b" in the tab's
    /// "\u{E9}ab", then the tab's text becomes the canonically equal
    /// "e\u{301}ab" before Replace All. Swift's == says nothing changed,
    /// but the planned UTF-16 range would now cover "a": the tab is
    /// skipped as changed since the preview, its text and its file kept.
    static func replaceExactTextSteps(_ app: AppDelegate, root: URL) -> [Step] {
        let file = root.appendingPathComponent("exact-text.txt")
        let disk = Data("\u{E9}ab\n".utf8)
        let changed = "e\u{301}ab\n"
        var tab: EditorWindowController?
        var message = ""
        func exact(_ a: String, _ b: String) -> Bool { Array(a.utf16) == Array(b.utf16) }
        return [
            sync {
                try? disk.write(to: file)
                tab = app.open(file)
                expect(tab != nil, "exact text: the tab opens")
            },
            until("exact text: the tab is read", timeout: 10) { tab.map { exact($0.text, "\u{E9}ab\n") } == true },
            sync {
                guard let tab else { return }
                let q = ReplaceQuery(query: "b", template: "X", caseSensitive: true)
                let c = FileReplace.Candidate(url: file, relativePath: file.lastPathComponent, searchStamp: DiskStamp.of(file))
                guard let plan = try? FileReplace.plan(q, root: root, candidates: [c], buffers: app.openBuffers(for: [file])),
                      plan.files.count == 1, plan.files[0].disk == nil, plan.files[0].edits.map(\.range) == [NSRange(location: 2, length: 1)] else {
                    expect(false, "exact text: planned from the tab, \"b\" at UTF-16 offset 2"); return
                }
                // The same text to Swift, one UTF-16 unit longer.
                tab.textView.insertText("e\u{301}", replacementRange: NSRange(location: 0, length: 1))
                expect(exact(tab.text, changed) && tab.text == plan.files[0].sourceText,
                       "exact text: the tab now holds NFD text Swift calls equal to the planned text", Array(tab.text.utf16).description)
                app.applyReplace(plan) { message = $0 }
            },
            until("exact text: the replace lands", timeout: 10) { !ReplaceInFiles.writing && !message.isEmpty },
            sync {
                guard let tab else { return }
                expect(exact(tab.text, changed), "exact text: Replace All leaves the changed tab alone (no edit at the stale offset)",
                       Array(tab.text.utf16).description)
                expect(message.contains("exact-text.txt (\(ReplaceSkip.changedSincePreview.summary))"),
                       "exact text: …and says it changed since the preview", message)
                expect((try? Data(contentsOf: file)) == disk, "exact text: …and its file is not written")
            },
        ]
    }

    /// Sol 21v-3 (class i): a tab with unsaved text, previewed from its
    /// buffer; then a sync client (or a restore) puts another file at the
    /// same spelling (written beside it, renamed over it: a new inode)
    /// before Replace All. The tab holds the old file's text, so it isn't
    /// that file's tab any more: Replace All skips it (out of date), its
    /// text kept and the new file not written; a new preview with the
    /// stale tab still open plans neither the tab nor the disk. Same for
    /// a file deleted between the preview and Replace All.
    static func replaceStaleTabSteps(_ app: AppDelegate, root: URL) -> [Step] {
        let staleFile = root.appendingPathComponent("stale-tab.txt"), goneFile = root.appendingPathComponent("gone-tab.txt")
        let disk = Data("owl stale\n".utf8), synced = Data("owl synced\n".utf8)
        let typed = "owl unsaved owl stale\n"
        var stale: EditorWindowController?, gone: EditorWindowController?
        var message = ""
        let q = ReplaceQuery(query: "owl", template: "hoot")
        let outOfDate = ReplaceSkip.tabOutOfDate.summary
        func read(_ u: URL) -> Data? { try? Data(contentsOf: u) }
        func cands(_ u: URL) -> [FileReplace.Candidate] { [.init(url: u, relativePath: u.lastPathComponent, searchStamp: DiskStamp.of(u))] }
        return [
            sync {
                for u in [staleFile, goneFile] { try? disk.write(to: u) }
                stale = app.open(staleFile)
                gone = app.open(goneFile)
                expect(stale != nil && gone != nil, "stale tab: the tabs open")
            },
            until("stale tab: the tabs are read", timeout: 10) { stale?.text == "owl stale\n" && gone?.text == "owl stale\n" },
            sync {
                guard let stale, let gone else { return }
                for t in [stale, gone] { t.textView.insertText("owl unsaved ", replacementRange: NSRange(location: 0, length: 0)) }
                guard let plan = try? FileReplace.plan(q, root: root, candidates: cands(staleFile) + cands(goneFile),
                                                       buffers: app.openBuffers(for: [staleFile, goneFile])),
                      plan.files.count == 2, plan.files.allSatisfy({ $0.disk == nil && $0.sourceText == typed }) else {
                    expect(false, "stale tab: planned from both tabs' unsaved text"); return
                }
                // The sync client: another file at the same spelling. And the other file deleted.
                let before = DiskStamp.of(staleFile)?.identity
                let tmp = root.appendingPathComponent(".stale-tab.sync")
                try? synced.write(to: tmp)
                rename(tmp.path, staleFile.path)
                unlink(goneFile.path)
                expect(before != nil && DiskStamp.of(staleFile)?.identity != before && read(staleFile) == synced && read(goneFile) == nil,
                       "stale tab: the file at the tab's path is another file now, the other one gone")
                expect(stale.text == typed && stale.doc.isDirty && FolderTree.sameBytes(stale.doc.fileURL?.path ?? "", staleFile.path),
                       "stale tab: …while the tab, at that same path, holds the old file's text")
                app.applyReplace(plan) { message = $0 }
            },
            until("stale tab: the replace lands", timeout: 10) { !ReplaceInFiles.writing && !message.isEmpty },
            sync {
                guard let stale, let gone else { return }
                expect(stale.text == typed && gone.text == typed, "stale tab: Replace All edits neither tab",
                       "\(stale.text.debugDescription) \(gone.text.debugDescription)")
                expect(message.contains("stale-tab.txt (\(outOfDate))") && message.contains("gone-tab.txt (\(outOfDate))"),
                       "stale tab: …and says each is out of date with its file", message)
                expect(read(staleFile) == synced && read(goneFile) == nil, "stale tab: …and writes no file",
                       String(decoding: read(staleFile) ?? Data(), as: UTF8.self).debugDescription)
                // A new preview with the stale tab open: no plan from the tab or from the disk behind it.
                guard let again = try? FileReplace.plan(q, root: root, candidates: cands(staleFile), buffers: app.openBuffers(for: [staleFile])) else {
                    expect(false, "stale tab: second plan"); return
                }
                expect(again.files.isEmpty && again.skipped.map(\.reason) == [.tabOutOfDate],
                       "stale tab: a new preview plans neither the stale tab nor the file behind it",
                       "files=\(again.files.count) skipped=\(again.skipped.map(\.reason.rawValue))")
            },
        ]
    }

    /// Astra batch 23v (class i): hard links A and B, a tab on A with
    /// unsaved text, a preview for B (planned from that tab's text, the
    /// same file); then a sync client replaces A (a new file at A's
    /// spelling) before Replace All. B, the plan and the tab's recorded
    /// identity still agree, but the tab is A's and A is another file now:
    /// Replace All leaves the tab alone and writes neither file (B is
    /// never written from the stale buffer). A new preview no longer takes
    /// the tab's text for B: it plans B from disk.
    static func replaceStaleAliasSteps(_ app: AppDelegate, root: URL) -> [Step] {
        let a = root.appendingPathComponent("stale-alias-a.txt"), b = root.appendingPathComponent("stale-alias-b.txt")
        let disk = Data("owl linked\n".utf8), synced = Data("owl synced\n".utf8)
        let typed = "owl unsaved owl linked\n"
        var tab: EditorWindowController?
        var message = ""
        let q = ReplaceQuery(query: "owl", template: "hoot")
        func read(_ u: URL) -> Data? { try? Data(contentsOf: u) }
        func cands(_ u: URL) -> [FileReplace.Candidate] { [.init(url: u, relativePath: u.lastPathComponent, searchStamp: DiskStamp.of(u))] }
        return [
            sync {
                try? disk.write(to: a)
                link(a.path, b.path)
                expect(DiskStamp.of(a)?.identity != nil && DiskStamp.of(a)?.identity == DiskStamp.of(b)?.identity,
                       "stale alias: A and B are hard links to one file")
                tab = app.open(a)
                expect(tab != nil, "stale alias: the tab on A opens")
            },
            until("stale alias: the tab is read", timeout: 10) { tab?.text == "owl linked\n" },
            sync {
                guard let tab else { return }
                tab.textView.insertText("owl unsaved ", replacementRange: NSRange(location: 0, length: 0))
                guard let plan = try? FileReplace.plan(q, root: root, candidates: cands(b), buffers: app.openBuffers(for: [b])),
                      plan.files.count == 1, plan.files[0].disk == nil, plan.files[0].sourceText == typed else {
                    expect(false, "stale alias: B planned from A's tab (unsaved text)"); return
                }
                // The sync client replaces A: B still names the file the tab read.
                let before = DiskStamp.of(b)?.identity
                let tmp = root.appendingPathComponent(".stale-alias.sync")
                try? synced.write(to: tmp)
                rename(tmp.path, a.path)
                expect(DiskStamp.of(a)?.identity != before && DiskStamp.of(b)?.identity == before
                       && before == tab.doc.diskStamp.identity && read(a) == synced && read(b) == disk,
                       "stale alias: A is another file now; B and the tab's recorded identity still the old one")
                app.applyReplace(plan) { message = $0 }
            },
            until("stale alias: the replace lands", timeout: 10) { !ReplaceInFiles.writing && !message.isEmpty },
            sync {
                guard let tab else { return }
                expect(tab.text == typed && tab.doc.isDirty, "stale alias: Replace All leaves the tab on A alone", tab.text.debugDescription)
                expect(message.contains("stale-alias-b.txt (\(ReplaceSkip.changedSincePreview.summary))") && !message.contains("In open tabs"),
                       "stale alias: …says B was skipped, with no tab edited", message)
                expect(read(b) == disk && read(a) == synced, "stale alias: …and writes neither A nor B",
                       "A=\(String(decoding: read(a) ?? Data(), as: UTF8.self).debugDescription) B=\(String(decoding: read(b) ?? Data(), as: UTF8.self).debugDescription)")
                // A new preview: the tab is not B's any more; B comes from disk.
                expect(app.openBuffers(for: [b]).isEmpty, "stale alias: a new preview takes no tab's text for B")
                guard let again = try? FileReplace.plan(q, root: root, candidates: cands(b), buffers: app.openBuffers(for: [b])) else {
                    expect(false, "stale alias: second plan"); return
                }
                expect(again.files.count == 1 && again.files[0].disk != nil && again.files[0].sourceText == "owl linked\n",
                       "stale alias: …it plans B from B's file on disk",
                       again.files.map { "disk=\($0.disk != nil) \($0.sourceText.debugDescription)" }.joined())
            },
        ]
    }

    /// Astra batch 23v (should): a tab brought back with unsaved text from
    /// an entry saved before 0.5.4 (date only: no size, no identity), here
    /// by Reopen Closed Tab, records no identity, so Replace in Files can't
    /// tell it is the file's tab. A preview from it plans neither the tab
    /// nor the disk (out of date). A plan made from disk while it is open
    /// is refused at Replace All. Its text is kept and the file is not
    /// written either time.
    static func replaceLegacyStampSteps(_ app: AppDelegate, root: URL) -> [Step] {
        let file = root.appendingPathComponent("legacy-stamp.txt")
        let disk = Data("owl legacy\n".utf8)
        let typed = "owl unsaved owl legacy\n"
        var tab: EditorWindowController?
        var message = ""
        let q = ReplaceQuery(query: "owl", template: "hoot")
        let outOfDate = ReplaceSkip.tabOutOfDate.summary
        func read(_ u: URL) -> Data? { try? Data(contentsOf: u) }
        func cands() -> [FileReplace.Candidate] { [.init(url: file, relativePath: file.lastPathComponent, searchStamp: DiskStamp.of(file))] }
        func isFile(_ t: EditorWindowController) -> Bool { FolderTree.sameBytes(t.doc.fileURL?.path ?? "", file.path) }
        return [
            sync {
                try? disk.write(to: file)
                tab = app.open(file)
                expect(tab != nil, "legacy stamp: the tab opens")
            },
            until("legacy stamp: the tab is read", timeout: 10) { tab?.text == "owl legacy\n" },
            sync {
                guard let t = tab else { return }
                t.textView.insertText("owl unsaved ", replacementRange: NSRange(location: 0, length: 0))
                t.window?.performClose(nil)
            },
            until("legacy stamp: the tab closes, remembered with its text", timeout: 10) {
                !app.tabs.contains { isFile($0) } && app.closedTabs.last.map { $0.path == file.path && $0.hasBuffer } == true
            },
            sync {
                // As an entry from before 0.5.4: the date only.
                let i = app.closedTabs.count - 1
                app.closedTabs[i].fileSize = nil
                app.closedTabs[i].fileID = nil
                expect(app.closedTabs[i].diskStamp.isDateOnly, "legacy stamp: the closed entry has a date-only stamp")
                app.reopenClosedTab(nil)
                tab = app.tabs.last { isFile($0) }
            },
            until("legacy stamp: Reopen Closed Tab brings it back", timeout: 10) { tab?.text == typed },
            sync {
                guard let t = tab else { return }
                expect(t.doc.isDirty && t.doc.diskStamp.identity == nil, "legacy stamp: the reopened tab is dirty and records no identity",
                       "dirty=\(t.doc.isDirty) id=\(String(describing: t.doc.diskStamp.identity))")
                guard let plan = try? FileReplace.plan(q, root: root, candidates: cands(), buffers: app.openBuffers(for: [file])) else {
                    expect(false, "legacy stamp: plan"); return
                }
                expect(plan.files.isEmpty && plan.skipped.map(\.reason) == [.tabOutOfDate],
                       "legacy stamp: a preview plans neither its text nor the file behind it",
                       "files=\(plan.files.count) skipped=\(plan.skipped.map(\.reason.rawValue))")
                guard let fromDisk = try? FileReplace.plan(q, root: root, candidates: cands()), fromDisk.files.count == 1,
                      fromDisk.files[0].disk != nil else { expect(false, "legacy stamp: disk plan"); return }
                app.applyReplace(fromDisk) { message = $0 }
            },
            until("legacy stamp: the replace lands", timeout: 10) { !ReplaceInFiles.writing && !message.isEmpty },
            sync {
                guard let t = tab else { return }
                expect(t.text == typed && t.doc.isDirty, "legacy stamp: Replace All leaves the tab's text alone", t.text.debugDescription)
                expect(message.contains("legacy-stamp.txt (\(outOfDate))"), "legacy stamp: …says it is out of date with its file", message)
                expect(read(file) == disk, "legacy stamp: …and does not write the file",
                       String(decoding: read(file) ?? Data(), as: UTF8.self).debugDescription)
            },
        ]
    }

    /// Mediums wave 10: astra-181 (a match only in an unsaved tab), astra-342
    /// (Stop during the search Preview Replace started), astra-518 (files
    /// open in a viewer tab).
    static func replaceWave10Steps(_ app: AppDelegate) -> [Step] {
        let base = dir.appendingPathComponent("rif-wave10").resolvingSymlinksInPath()
        func put(_ rel: String, _ s: String) -> URL {
            let u = base.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(s.utf8).write(to: u)
            return u
        }
        func read(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "-" }
        var panel: FindInFilesPanel { app.findInFiles! }
        /// A fresh panel in replace mode on folder, with query → replacement.
        func fresh(_ folder: URL, _ query: String, _ replacement: String) {
            if panel.previewing { panel.cancelPreview() }
            panel.cancel()
            app.replaceInFilesMenu(nil)
            panel.replaceMode = true
            panel.folderField.stringValue = folder.path
            panel.queryField.stringValue = query
            panel.replaceField.stringValue = replacement
            panel.updateReplaceControls()
        }
        func preview() {
            replacePreviewReady = false
            panel.onPreviewReady = { panel.onPreviewReady = nil; replacePreviewReady = true }
            panel.previewReplace()
        }
        let unsavedRoot = base.appendingPathComponent("unsaved")
        let draft = put("unsaved/draft.txt", "nothing here\n")
        _ = put("unsaved/saved.txt", "owl saved\n")
        let viewerRoot = base.appendingPathComponent("viewer")
        // A PDF whose %PDF- header sits after a 1.9 KB plain-text preamble with
        // "owl": it opens in a PDF viewer tab, yet the search reads it as text
        // and the magic check (first 1024 bytes) doesn't call it binary.
        let pic = base.appendingPathComponent("viewer/report.pdf")
        try? FileManager.default.createDirectory(at: pic.deletingLastPathComponent(), withIntermediateDirectories: true)
        var picData = Data(String(repeating: "owl notes, a plain text preamble before the PDF\n", count: 40).utf8)
        picData.append(Data(base64Encoded: "JVBERi0xLjQKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5cGUgL1BhZ2VzIC9LaWRzIFs1IDAgUiA3IDAgUl0gL0NvdW50IDIgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL0ZvbnQgL1N1YnR5cGUgL1R5cGUxIC9CYXNlRm9udCAvSGVsdmV0aWNhID4+CmVuZG9iago0IDAgb2JqCjw8IC9MZW5ndGggMTY5ID4+CnN0cmVhbQpCVCAvRjEgMjQgVGYgNzIgNzAwIFRkIDMwIFRMCihPd2xpbmsgUERGIHZpZXdlciBzYW1wbGUpIFRqIFQqCigpIFRqIFQqCihQYWdlIG9uZS4gVGhlIGdhdGUgdGFrZXMgYSBzY3JlZW5zaG90IG9mKSBUaiBUKgoodGhpcyBwYWdlIHRvIGNvbXBhcmUgYnVpbGQgd2l0aCBidWlsZC4pIFRqIFQqCkVUCmVuZHN0cmVhbQplbmRvYmoKNSAwIG9iago8PCAvVHlwZSAvUGFnZSAvUGFyZW50IDIgMCBSIC9NZWRpYUJveCBbMCAwIDYxMiA3OTJdIC9Db250ZW50cyA0IDAgUiAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSAzIDAgUiA+PiA+PiA+PgplbmRvYmoKNiAwIG9iago8PCAvTGVuZ3RoIDEwOSA+PgpzdHJlYW0KQlQgL0YxIDI0IFRmIDcyIDcwMCBUZCAzMCBUTAooU2Vjb25kIHBhZ2UpIFRqIFQqCigpIFRqIFQqCihDb250aW51b3VzIHZlcnRpY2FsIHBhZ2VzLCBzbyBib3RoIHNob3cuKSBUaiBUKgpFVAplbmRzdHJlYW0KZW5kb2JqCjcgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVkaWFCb3ggWzAgMCA2MTIgNzkyXSAvQ29udGVudHMgNiAwIFIgL1Jlc291cmNlcyA8PCAvRm9udCA8PCAvRjEgMyAwIFIgPj4gPj4gPj4KZW5kb2JqCnhyZWYKMCA4CjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAwOSAwMDAwMCBuIAowMDAwMDAwMDU4IDAwMDAwIG4gCjAwMDAwMDAxMjEgMDAwMDAgbiAKMDAwMDAwMDE5MSAwMDAwMCBuIAowMDAwMDAwNDExIDAwMDAwIG4gCjAwMDAwMDA1MzcgMDAwMDAgbiAKMDAwMDAwMDY5NyAwMDAwMCBuIAp0cmFpbGVyCjw8IC9TaXplIDggL1Jvb3QgMSAwIFIgPj4Kc3RhcnR4cmVmCjgyMwolJUVPRgo=") ?? Data())
        try? picData.write(to: pic)
        let picBytes = try? Data(contentsOf: pic)
        let notes = put("viewer/notes.txt", "owl notes\n")
        let bigRoot = base.appendingPathComponent("big")
        var draftTab: EditorWindowController?
        var stopFinishes = 0
        return [
            // astra-181
            sync {
                draftTab = app.open(draft)
                expect(draftTab != nil, "wave10 astra-181: draft.txt opens")
            },
            until("wave10 astra-181: draft.txt is read", timeout: 10) { draftTab?.text == "nothing here\n" },
            sync {
                guard let t = draftTab else { return }
                t.textView.insertText("owl ", replacementRange: NSRange(location: 0, length: 0))
                expect(t.text == "owl nothing here\n" && t.doc.isDirty, "wave10 astra-181: the tab has 'owl' only in its unsaved text", t.text.debugDescription)
                expect(read(draft) == "nothing here\n", "wave10 astra-181: …not on disk")
                fresh(unsavedRoot, "owl", "hoot")
                preview()
            },
            until("wave10 astra-181: the preview is ready", timeout: 10) { replacePreviewReady },
            sync {
                let files = panel.plan?.files.map(\.relativePath).sorted() ?? []
                expect(files == ["draft.txt", "saved.txt"], "wave10 astra-181: the preview includes the match only in the unsaved tab", "\(files)")
                expect(panel.plan?.files.first { $0.relativePath == "draft.txt" }?.disk == nil, "wave10 astra-181: …planned from the tab's text")
                panel.replaceAllButton.performClick(nil)
            },
            until("wave10 astra-181: Replace All lands", timeout: 10) { !ReplaceInFiles.writing && !panel.replacing && !panel.previewing },
            sync {
                expect(draftTab?.text == "hoot nothing here\n" && draftTab?.doc.isDirty == true,
                       "wave10 astra-181: Replace All edits the unsaved tab", draftTab?.text.debugDescription ?? "-")
                expect(read(draft) == "nothing here\n", "wave10 astra-181: …and not the file behind it")
                expect(read(unsavedRoot.appendingPathComponent("saved.txt")) == "hoot saved\n", "wave10 astra-181: the disk match is replaced")
            },
            // vm075-02: the only match anywhere is in an unsaved tab.
            sync {
                expect(!read(unsavedRoot.appendingPathComponent("saved.txt")).contains("owl"), "wave10 vm075-02: no file on disk matches")
                draftTab?.textView.insertText("owl ", replacementRange: NSRange(location: 0, length: 0))
                fresh(unsavedRoot, "owl", "hoot")
                preview()
            },
            until("wave10 vm075-02: the preview is ready", timeout: 10) { replacePreviewReady },
            sync {
                let files = panel.plan?.files.map(\.relativePath) ?? []
                expect(panel.previewing && files == ["draft.txt"], "wave10 vm075-02: the preview has the match that is only in the unsaved tab",
                       "\(files) \(panel.summary.stringValue)")
                panel.cancelPreview()
            },
            sync {
                fresh(unsavedRoot, "zebra", "horse")
                preview()
            },
            until("wave10 vm075-02: a search with no match ends", timeout: 10) { replacePreviewReady },
            sync {
                expect(!panel.previewing && panel.summary.stringValue == String(localized: "Nothing to replace."),
                       "wave10 vm075-02: with no match in the open tab either it says so", panel.summary.stringValue)
            },
            // astra-342
            sync {
                for k in 0..<400 { _ = put("big/f\(k).txt", String(repeating: "needle line\n", count: 200)) }
                fresh(bigRoot, "needle", "pin")
                stopFinishes = 0
                let previous = panel.onFinished
                panel.onFinished = { previous?(); stopFinishes += 1 }
                panel.previewReplace()
                expect(panel.running != nil, "wave10 astra-342: Preview Replace starts a search")
                panel.stopSearch()
            },
            until("wave10 astra-342: the stopped search ends", timeout: 10) { stopFinishes >= 1 && panel.running == nil },
            { next in DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { next() } },
            sync {
                expect(panel.running == nil && stopFinishes == 1, "wave10 astra-342: Stop during the search started by Preview Replace does not restart it",
                       "running=\(panel.running != nil) finishes=\(stopFinishes)")
                expect(panel.lastSummary?.cancelled == true, "wave10 astra-342: …the search stays stopped", "\(String(describing: panel.lastSummary))")
                expect(!panel.previewing, "wave10 astra-342: …and no preview is made")
                panel.onFinished = nil
            },
            // astra-518
            sync {
                _ = app.open(pic)
            },
            until("wave10 astra-518: report.pdf opens in a PDF viewer tab", timeout: 10) { app.pdfTabs.contains { $0.fileURL.lastPathComponent == "report.pdf" } },
            sync {
                fresh(viewerRoot, "owl", "hoot")
                preview()
            },
            until("wave10 astra-518: the preview is ready", timeout: 10) { replacePreviewReady },
            sync {
                let files = panel.plan?.files.map(\.relativePath) ?? []
                let skipped = panel.plan?.skipped.map { "\($0.relativePath):\($0.reason.rawValue)" } ?? []
                print("check: wave10 astra-518 preview files \(files) skipped \(skipped) results \(panel.results.map(\.relativePath))")
                expect(files == ["notes.txt"], "wave10 astra-518: the file open in a viewer tab is not planned", "\(files)")
                expect(skipped.contains("report.pdf:openInViewer"), "wave10 astra-518: …it is listed as skipped, open in a viewer tab", "\(skipped)")
                panel.replaceAllButton.performClick(nil)
            },
            until("wave10 astra-518: Replace All lands", timeout: 10) { !ReplaceInFiles.writing && !panel.replacing && !panel.previewing },
            sync {
                expect((try? Data(contentsOf: pic)) == picBytes, "wave10 astra-518: the viewer tab's file is untouched", read(pic).debugDescription)
                expect(read(notes) == "hoot notes\n", "wave10 astra-518: the text file is replaced")
            },
        ]
    }
}
