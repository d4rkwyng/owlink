import AppKit
import CedricCore

/// A value passed into a @Sendable callback that is only used back on the
/// main queue.
struct MainBox<T>: @unchecked Sendable { let value: T }

/// A weak reference for a @Sendable callback delivered on the main queue.
final class WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ v: T) { value = v }
}

/// The number of the latest request, also readable on a worker queue: a
/// queued query that is no longer the latest skips its work (`isLatest`),
/// so obsolete keystrokes don't hold up the newest one.
final class LatestRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0, skips = 0
    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return n }
        set { lock.lock(); n = newValue; lock.unlock() }
    }
    /// Requests skipped because a newer one came (the checks).
    var skipped: Int { lock.lock(); defer { lock.unlock() }; return skips }
    /// Whether `token` is still the latest; counts a skip when not.
    func isLatest(_ token: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if n == token { return true }
        skips += 1
        return false
    }
}

// MARK: - App: Open Recent, text tools, Find in Files, Compare, Follow

extension AppDelegate: NSMenuDelegate {
    // MARK: Open Recent

    static let recentMenuTitle = String(localized: "Open Recent")

    /// The recent-documents list (NSDocumentController's: the same list
    /// the Dock menu and Finder show), files that still exist. Stats each
    /// file, so it stays off the save path (astra-190).
    var recentURLs: [URL] {
        NSDocumentController.shared.recentDocumentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func noteRecent(_ url: URL) {
        // A copy that goes when its tab closes (ZipItemCopies).
        if zipCopies.isCopy(url) { return }
        guard AfterFirstFrame.passed else {
            // Opening a file at launch: not on the way to the first frame.
            AfterFirstFrame.run { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
            scheduleRecentMenuRebuild()
            return
        }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        rebuildRecentMenu()
    }

    /// At launch: rebuilds the menu once, after the first frame (each item
    /// asks LaunchServices for an icon). Later: now.
    func scheduleRecentMenuRebuild() {
        guard !AfterFirstFrame.passed else { rebuildRecentMenu(); return }
        guard !recentRebuildScheduled else { return }
        recentRebuildScheduled = true
        AfterFirstFrame.run { [weak self] in
            self?.recentRebuildScheduled = false
            self?.rebuildRecentMenu()
        }
    }

    var recentMenu: NSMenu? {
        NSApp.mainMenu?.items.first { $0.submenu?.title == String(localized: "File") }?
            .submenu?.items.first { $0.title == Self.recentMenuTitle }?.submenu
    }

    /// Rebuilt whenever the list changes (and before the menu opens), so
    /// the ⌥⌘1…⌥⌘9 key equivalents always match the list.
    ///
    /// Every save notes its file here, and checking that each recent file
    /// still exists (and fetching its icon) waits on the volume it is on:
    /// a stalled network share in the list froze the save of an unrelated
    /// local file (astra-190). So the main thread only reads the list and
    /// fills the menu from what the last check found; the checks and icons
    /// run on a background queue, and the menu is filled again when they finish.
    func rebuildRecentMenu() {
        guard let menu = recentMenu else { return }
        menu.delegate = self
        let urls = NSDocumentController.shared.recentDocumentURLs
        fillRecentMenu(menu, urls: urls.filter { RecentMenuLookups.shared.missing[$0.path] != true })
        RecentMenuLookups.shared.look(up: urls) { [weak self] in self?.applyRecentLookups(urls) }
    }

    /// The background check of the list finished: fill the menu again if the
    /// list is still that one.
    private func applyRecentLookups(_ urls: [URL]) {
        guard let menu = recentMenu, NSDocumentController.shared.recentDocumentURLs == urls else { return }
        fillRecentMenu(menu, urls: urls.filter { RecentMenuLookups.shared.missing[$0.path] != true })
    }

    private func fillRecentMenu(_ menu: NSMenu, urls: [URL]) {
        menu.removeAllItems()
        let titles = RecentTitles.titles(urls)
        for (i, url) in urls.enumerated() {
            let it = item(titles[i], #selector(openRecentItem(_:)), i < 9 ? "\(i + 1)" : "", [.command, .option],
                          represented: url)
            it.toolTip = url.path
            it.image = RecentMenuLookups.shared.icons[url.path]
            menu.addItem(it)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item(String(localized: "Clear Menu"), #selector(clearRecentMenu(_:))))
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu { rebuildRecentMenu() }
    }

    @objc func openRecentItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openFromOutside([url])
    }

    @objc func clearRecentMenu(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(sender)
        rebuildRecentMenu()
    }

    // MARK: Text tools

    @objc func explainRegexMenu(_ sender: Any?) { currentTab?.explainRegexSelection() }
    @objc func decodeSelectionMenu(_ sender: Any?) { currentTab?.decodeSelection() }
    @objc func findTodosMenu(_ sender: Any?) { currentTab?.showTodos() }

    @objc func textToolMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tool = TextTool(rawValue: raw) else { return }
        currentTab?.applyTextTool(tool)
    }

    // MARK: Find in Files

    @objc func findInFilesMenu(_ sender: Any?) {
        showFindInFiles(replace: false)
    }

    /// Opens (or moves here) the Find in Files panel; `replace`: in replace
    /// mode (Edit › Replace in Files…), else it keeps its mode.
    func showFindInFiles(replace: Bool) {
        let panel = findInFiles ?? FindInFilesPanel()
        findInFiles = panel
        panel.onOpen = { [weak self] result in self?.openResult(result) }
        panel.onClose = { [weak self] in self?.hideFindInFiles() }
        panel.onReplace = { [weak self] plan, progress, done in
            guard let self else { done(""); return }
            self.applyReplace(plan, progress: progress, done: done)
        }
        panel.onUndo = { [weak self] progress, done in
            guard let self else { done(""); return }
            self.undoLastReplace(progress: progress, done: done)
        }
        panel.canUndo = { ReplaceInFiles.last != nil && !ReplaceInFiles.writing }
        panel.buffers = { [weak self] urls in self?.openBuffers(for: urls) ?? [:] }
        panel.openTabFiles = { [weak self] in self?.openTextTabFiles() ?? [] }
        panel.viewerFiles = { [weak self] in self?.viewerTabs.map(\.fileURL) ?? [] }
        if replace { panel.replaceMode = true }
        guard let tab = currentTab ?? tabs.last else { return }
        // A replace preview keeps the fields it was made from, from the moment
        // it starts being prepared (astra-688: the Find field was filled with
        // the selection during "Preparing preview…", so Replace All replaced
        // another query than the one the field showed).
        if panel.mayChangeFields {
            // The open folder (sidebar), else the tab's file's folder.
            if let dir = FolderSidebar.shared?.rootURL ?? tab.doc.fileURL?.deletingLastPathComponent() {
                panel.showFolder(dir.path)
            } else if panel.folderField.stringValue.isEmpty {
                panel.folderField.stringValue = FileManager.default.homeDirectoryForCurrentUser.path
            }
            let sel = tab.textView.selectedRange()
            if sel.length > 0, sel.length < 200 {
                panel.queryField.stringValue = (tab.text as NSString).substring(with: sel)
            }
        }
        panel.updateReplaceControls()
        panel.isShown = true
        tab.dockSidePanel(panel)
        tab.window?.makeFirstResponder(panel.queryField)
        panel.queryField.selectText(nil)
    }

    func hideFindInFiles() {
        guard let p = findInFiles else { return }
        p.cancel()
        p.isShown = false
        let split = p.superview as? NSSplitView
        p.removeFromSuperview()
        // The editor gets the panel's room back, not the folder sidebar.
        FolderSidebar.keepWidth(in: split)
        if let t = currentTab { t.window?.makeFirstResponder(t.textView) }
    }

    func openResult(_ r: FileSearchResult) {
        guard let tab = open(r.url) else { return }
        // Keep the results beside the file they lead to.
        if let p = findInFiles, p.isShown { tab.dockSidePanel(p) }
        tab.goToLine(r.line, column: r.column)
        // The whole match when the result carries it (several lines, or past the snippet).
        if let length = r.primaryRange?.length ?? r.ranges.first?.length {
            let start = tab.lineIndex.starts[max(0, min(r.line - 1, tab.lineIndex.lineCount - 1))]
            let range = NSRange(location: start + r.column - 1, length: length)
            // Not over other text, when the file changed since the search.
            if r.isStill(at: range, in: tab.textView.string as NSString) {
                tab.textView.setSelectedRange(range)
                tab.textView.showFindIndicator(for: range)
            }
        }
        tab.window?.makeFirstResponder(tab.textView)
    }

    // MARK: Compare

    @objc func compareWithMenu(_ sender: Any?) {
        guard let tab = currentTab, let window = tab.window else { return }
        // A binary file in the hex view has no text here: it compared as an empty file.
        let others = tabs.filter { $0 !== tab && $0.hexPane == nil }
        let a = NSAlert()
        a.messageText = String(localized: "Compare “\(tab.doc.displayName)” With")
        a.informativeText = String(localized: "Shows the two files side by side, line by line. Read-only.")
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        for t in others {
            pop.addItem(withTitle: t.doc.displayName)
            pop.lastItem?.representedObject = t
            pop.lastItem?.toolTip = t.doc.fileURL?.path
        }
        // Any other file: picked in a panel once Compare is pressed.
        if !others.isEmpty { pop.menu?.addItem(.separator()) }
        pop.addItem(withTitle: String(localized: "Choose File…"))
        let chooseIndex = pop.numberOfItems - 1
        // Default: the tab that was selected before this one.
        let previous = NSApp.orderedWindows.lazy.compactMap { w in others.first { $0.window === w } }.first
        if let previous, let i = others.firstIndex(where: { $0 === previous }) { pop.selectItem(at: i) } else { pop.selectItem(at: chooseIndex) }
        a.accessoryView = pop
        a.addButton(withTitle: String(localized: "Compare"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            if let other = pop.selectedItem?.representedObject as? EditorWindowController {
                self?.showCompare(tab, other)
            } else {
                self?.chooseFileToCompare(with: tab)
            }
        }
    }

    /// Choose File…: an open panel (after the alert's sheet has gone), then the comparison.
    private func chooseFileToCompare(with tab: EditorWindowController) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose the file to compare with “\(tab.doc.displayName)”.")
        panel.directoryURL = tab.doc.fileURL?.deletingLastPathComponent()
        guard let window = tab.window else { return }
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            self?.compare(tab, withFileAt: url)
        }
    }

    /// The tab's text against a file on disk, read as the editor would open it.
    /// The file is read and diffed off the main thread (astra-583: a large
    /// file blocked every window); the tab's subtitle says so meanwhile.
    func compare(_ tab: EditorWindowController, withFileAt url: URL) {
        // Keyed by the document's id, which never repeats, not the tab's address.
        let key = tab.doc.id
        let reading = String(localized: "Reading “\(url.lastPathComponent)” to compare…")
        let ticket = compareJobs.begin(key: key, subtitle: tab.window?.subtitle ?? "", reading: reading)
        tab.window?.subtitle = reading
        let name = url.lastPathComponent
        let app = WeakRef(self), tabRef = WeakRef(tab)
        let registry = compareJobs
        let job = FileCompare.prepareInBackground(leftText: tab.text, read: {
            try EditorDocument.read(url, forOpen: true).0
        }) { outcome in
            MainActor.assumeIsolated {
                guard let tab = tabRef.value else { _ = registry.finish(ticket, current: ""); return }
                // Put the subtitle back only if it still reads this compare's
                // own text (Follow may have taken it over meanwhile).
                let before = registry.finish(ticket, current: tab.window?.subtitle ?? "")
                if let before { tab.window?.subtitle = before }
                switch outcome {
                case .failed(let error): tab.showError(error)
                case .cancelled: break
                case .binary:
                    let a = NSAlert()
                    a.messageText = String(localized: "“\(name)” is a binary file.")
                    a.informativeText = String(localized: "Only text files can be compared.")
                    if let w = tab.window { a.beginSheetModal(for: w) } else { a.runModal() }
                case .ready(let prepared):
                    app.value?.showCompare(host: tab, leftName: tab.doc.displayName, rightName: name, prepared: prepared)
                }
            }
        }
        compareJobs.attach(job, to: ticket)
    }

    func showCompare(_ left: EditorWindowController, _ right: EditorWindowController) {
        // Diffed off the main thread, as with a file on disk (astra-617).
        let text = right.text
        compareInBackground(host: left, leftName: left.doc.displayName, leftText: left.text,
                            rightName: right.doc.displayName, read: { FileCompare.textOnly(text) })
    }

    // MARK: Follow

    @objc func followFileMenu(_ sender: Any?) { currentTab?.toggleFollow() }

    func validateToolItem(_ item: NSMenuItem) -> Bool {
        let tab = currentTab
        switch item.action {
        case #selector(textToolMenu(_:)): return tab?.tail == nil && tab?.textView.isEditable == true
        case #selector(compareWithMenu(_:)): return tab != nil && tab?.hexPane == nil
        case #selector(followFileMenu(_:)):
            item.state = tab?.tail != nil ? .on : .off
            return tab?.doc.fileURL != nil
        case #selector(clearRecentMenu(_:)): return !NSDocumentController.shared.recentDocumentURLs.isEmpty
        default: return true
        }
    }
}

// MARK: - Tab: text tools, side panel, follow

extension EditorWindowController {
    /// Applies a text tool to the selection, or the whole document if
    /// nothing is selected, as one undo step. Line tools widen a partial
    /// selection to whole lines.
    func applyTextTool(_ tool: TextTool) {
        guard textView.textStorage != nil, textView.isEditable else { NSSound.beep(); return }
        let ns = textView.string as NSString
        var range = textView.selectedRange()
        let hadSelection = range.length > 0
        // `ns` bridges the live storage string: take the length now, before the edit.
        let wholeDocument = !tool.isParagraphBased && (range.length == 0 || range.length == ns.length)
        if tool.isParagraphBased {
            // The paragraph at the caret, or every paragraph a selection touches: never the whole document.
            guard let paragraphs = HardWrap.paragraphRange(for: range, in: ns) else { NSSound.beep(); return }
            range = paragraphs
        } else if range.length == 0 {
            range = NSRange(location: 0, length: ns.length)
        } else if tool.isLineBased {
            range = TextTools.wholeLines(range, in: ns)
        }
        let input = ns.substring(with: range)
        let output: String
        do {
            output = try TextTools.apply(tool, to: input, columns: Settings.shared.readableColumns)
        } catch {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = String(localized: "\(tool.displayName) failed")
            a.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if let window { a.beginSheetModal(for: window) } else { a.runModal() }
            return
        }
        guard output != input else { return }
        let edit = tool.isParagraphBased ? HardWrap.changedLines(at: range.location, from: input, to: output) : (range, output)
        replaceAsOneStep(edit.0, with: edit.1, actionName: tool.displayName)
        let newRange = NSRange(location: range.location, length: (output as NSString).length)
        if tool.isParagraphBased, !hadSelection {
            // The caret ends the paragraph, as Emacs's M-q does (before its final newline).
            let end = newRange.location + newRange.length - (output.hasSuffix("\n") ? 1 : 0)
            textView.setSelectedRange(NSRange(location: max(end, newRange.location), length: 0))
        } else {
            textView.setSelectedRange(wholeDocument ? NSRange(location: 0, length: 0) : newRange)
        }
        colorizer.scheduleViewport()
    }

    /// Puts the Find in Files panel at the right of this tab's split view.
    func dockSidePanel(_ panel: NSView) {
        guard panel.superview !== split else { return }
        panel.removeFromSuperview()
        split.addArrangedSubview(panel)
        split.adjustSubviews()
        // A folder sidebar keeps its width; the panes right of it share the rest.
        FolderSidebar.keepWidth(in: split)
        // The divider just before the panel (found by identity: other panes
        // may dock in the split too), placed in the room right of the pane
        // before it, so a sidebar on the left doesn't leave the editor 0 wide.
        let w = split.bounds.width
        if w > 0, let i = split.arrangedSubviews.firstIndex(of: panel), i > 0 {
            let left = split.arrangedSubviews[i - 1].frame.minX
            let room = w - left
            split.setPosition(left + max(room * 0.45, room - 460), ofDividerAt: i - 1)
        }
    }

    // MARK: Follow File

    var isFollowing: Bool { tail != nil }

    func showFollowStopped(_ why: FollowStop) {
        let bar = noticeBar(\.followStoppedBar, symbol: "info.circle")
        bar.show(why.message, buttons: [(String(localized: "OK"), { [weak bar] in bar?.isHidden = true })])
        bar.setAccessibilityLabel(bar.label.stringValue)
        bar.isHidden = false
    }

    /// Stops following (no catch-up read: the caller does that when it wants one).
    func stopFollow() {
        guard let t = tail else { return }
        t.stop()
        tail = nil
        // Typing comes back only as far as the file and the binary state allow
        // (a held or read-only binary tab stays read-only until Allow Editing).
        setEditable(editableApartFromFile)
        window?.subtitle = ""
        recheckWriteAccess()
    }

    /// The one Follow File rule (FileTail.stillValid), asked before the tab's
    /// file, encoding or read-only state changes: Follow stops if the tail
    /// would no longer match the tab, never after the change. `rereads`: the
    /// change re-reads the whole file (Reopen with Encoding), which a running
    /// tail can't share. A catch-up read follows once the change is done.
    /// The user is told why (a bar, as the other file notices: FileNotices.swift),
    /// so a stop doesn't look like Follow broke.
    func enforceFollowRule(url: URL? = nil, encoding: TextEncoding? = nil, editable: Bool = false, rereads: Bool = false,
                           encodingChange: FollowStop = .reopenedInEncoding) {
        guard let t = tail else { return }
        let now = FollowBasis(url: url ?? doc.fileURL ?? t.url, encoding: encoding ?? doc.encoding, editable: editable)
        let reason = t.stopReason(for: now, urlChange: followURLChange, encodingChange: encodingChange)
        guard rereads || reason != nil else { return }
        stopFollow()
        showFollowStopped(reason ?? encodingChange)
        // After the change has landed (a Save As has not yet noted the new
        // file's stamp when the URL is set).
        DispatchQueue.main.async { [weak self] in self?.reloadIfChangedOnDisk(inBackground: true) }
    }

    func toggleFollow() {
        if tail != nil {
            stopFollow()
            // The tab's stamp counts only the bytes Follow showed: bytes it
            // held back (half a character, a trailing CR) or never got to
            // show differ from it, so ⌘S asks rather than writing over
            // them. Catch up off the main thread (a big live log): a clean
            // tab reloads when the read is done; a file that can't be read
            // shows the "Changed on disk" bar.
            reloadIfChangedOnDisk(inBackground: true)
            return
        }
        guard let url = doc.fileURL else { NSSound.beep(); return }
        // A binary property list is not a log: Follow would show its raw bytes as text.
        if PlistFile.hasMagic(url) {
            let a = NSAlert()
            a.messageText = String(localized: "“\(doc.displayName)” is a binary property list.")
            a.informativeText = String(localized: "Follow File is for text files that grow, such as logs.")
            if let w = window { a.beginSheetModal(for: w) } else { a.runModal() }
            return
        }
        if doc.isDirty {
            let a = NSAlert()
            a.messageText = String(localized: "Follow “\(doc.displayName)”?")
            a.informativeText = String(localized: "Following shows the file as it is on disk; your unsaved changes in this tab will be lost.")
            a.addButton(withTitle: String(localized: "Follow"))
            a.addButton(withTitle: String(localized: "Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        // The stamp from the descriptor the bytes are read through, taken
        // before reading: never that of a file put in its place after.
        let data: Data, stamp: DiskStamp
        do { (data, stamp) = try FileTail.readStamped(url) } catch { showError(error); return }
        // The tail's own decode: a UTF-16 character cut in half at the end
        // (the writer still busy) is left for the first append, which
        // starts from `used`. Not text: the tab, its edits and its stamp
        // stay as they were and Follow doesn't start.
        guard let (d, used, shownBytes) = FileTail.decodeShown(data, as: doc.encoding) else {
            showError(EditorDocument.LoadError.notText(url))
            return
        }
        doc.apply(d)
        setText(d.text)
        doc.markSaved()
        // Stamped as the bytes shown, not the whole file: a half character
        // left for the first append isn't in this tab's text.
        var shownStamp = stamp.showing(UInt64(used))
        shownStamp.digest = shownBytes.digest
        doc.noteDisk(shownStamp)
        updateTitle()
        setEditable(false)
        // setText dropped the cards proposed against the editable buffer;
        // refresh any still up so none shows Apply on a read-only tab.
        if owlChat?.hasProposals == true { owlChat?.refreshCards() }
        window?.subtitle = String(localized: "Following")
        scrollToBottom()
        let me = WeakRef(self)
        // From the read shown: a file put in its place before the tail
        // watches is a reset, not an append to this text.
        // The bytes left out (a held CR, half a character) are read: a
        // file cut below them is a reset.
        let t = FileTail(url: url, encoding: doc.encoding, offset: UInt64(used), held: UInt64(data.count - used),
                         startedFrom: stamp, started: shownBytes,
                         lineEnding: d.lineEnding) { (e: FileTail.Event, shown: FileTail.Shown) in
            MainActor.assumeIsolated { me.value?.tailEvent(e, shown: shown) }
        }
        tail = t
        t.start()
        onChange?(self)
    }

    var isScrolledToBottom: Bool {
        let clip = scrollView.contentView
        let lineHeight = editorFont.boundingRectForFont.height
        return clip.bounds.maxY >= textView.frame.maxY - lineHeight
    }

    /// `shown`: what the text now stands for, as the tail read it: the
    /// stamp of those bytes (FileTail.Shown.stamp; not the path's stamp
    /// now, which may be a file put there after the read), and their line
    /// breaks, so a save after Follow stops writes each as the file has it.
    func tailEvent(_ e: FileTail.Event, shown: FileTail.Shown) {
        guard tail != nil, let storage = textView.textStorage else { return }
        let atBottom = isScrolledToBottom
        switch e {
        case .appended(let s):
            // Not a user edit (no didChangeText): the tab stays clean, the
            // line index and colouring update from the storage edit.
            let before = (ending: doc.lineEnding, mixed: doc.mixedLineEndings)
            let at = storage.length
            let revision = doc.textRevision
            storage.beginEditing()
            storage.append(NSAttributedString(string: s, attributes: baseAttributes()))
            storage.endEditing()
            doc.noteFollowedAppend(since: revision)
            // Its breaks of another kind than the text's most common one.
            if let odd = shown.lineBreaks { doc.appendFollowedBreaks(odd, at: at) }
            // The mixed-endings notice follows the breaks (0.5.4 QA review
            // 3: it kept saying what the text was before the append).
            if doc.lineEnding != before.ending || doc.mixedLineEndings != before.mixed {
                refreshFileNotices()
            } else {
                refreshLineEndingNoticeIfChanged()
            }
            // Nor words written today: the next count is a new baseline (astra-332).
            editing.dailyArm &+= 1
            (NSApp.delegate as? AppDelegate)?.dailyWords.beginBaseline(key: doc.id.uuidString)
            // A followed log can grow past the auto-review cap.
            updateAutoReviewCap(newText: false)
        case .reset(let s):
            // The new content's own line endings, never the previous file's
            // (a rotation): set before the text, which they describe.
            if let le = shown.lineEnding { doc.lineEnding = le }
            doc.lineBreaks = shown.lineBreaks
            // And its own encoding: UTF-8 with a BOM or without, as the
            // new file has it (FileTail.Shown.encoding), so a save after
            // Follow stops neither adds the old file's BOM nor drops its own.
            if let enc = shown.encoding { doc.encoding = enc }
            setText(s)
        }
        // A reset drops cards inside setText. An append is not a user edit,
        // so nothing else refreshes them: Apply would stay enabled on a
        // read-only tab until the next keystroke.
        if owlChat?.hasProposals == true { owlChat?.refreshCards() }
        textView.undoManager?.removeAllActions()
        doc.markSaved()
        doc.noteDisk(shown.stamp)
        setGuttersNeedDisplay()
        updateStatus()
        recountFollowed()
        if atBottom {
            scrollToBottom()
            // Once more after TextKit 2 has re-estimated the heights.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                if self?.tail != nil { self?.scrollToBottom() }
            }
        }
        trace("tail: \(e) atBottom=\(atBottom)")
    }

    /// Scrolls to the last line; repeats while TextKit 2 refines its
    /// height estimates (as `reveal` does).
    func scrollToBottom() {
        let len = (textView.string as NSString).length
        guard let tlm = textView.textLayoutManager, let r = textView.textRange(for: NSRange(location: len, length: 0)) else {
            textView.scrollToEndOfDocument(nil)
            return
        }
        for _ in 0..<10 {
            tlm.ensureLayout(for: r)
            let y = max(0, textView.frame.height - scrollView.contentView.bounds.height)
            if abs(scrollView.contentView.bounds.minY - y) < 1 { break }
            textView.scroll(NSPoint(x: 0, y: y))
            tlm.textViewportLayoutController.layoutViewport()
        }
        colorizer.scheduleViewport()
        setGuttersNeedDisplay()
    }
}

// MARK: - Tab: left panel (folder sidebar)

extension EditorWindowController {
    /// Puts a panel (the folder sidebar) at the left of this tab's split
    /// view, at index 0, `width` wide. It holds its width when the window
    /// resizes; the editor (and a docked preview) take the change.
    func dockLeftPanel(_ panel: NSView, width: CGFloat) {
        guard panel.superview !== split else { return }
        panel.removeFromSuperview()
        split.insertArrangedSubview(panel, at: 0)
        split.adjustSubviews()
        split.setHoldingPriority(.init(260), forSubviewAt: 0)
        let w = split.bounds.width
        if w > 0 { split.setPosition(min(width, w * 0.5), ofDividerAt: 0) }
    }
}

/// What the Open Recent menu learned about its files off the main thread
/// (astra-190): which are gone, and their icons. A lookup stuck on a
/// stalled volume holds only this queue.
@MainActor
final class RecentMenuLookups {
    static let shared = RecentMenuLookups()
    private(set) var missing: [String: Bool] = [:]
    private(set) var icons: [String: NSImage] = [:]
    private let queue = DispatchQueue(label: "owlink.recent-menu", qos: .utility)
    private var running = false
    private var pending: ([URL], @MainActor () -> Void)?

    func look(up urls: [URL], done: @escaping @MainActor () -> Void) {
        if running {
            // One more pass after this one, with the newest list.
            pending = (urls, done)
            return
        }
        running = true
        let paths = urls.map(\.path)
        queue.async {
            var missing: [String: Bool] = [:]
            var icons: [String: NSImage] = [:]
            for path in paths {
                let exists = FileManager.default.fileExists(atPath: path)
                missing[path] = !exists
                if exists {
                    let icon = NSWorkspace.shared.icon(forFile: path)
                    icon.size = NSSize(width: 16, height: 16)
                    icons[path] = icon
                }
            }
            let found = missing, foundIcons = icons
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.missing = found
                    self.icons = foundIcons
                    self.running = false
                    done()
                    if let (nextURLs, next) = self.pending {
                        self.pending = nil
                        self.look(up: nextURLs, done: next)
                    }
                }
            }
        }
    }
}
