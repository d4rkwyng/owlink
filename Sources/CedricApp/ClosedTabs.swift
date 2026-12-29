import AppKit
import CedricCore

/// Hot close and File › Reopen Closed Tab (⇧⌘T). Closing a tab never
/// asks: a tab with unsaved text has that text written to its session
/// buffer first (synchronously, before the window goes), and the tab is
/// remembered in the session's closed-tabs list, so a crash right after
/// the close still keeps it. ⇧⌘T brings the newest one back, unsaved
/// changes and all. The list keeps `ClosedTabs.limit` tabs, dropping ones
/// without unsaved text first.
extension AppDelegate {
    private var sessionSaving: Bool { DevEnvironment.values["CEDRIC_NO_SESSION_SAVE"] != "1" }

    /// Whether this tab's text must be kept to reopen it (unsaved edits,
    /// or an untitled tab with text).
    private func needsBuffer(_ t: EditorWindowController) -> Bool {
        // A file that is gone (a hidden tab hears of it late) leaves this tab the only copy of its text.
        var missing = t.doc.missingOnDisk
        if !missing, let url = t.doc.fileURL { missing = !FileManager.default.fileExists(atPath: url.path) }
        return SessionBufferPolicy.keepsTextWhenClosing(isDirty: t.doc.isDirty, hasFile: t.doc.fileURL != nil,
                                                        isEmpty: (t.textView.textStorage?.length ?? 0) == 0, fileMissing: missing,
                                                        binaryBlocksSave: t.binaryBlocksSave)
    }

    /// Writes the tab's unsaved text to its buffer now (closing): false if
    /// that failed, and the caller asks the user as before.
    func keepTextForClose(_ t: EditorWindowController) -> Bool {
        guard needsBuffer(t) else { return true }
        let d = t.doc
        if !sessionSaving {
            keepClosedText(d.id, EditorDocument.bufferText(t.text, breaks: d.lineBreaks))
            return true
        }
        if d.sessionChangeCount == d.changeCount, FileManager.default.fileExists(atPath: store.bufferURL(d.id).path) { return true }
        let text = t.text, breaks = d.lineBreaks, id = d.id, store = self.store, filePath = d.fileURL?.path
        var failure: Error?
        sessionQueue.sync {
            do { try store.writeClosingBuffer(id, text: EditorDocument.bufferText(text, breaks: breaks), filePath: filePath) } catch { failure = error }
        }
        if let failure {
            FileHandle.standardError.write(Data("session: closing tab, buffer write failed: \(failure)\n".utf8))
            return false
        }
        d.sessionChangeCount = d.changeCount
        return true
    }

    /// The tab has closed (not by quitting): remember it, keep or delete
    /// its buffer, and save the session now.
    func rememberClosed(_ t: EditorWindowController, persist: Bool = true) {
        // Restored tabs not built yet (AppDelegate.restoreNextPending) are
        // built first, so the save below keeps them and their bookmarks.
        finishRestore()
        let d = t.doc
        let empty = (t.textView.textStorage?.length ?? 0) == 0
        // An empty untitled tab isn't worth remembering.
        if d.fileURL == nil && empty {
            store.removeBuffer(d.id)
            scheduleSessionSave()
            return
        }
        let keepText = needsBuffer(t)
        // A tab closed without windowShouldClose (programmatically): write now.
        if keepText, !keepTextForClose(t) {
            // Couldn't write it: keep it in memory at least, for this run.
            keepClosedText(d.id, EditorDocument.bufferText(t.text, breaks: d.lineBreaks))
        }
        if !keepText { store.removeBuffer(d.id) }
        // Kept for ⇧⌘T, but the file wasn't written: say so once (ClosedNotice.swift).
        if keepText, let url = d.fileURL, d.isDirty {
            let token = UUID()
            CloseNotice.tokens[d.id] = token
            noteClosedUnsaved(ClosedNoticeBinding(tabID: d.id, path: url.path, token: token), name: d.displayName)
        }
        let sel = t.primaryTextView.selectedRange()
        var entry = SessionTab(id: d.id, path: d.fileURL?.path, untitledName: d.fileURL == nil ? d.untitledName : nil,
                               hasBuffer: keepText, encoding: d.encoding, lineEnding: d.lineEnding,
                               language: d.languageIsManual ? d.language : nil,
                               selectionLocation: sel.location, selectionLength: sel.length, topLine: t.primaryTopLine,
                               fileModified: d.fileModified,
                               fileSize: d.diskStamp.size, fileID: d.diskStamp.identity,
                               fileChangeTime: d.diskStamp.changeTime, fileDigest: d.diskStamp.digest,
                               bookmarks: t.editing.bookmarks.isEmpty ? nil : t.editing.bookmarks.lines,
                               indentation: d.indentation, folds: t.sessionFolds, split: t.sessionSplit,
                               writing: t.sessionWriting, wordGoal: d.fileURL == nil ? t.editing.wordGoal : nil)
        d.noteFormat(in: &entry)
        entry.hintsOff = t.grammar.hintsOffHere ? true : nil
        let r = ClosedTabs.push(entry, onto: closedTabs, keeping: store.heldReopened)
        closedTabs = r.list
        for gone in r.dropped {
            dropClosedText(gone.id)
            if gone.hasBuffer { store.removeBuffer(gone.id) }
        }
        // Now, not in 1.5 s: the closed list must name the buffer before a
        // later save could prune it.
        if persist { saveSession() }
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        // The newest entry not passed over (an unreadable one, this run);
        // when all were, from the newest again.
        closedTabsPassedOver.formIntersection(closedTabs.map(\.id))
        if closedTabs.allSatisfy({ closedTabsPassedOver.contains($0.id) }) { closedTabsPassedOver = [] }
        guard let st = closedTabs.last(where: { !closedTabsPassedOver.contains($0.id) }) else { NSSound.beep(); return }
        closedTabsPassedOver.remove(st.id)
        if st.pdf != nil { closedTabs.removeAll { $0.id == st.id }; reopenClosedPDF(st); return }
        if st.image != nil || st.office != nil || st.certificate != nil || st.archive != nil || st.media != nil || st.model != nil { closedTabs.removeAll { $0.id == st.id }; reopenClosedViewer(st); return }
        // A restored tab for the same file may not be built yet: build them
        // all first, so the check below sees it and it isn't opened twice.
        finishRestore()
        // Its unsaved text: kept in memory (its close couldn't write it),
        // else its buffer. A buffer that is there but can't be read stays
        // where it is, held (never pruned), and so does the entry: the
        // tab isn't reopened without its text, nor its buffer let go.
        // `onDisk`: the text was read back from its buffer, so the buffer
        // holds it. Text kept in memory is not on disk: the next save
        // writes it (and quit checks it was).
        var text: String?
        var onDisk = false
        if let kept = closedTexts[st.id] {
            text = kept
        } else if st.hasBuffer {
            let read = store.readBufferResult(st.id)
            switch ClosedTabRestore.action(forBufferRead: read) {
            case .reopen(let t): text = t; onDisk = true; store.releaseBuffer(st.id)
            case .holdAndKeepEntry(let why):
                // Missing or unreadable: held and the entry kept, so a prune never
                // deletes the buffer if it comes back (astra-287).
                store.holdBuffer(st.id)
                closedTabsPassedOver.insert(st.id)
                let name = st.untitledName ?? st.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "Untitled")
                let older = closedTabs.contains { !closedTabsPassedOver.contains($0.id) }
                    ? " " + String(localized: "Reopen Closed Tab again brings back the tab closed before it.") : ""
                noteRecoveryProblem(String(localized: "Owlink couldn’t read the unsaved text of “\(name)” (\(why)), so it didn’t reopen it. It is kept as \(store.bufferURL(st.id).path) and stays in File › Reopen Closed Tab.") + older,
                                   buttons: read == .missing ? [(String(localized: "Remove from Reopen list"), { [weak self] in
                                       // Only this entry leaves the list; no buffer file is touched, nothing expires (astra-614).
                                       guard let self else { return }
                                       self.closedTabs = ClosedTabRestore.removeEntry(st.id, from: self.closedTabs).remaining
                                       self.closedTabsPassedOver.remove(st.id)
                                       self.dropClosedText(st.id)
                                       self.saveSession()
                                   })] : [])
                NSSound.beep()
                return
            }
        }
        closedTabs.removeAll { $0.id == st.id }
        dropClosedText(st.id)
        var url = st.path.map { URL(fileURLWithPath: $0) }
        if let u = url, let open = tabs.first(where: { $0.doc.fileURL?.standardizedFileURL == u.standardizedFileURL }) {
            guard text != nil else {
                // The file is open again already, nothing unsaved to bring back.
                open.window?.makeKeyAndOrderFront(nil)
                saveSession()
                return
            }
            // Open with other edits: bring the closed text back beside it, untitled, rather than drop either.
            url = nil
        }
        let openNames = tabs.filter { $0.doc.fileURL == nil }.map(\.doc.untitledName)
        var name = st.untitledName ?? st.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "Untitled")
        if url == nil, openNames.contains(name) {
            name = st.namedLikeFile == true ? UntitledNames.next(open: openNames, file: name) : UntitledNames.next(open: openNames, base: name)
        }
        let doc = EditorDocument(id: st.id, fileURL: url, untitledName: name)
        doc.indentation = st.indentation
        let fromBuffer = text != nil
        if text == nil, let url, let r = try? EditorDocument.reread(url, encoding: st.encoding, chosen: st.encodingChosen == true) {
            let (d, mod) = (r.decoded, r.stamp)
            doc.apply(d)
            doc.noteDisk(mod)
            text = d.text
        } else if text != nil {
            doc.encoding = st.encoding
            doc.lineEnding = st.lineEnding
            // A stamp from before 0.7.5 (no change time): ⌘S asks if the
            // file was touched since the session was saved or the tab closed.
            doc.noteDisk(url.map { DiskStamp.restored(st.diskStamp, for: $0, knownAt: st.fileKnownAt ?? st.closed) } ?? st.diskStamp)
        }
        if fromBuffer { text = doc.restoreFormat(st, buffer: text) } else { _ = doc.restoreFormat(st, buffer: nil) }
        guard let body = text else {
            // The file has gone and there was no unsaved text.
            NSSound.beep()
            saveSession()
            return
        }
        if let l = st.language {
            doc.languageChoice.choose(l)
        } else if let url {
            doc.languageChoice = .forFile(named: url.lastPathComponent, content: body)
        } else if doc.namedLikeFile {
            doc.languageChoice = .forFile(named: doc.untitledName, content: body)
        } else {
            doc.languageChoice = .untitled(content: body)
        }
        // Unsaved before the window is shown: showing it makes it key, and a tab
        // still clean then reloads a changed file and drops the recovered text.
        let unsaved = ClosedTabRestore.isUnsavedWhenShown(hasBuffer: st.hasBuffer, pathGone: url == nil && st.path != nil)
        if unsaved { doc.markDirtyFromSession() }
        let tab = makeTab(doc, text: body)
        if st.hintsOff == true { tab.grammar.hintsOffHere = true }
        // Open again: journaled before anything else is written for it, so
        // a crash before the next commit can't leave it on the closed list
        // under its old closing date (SessionStore.noteReopened).
        // If that write fails, the last commit still lists it closed under
        // its old date until a commit works: the tab says so, with Save As.
        if sessionSaving {
            let store = self.store, id = st.id, detached = url == nil && st.path != nil
            var failure: Error?
            sessionQueue.sync {
                do { try store.noteReopened(id, detached: detached) } catch { failure = error }
            }
            if let failure {
                FileHandle.standardError.write(Data("session: reopened tab not journaled: \(failure)\n".utf8))
                tab.showNotice(String(localized: "Owlink couldn’t record that “\(name)” was reopened (\(failure.localizedDescription)). Until its session is saved again, a crash could put it back in File › Reopen Closed Tab. Save it with File › Save As… to keep it."),
                               buttons: [(String(localized: "Save As…"), { [weak tab] in _ = tab?.saveAs() })])
            }
        }
        if let goal = st.wordGoal { tab.editing.wordGoal = goal }
        if let w = st.writing, !w.isOff { tab.setWriting(w) }
        // The buffer on disk already holds this text (read back from it).
        if unsaved, sessionSaving, onDisk { doc.sessionChangeCount = doc.changeCount }
        let len = (body as NSString).length
        let loc = min(st.selectionLocation, len)
        tab.textView.setSelectedRange(NSRange(location: loc, length: min(st.selectionLength, len - loc)))
        if let marks = st.bookmarks {
            tab.editing.bookmarks = Bookmarks(marks)
            tab.editing.bookmarks.clamp(lineCount: tab.lineIndex.lineCount)
        }
        tab.updateTitle()
        let top = st.topLine
        DispatchQueue.main.async { tab.scrollToLine(top, in: tab.primaryPane) }
        if let folds = st.folds(fromBuffer: fromBuffer, file: doc.diskStamp) { tab.restoreFolds(folds) }
        if let sp = st.split { tab.restoreSplit(sp) }
        saveSession()
    }
}
