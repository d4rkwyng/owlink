import AppKit
import CedricCore

/// A slim bar above the editor: a message and a few buttons (the
/// "Changed on disk" bar, the closed-tab "not saved" notice). Built only
/// when first needed.
final class NoticeBar: NSView {
    let label = NSTextField(labelWithString: "")
    private(set) var buttons: [NSButton] = []
    private var actions: [() -> Void] = []
    private let row = NSStackView()

    init(symbol: String) {
        super.init(frame: .zero)
        clipsToBounds = true
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemOrange
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        row.setViews([icon, label, spacer], in: .leading)
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Replaces the message and the buttons.
    func show(_ text: String, buttons titles: [(String, () -> Void)]) {
        label.stringValue = text
        label.toolTip = text
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        actions = titles.map(\.1)
        for (i, (title, _)) in titles.enumerated() {
            let b = NSButton(title: title, target: self, action: #selector(pressed(_:)))
            b.controlSize = .small
            b.bezelStyle = .rounded
            b.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            b.tag = i
            row.addArrangedSubview(b)
            buttons.append(b)
        }
        isHidden = false
    }

    func button(_ title: String) -> NSButton? { buttons.first { $0.title == title } }

    @objc private func pressed(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        // Since macOS 14 views don't clip to their bounds: fill only our part.
        dirtyRect.intersection(bounds).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

/// Saving over changes on disk, and noticing them. ⌘S first compares
/// the file on disk with what this tab last read or wrote (DiskCheck: date,
/// size and identity, and the bytes when only its change time moved); if it changed, a sheet (worded by DiskConflict: never
/// "another app" when Owlink knows it changed the file itself) asks:
/// Keep What’s in This Tab, Reload from Disk (one undoable edit) or Compare. When a window becomes key
/// (or the app active), a tab with unsaved edits whose file changed shows
/// the "Changed on disk" bar; a tab without edits reloads, as before.
/// Nothing is ever dropped silently. Works with the owl on or off.
extension EditorWindowController {
    /// Whether `url` changed on disk since this tab read or saved it.
    func fileChangedOnDisk(_ url: URL) -> Bool {
        guard url == doc.fileURL else { return false }
        return DiskCheck.run(known: doc.diskStamp, at: url, for: .look).status == .changed
    }

    static var conflictKeep: String { DiskConflict.keepTitle }
    static var conflictReload: String { DiskConflict.reloadTitle }
    static var conflictCompare: String { DiskConflict.compareTitle }

    /// What Owlink knows about the change to `url` (DiskConflict.Cause).
    func diskConflictCause(_ url: URL) -> DiskConflict.Cause {
        let std = url.standardizedFileURL
        let others = (NSApp.delegate as? AppDelegate)?.tabs
            .filter { $0 !== self && $0.doc.fileURL?.standardizedFileURL == std }
            .compactMap { $0.doc.lastSavedStamp } ?? []
        return DiskConflict.cause(known: doc.diskStamp, lastSaved: doc.lastSavedStamp, failedSave: doc.failedSaveStamp,
                                  otherTabsSaved: others, current: DiskStamp.of(url))
    }

    /// The ⌘S conflict sheet. Keep (first, destructive) never takes
    /// Return; Cancel takes Escape.
    func askSaveConflict(_ url: URL) {
        guard let window else { return }
        guard window.attachedSheet == nil else { NSSound.beep(); return }
        // The file this sheet asks about: Keep writes over this one, not over
        // whatever is there when the button is clicked.
        if let shown = DiskCheck.snapshotWithoutBigRead(url) { askSaveConflict(url, shown: shown); return }
        checkOffMain(url, saves: false, read: { DiskCheck.snapshot(url, maxBytes: .max, progress: $0) }, cancelled: {},
                     stale: { [weak self] in _ = self?.save() },
                     done: { [weak self] shown in self?.askSaveConflict(url, shown: shown) })
    }

    private func askSaveConflict(_ url: URL, shown: DiskStamp) {
        guard let window else { return }
        guard window.attachedSheet == nil else { NSSound.beep(); return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = DiskConflict.message(name: doc.displayName)
        a.informativeText = DiskConflict.detail(diskConflictCause(url))
        a.addButton(withTitle: Self.conflictKeep)
        a.addButton(withTitle: Self.conflictReload)
        a.addButton(withTitle: Self.conflictCompare)
        a.addButton(withTitle: String(localized: "Cancel"))
        a.buttons[0].hasDestructiveAction = true
        a.beginSheetModal(for: window) { r in
            // After the sheet has gone: what follows may ask again (the file
            // changed once more, or no copy could be made), and a window
            // still showing this sheet would only beep.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch r {
                    case .alertFirstButtonReturn: _ = self.write(toKeeping: url, shown: shown)
                    case .alertSecondButtonReturn: self.reloadFromDisk()
                    case .alertThirdButtonReturn: self.compareWithDisk()
                    default: break
                    }
                }
            }
        }
    }

    /// Keep What’s in This Tab: write the text shown over the file the sheet
    /// asked about, even when the tab is clean (a failed reload left the old
    /// text on screen). If that file changed again while the sheet was open
    /// (saved from another window), ask again instead of overwriting it.
    /// False too while a big file is being checked off the main thread; if
    /// the tab changed meanwhile, ⌘S's check starts over and asks again.
    @discardableResult
    func write(toKeeping url: URL, shown: DiskStamp?) -> Bool {
        guard offMainCheck == nil else { NSSound.beep(); return false }
        // Also if the write fails: the text was chosen over the file's.
        keepTextUnsaved()
        guard let check = DiskCheck.runWithoutBigRead(known: shown, at: url, for: .save) else {
            checkOffMain(url, saves: true, read: { DiskCheck.run(known: shown, at: url, for: .save, progress: $0) }, cancelled: {},
                         stale: { [weak self] in _ = self?.save() },
                         done: { [weak self] check in self?.write(toKeeping: url, checked: check) })
            return false
        }
        return write(toKeeping: url, checked: check)
    }

    @discardableResult
    private func write(toKeeping url: URL, checked check: DiskCheck) -> Bool {
        switch doc.keepOverDiskAction(check) {
        case .askAgain: askSaveConflict(doc.fileURL ?? url); return false
        case .skip: return true
        case .write(let expecting):
            var saved = false
            copyBeforeOverwriting(url, saves: true, stale: { [weak self] in _ = self?.save() }) { [weak self] copy in
                guard let self else { return }
                saved = self.write(to: url, expecting: expecting, seen: check.seen)
                if saved, let copy { self.showOverwrittenNotice(copy) }
            }
            return saved
        }
    }

    /// This tab's text beside the file on disk (read-only compare window).
    /// The file is read and diffed off the main thread (astra-616), and read
    /// again the way Reload reads it (DocumentRead.reread): decoded afresh
    /// unless the user picked the tab's encoding, so a file rewritten in
    /// another encoding isn't shown garbled in its old one (astra-734).
    func compareWithDisk() {
        guard let url = doc.fileURL, let app = NSApp.delegate as? AppDelegate else { return }
        let encoding = doc.encoding, chosen = doc.encodingChosen
        let wasBinary: Bool
        if case .held = binary { wasBinary = false } else { wasBinary = binary != nil }
        app.compareInBackground(host: self, leftName: String(localized: "\(doc.displayName) (this tab)"), leftText: text,
                                rightName: String(localized: "\(doc.displayName) (on disk)"),
                                read: { try EditorDocument.reread(url, encoding: encoding, chosen: chosen, wasBinary: wasBinary).decoded })
    }

    // MARK: The "Changed on disk" bar

    func showDiskBar() {
        let bar: NoticeBar
        if let b = diskBar {
            bar = b
        } else {
            bar = NoticeBar(symbol: "exclamationmark.arrow.circlepath")
            stack.insertArrangedSubview(bar, at: 0)
            diskBar = bar
        }
        bar.show(DiskChangeNotice.text(name: doc.displayName, dirty: doc.isDirty, formatChanged: diskFormatChanged), buttons: [
            (String(localized: "Reload"), { [weak self] in self?.reloadFromDisk() }),
            (String(localized: "Keep Mine"), { [weak self] in self?.keepMineOverDisk() }),
        ])
        bar.setAccessibilityLabel(bar.label.stringValue)
    }

    // MARK: Deleted or moved away

    static var missingKeep: String { String(localized: "Keep Open") }
    static var missingSave: String { String(localized: "Save") }
    static var missingSaveAs: String { String(localized: "Save As…") }
    static var missingClose: String { String(localized: "Close") }

    /// The open file is gone from its path (deleted, or moved or renamed
    /// by another app). The text stays in the tab and the tab becomes
    /// unsaved, so the session keeps it (quit, close, relaunch) until it
    /// is saved somewhere. The bar offers Keep Open, Save (recreate it
    /// where it was), Save As… and Close (a hot close: ⇧⌘T brings it
    /// back). Shown once per disappearance; a file that comes back
    /// untouched drops it, one that comes back changed gets the
    /// "Changed on disk" bar.
    func showFileMissing() {
        guard !doc.missingOnDisk else { return }
        doc.missingOnDisk = true
        showMissingBar()
    }

    /// The missing file's bar, again once Allow Editing makes the shown
    /// text the tab's own. Until then a binary file's tab isn't unsaved:
    /// quitting said its text wasn't written.
    func showMissingBar() {
        let held = binaryBlocksSave
        if !held, doc.markDirtyForMissing() {
            updateTitle()
            updateStatus()
            onChange?(self)
        }
        let bar: NoticeBar
        if let b = diskBar {
            bar = b
        } else {
            bar = NoticeBar(symbol: "exclamationmark.arrow.circlepath")
            stack.insertArrangedSubview(bar, at: 0)
            diskBar = bar
        }
        let buttons: [(String, () -> Void)] = [
            (Self.missingKeep, { [weak self] in
                if !held { self?.doc.keepTextOfMissing() }
                self?.hideDiskBar()
                if let self { self.window?.makeFirstResponder(self.textView) }
            }),
            (Self.missingSave, { [weak self] in _ = self?.save() }),
            (Self.missingSaveAs, { [weak self] in _ = self?.saveAs() }),
            (Self.missingClose, { [weak self] in self?.window?.performClose(nil) }),
        ]
        bar.show(BinaryHeldPolicy.missingMessage(name: doc.displayName, binaryBlocksSave: held),
                 buttons: held ? buttons.filter { $0.0 == Self.missingKeep || $0.0 == Self.missingClose } : buttons)
        bar.setAccessibilityLabel(bar.label.stringValue)
        NSAccessibility.post(element: bar, notification: .announcementRequested,
                             userInfo: [.announcement: bar.label.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The missing file is back (moved back, or Undo of Move to Trash), or
    /// another one is (not `unchanged`): the bar goes, and a tab that was
    /// made unsaved only because the file was gone is clean again, unless
    /// the user kept its text and this is another file. With `refresh`, the
    /// title and status follow.
    func fileCameBack(unchanged: Bool, refresh: Bool = true) {
        let wasDirty = doc.isDirty
        doc.fileCameBack(unchanged: unchanged)
        hideDiskBar()
        guard refresh else { return }
        if wasDirty != doc.isDirty { updateTitle(); updateStatus(); onChange?(self) }
    }

    func hideDiskBar() {
        diskBar?.isHidden = true
        diskFormatChanged = false
    }

    /// Keep Mine: the next ⌘S writes this tab's text without asking.
    /// The bar stays until a big file has been read off the main thread,
    /// and if the tab was reloaded or saved meanwhile.
    func keepMineOverDisk() {
        guard let url = doc.fileURL else { keepMine(over: nil); return }
        guard offMainCheck == nil else { NSSound.beep(); return }
        // Kept over the file as it is at the click, not as it is once it
        // is read: written again since, the bar stays up.
        let clicked = DiskStamp.of(url)
        keepTextUnsaved()
        if let stamp = DiskCheck.snapshotWithoutBigRead(url) {
            guard DiskCheck.keeps(clicked: clicked, read: stamp) else { NSSound.beep(); return }
            keepMine(over: stamp, of: url)
            return
        }
        checkOffMain(url, saves: false, read: { DiskCheck.snapshot(url, maxBytes: .max, progress: $0) }, cancelled: {}, stale: { NSSound.beep() },
                     done: { [weak self] stamp in
                         guard DiskCheck.keeps(clicked: clicked, read: stamp) else { NSSound.beep(); return }
                         self?.keepMine(over: stamp, of: url)
                     })
    }

    /// The user chose this tab's text over the file's: unsaved from the
    /// click on, so a close or quit before the file was read, or a write
    /// that fails, keeps the text of a tab that was clean.
    private func keepTextUnsaved() {
        doc.markKeptMineOverDisk()
        if DiskLossGuard.afterKeepMine().schedulesSessionSave { updateTitle(); updateStatus(); onChange?(self) }
    }

    /// The next ⌘S writes over that version: it is copied first. One
    /// written since `stamp` was taken is a change nobody has seen.
    private func keepMine(over stamp: DiskStamp, of url: URL) {
        copyBeforeOverwriting(url, saves: false, stale: { NSSound.beep() }) { [weak self] copy in
            guard let self else { return }
            guard DiskCheck.keeps(clicked: DiskStamp.of(url), read: stamp) else {
                if let copy { OverwrittenVersions.store.remove(copy) }
                NSSound.beep()
                return
            }
            self.keepMine(over: stamp)
            if let copy { self.showOverwrittenNotice(copy) }
        }
    }

    private func keepMine(over stamp: DiskStamp?) {
        if let stamp { doc.noteDisk(stamp) }
        doc.changedOnDisk = false
        doc.markKeptMineOverDisk()
        hideDiskBar()
        // Unsaved now: its text needs a session buffer without waiting for the next edit (astra-595).
        if DiskLossGuard.afterKeepMine().schedulesSessionSave { updateTitle(); updateStatus(); onChange?(self) }
        window?.makeFirstResponder(textView)
    }

    // MARK: One-off notices

    func showNotice(_ text: String, buttons: [(String, () -> Void)]) {
        let bar: NoticeBar
        if let b = noticeBar {
            bar = b
        } else {
            bar = NoticeBar(symbol: "info.circle")
            stack.insertArrangedSubview(bar, at: 0)
            noticeBar = bar
        }
        bar.show(text, buttons: buttons + [(String(localized: "Dismiss"), { [weak self] in self?.noticeBar?.isHidden = true })])
    }
}

extension AppDelegate {
    /// Compare with Disk and Compare with Last Commit: the right side is
    /// read (read) and both sides are diffed off the main thread
    /// (FileCompare.prepareInBackground, astra-616), then the compare opens.
    /// Registered in compareJobs under the tab, so closing the tab drops a
    /// compare still being prepared, and a newer compare in the same tab
    /// replaces an older one. The subtitle is left alone.
    func compareInBackground(host tab: EditorWindowController, leftName: String, leftText: String, rightName: String,
                             read: @escaping @Sendable () throws -> DecodedText) {
        let subtitle = tab.window?.subtitle ?? ""
        let ticket = compareJobs.begin(key: tab.doc.id, subtitle: subtitle, reading: subtitle)
        let app = WeakRef(self), tabRef = WeakRef(tab)
        let registry = compareJobs
        let job = FileCompare.prepareInBackground(leftText: leftText, read: read) { outcome in
            MainActor.assumeIsolated {
                guard let tab = tabRef.value else { _ = registry.finish(ticket, current: ""); return }
                // A Compare With > Choose File still reading in this tab was
                // replaced by this compare: put its subtitle back.
                if let before = registry.finish(ticket, current: tab.window?.subtitle ?? "") { tab.window?.subtitle = before }
                switch outcome {
                case .failed(let error): tab.showError(error)
                case .cancelled: break
                case .binary:
                    let a = NSAlert()
                    a.messageText = String(localized: "“\(rightName)” is a binary file.")
                    a.informativeText = String(localized: "Only text files can be compared.")
                    if let w = tab.window, w.isVisible, w.attachedSheet == nil { a.beginSheetModal(for: w) } else { a.runModal() }
                case .ready(let prepared):
                    app.value?.showCompare(host: tab, leftName: leftName, rightName: rightName, prepared: prepared)
                }
            }
        }
        compareJobs.attach(job, to: ticket)
    }

    /// A read-only compare window for two texts, tabbed with `host`.
    func showCompare(host: EditorWindowController, leftName: String, leftText: String, rightName: String, rightText: String) {
        let c = CompareWindowController(leftName: leftName, leftText: leftText, rightName: rightName, rightText: rightText,
                                        palette: host.palette)
        showCompare(c, host: host)
    }

    func showCompare(host: EditorWindowController, leftName: String, rightName: String, prepared: FileCompare.Prepared) {
        showCompare(CompareWindowController(leftName: leftName, rightName: rightName, prepared: prepared, palette: host.palette), host: host)
    }

    private func showCompare(_ c: CompareWindowController, host: EditorWindowController) {
        compareWindows.append(c)
        c.onClose = { [weak self] c in self?.compareWindows.removeAll { $0 === c } }
        if let w = c.window {
            if let h = host.window, h.isVisible {
                h.addTabbedWindow(w, ordered: .above)
                adoptFloat(of: h, for: w)
            } else { w.center() }
            w.makeKeyAndOrderFront(nil)
        }
    }
}
