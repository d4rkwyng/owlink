import UIKit
import CedricCore

extension EditorViewController {
    @objc func saveDocument() { save(then: nil) }

    func save(then: ((Bool) -> Void)?) {
        document.saveByHand { [weak self] ok in
            defer { then?(ok) }
            // A Save held for the pending Keep Mine / Use Theirs choice is not a failure.
            if !ok, self?.document.externalChangePending != true { self?.saveFailed(nil) }
        }
    }

    /// Save was tapped while Keep Mine / Use Theirs is pending: nothing was written or shown as saved.
    func saveHeldForConflict() {
        guard !closing, document.externalChangePending else { return }
        toast(String(localized: "Choose a version first: Keep Mine or Use Theirs."))
        guard !externalChoiceUp else { return }
        externalChoiceUp = true
        // Re-ask exactly as the first ask did: copy the CURRENT text and the disk version again, so
        // Use Theirs is offered only if this text has a copy (astra-05) and the message says whether
        // the other version has one.
        let kept = DocumentCopies.keepUnsaved(textView.text, of: document)
        DocumentCopies.keepDisk(of: document, kind: .externalVersion) { [weak self] diskKept in
            self?.askExternalChange(unsavedKept: kept, diskKept: diskKept)
        }
    }

    /// With "Save automatically" off and unsaved changes: Save / Don't
    /// Save / Cancel. Otherwise it closes (autosave saves first when on).
    @objc func closeDocument() { close(then: nil) }

    /// `then` runs once the editor is off screen (the next file opens). A
    /// close that stops drops it: a later Back opens nothing (astra-187).
    func close(then: (() -> Void)?) {
        guard !closing else {
            if let then { afterClose = then }
            return
        }
        afterClose = then
        // The last save failed and the text is still unsaved: say so first.
        if !saveErrorBanner.isHidden, document.hasUnsavedChanges {
            presentNotSavedPrompt()
            return
        }
        switch SavePolicy.onClose(saveAutomatically: AppSettings.saveAutomatically, hasUnsavedChanges: document.hasUnsavedChanges) {
        case .close:
            // Save first when there is something to save: a save that fails stops the close and says so (astra-836:
            // UIKit's close-time save fails silently and the tab used to close as if the text were saved). A save held
            // for the other-version chooser keeps the old close (the text stays in its recovery copy).
            if document.hasUnsavedChanges, !document.externalChangePending {
                finishClose(saveFirst: true)
            } else {
                finishClose(saveFirst: false)
            }
        case .ask:
            // While the alert is up nothing autosaves: Save Automatically may be
            // switched on meanwhile, and Don't Save must not write the edits.
            document.autosaveSuspended = true
            let a = UIAlertController(title: String(localized: "Save the changes to \(document.displayName)?"),
                                      message: String(localized: "If you don’t save, your changes are lost."), preferredStyle: .alert)
            a.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak self] _ in
                self?.document.autosaveSuspended = false
                self?.finishClose(saveFirst: true)
            })
            a.addAction(UIAlertAction(title: String(localized: "Don’t Save"), style: .destructive) { [weak self] _ in
                self?.finishClose(saveFirst: false, discarding: true)
            })
            a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                self?.document.autosaveSuspended = false
                self?.afterClose = nil
            })
            a.preferredAction = a.actions.first
            // Over a sheet the editor shows (Ask Cedric, Settings), if any.
            sheetPresenter().present(a, animated: true)
        }
    }

    /// The last save failed and the text is still unsaved: say so before closing. The recovery copy is
    /// written first, and the alert promises it only if that write succeeded (astra-15).
    private func presentNotSavedPrompt() {
        recoveryWriter.confirmCopy { [weak self] kept in
            self?.showNotSavedPrompt(recoveryKept: kept)
        }
    }

    /// Wording of the "isn’t saved" alert: with a confirmed recovery copy it says closing keeps one;
    /// without one it says the text is only here, in this window.
    static func notSavedMessage(banner: String?, recoveryKept: Bool) -> String {
        let promise = recoveryKept
            ? String(localized: "If you close it, the text is kept as a recovery copy and offered when you open the file again.")
            : String(localized: "Owlink couldn’t keep a recovery copy of the text. If you close it, the text is lost.")
        return (banner ?? "") + "\n\n" + promise
    }

    /// After closing from that alert with the copy confirmed on disk.
    static func announceRecoveryKept(_ name: String) {
        UIAccessibility.post(notification: .announcement,
                             argument: String(localized: "Closed \(name). The unsaved text is kept as a recovery copy."))
    }

    private func showNotSavedPrompt(recoveryKept: Bool) {
        guard !closing, document.hasUnsavedChanges else { return }
        let a = UIAlertController(title: String(localized: "\(document.displayName) isn’t saved"),
                                  message: Self.notSavedMessage(banner: saveErrorBanner.message, recoveryKept: recoveryKept),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Keep Editing"), style: .cancel) { [weak self] _ in self?.afterClose = nil })
        // The file may be writable again (space freed, a drive back): saves, then closes (astra-410).
        // Not while another version waits for Keep Mine or Use Theirs, which holds every save.
        if !document.externalChangePending {
            a.addAction(UIAlertAction(title: String(localized: "Try Again"), style: .default) { [weak self] _ in
                self?.finishClose(saveFirst: true)
            })
        }
        a.addAction(UIAlertAction(title: String(localized: "Close"), style: .destructive) { [weak self] _ in
            // Closing from this alert must not write the file (astra-774); the recovery copy keeps the text.
            self?.document.closeWithoutSaving = true
            self?.finishClose(saveFirst: false)
        })
        // Over a sheet the editor shows (Ask Cedric, Settings), if any.
        sheetPresenter().present(a, animated: true)
    }

    private func finishClose(saveFirst: Bool, discarding: Bool = false) {
        if saveFirst {
            document.saveByHand { [weak self] ok in
                guard let self else { return }
                if ok { self.finishClose(saveFirst: false) } else if self.document.externalChangePending {
                    // Another program changed the file: closing stops, and Keep Mine or Use Theirs is asked.
                    self.afterClose = nil
                } else {
                    self.saveFailed(nil)
                    // Closing stopped: the person is told, not left looking at a strip they may not read.
                    if self.document.hasUnsavedChanges { self.presentNotSavedPrompt() }
                }
            }
            return
        }
        if discarding {
            // The edits are thrown away before the close: nothing is left
            // for UIDocument's close-time autosave to write.
            document.autosaveSuspended = true
            document.updateChangeCount(.cleared)
        }
        closing = true
        // Ask Cedric's conversation goes with the document.
        askModel?.stop()
        // The document is going: so is Fix Typos… (closeWithTab on the Mac).
        spellStep?.close(restoringFocus: false)
        stopDailyWordTracking()
        owl.cancel()
        textView.resignFirstResponder()
        // The editor stays up while the file is saved or a large recovery copy is written: text typed
        // now would be in neither, and would go with the editor.
        setEditLock(.closing, true)
        document.close { [weak self] _ in
            guard let self else { return }
            // A clean close: the opened copy goes, and the recovery copy
            // unless the changes are still unsaved (a save that failed).
            // The recovery copy must be confirmed on disk before the editor
            // goes (a large one is written off the main thread and waited
            // for): if it can't be written (a full disk) the text stays up.
            let wantsCopy = !discarding && self.document.hasUnsavedChanges
            self.recoveryWriter.stop(keepingCopy: wantsCopy) { [weak self] outcome in
                guard let self else { return }
                guard outcome == .dismiss else { self.enterClosedUnsavedState(outcome.state); return }
                // Closed from the "isn’t saved" alert, which said the text is kept as a recovery copy:
                // say so only if that copy was written (astra-15).
                if self.document.closeWithoutSaving, wantsCopy, self.recoveryWriter.lastKeptCopyWritten {
                    Self.announceRecoveryKept(self.document.displayName)
                }
                self.document.discardOpenedCopy()
                OpenDocuments.registry.unregister(path: self.document.recoveryPath, window: self.windowID)
                // Closed on purpose: the next launch starts at the browser.
                WindowDocuments.forget(self.document.fileURL, in: self.windowID)
                // Its detached preview windows close with it.
                DetachedPreviews.documentClosed(path: self.document.recoveryPath)
                let after = self.afterClose
                self.afterClose = nil
                self.dismissEditor { after?() }
            }
        }
    }

    /// The document is closed but neither the file nor a recovery copy
    /// could be written: the text stays on screen, read-only (typing would
    /// go nowhere: the `.closing` lock stays on), with Copy All and Share.
    private func enterClosedUnsavedState(_ state: RecoveryClose.ClosedUnsavedState) {
        closing = false
        afterClose = nil
        textView.isEditable = state.textEditable
        let text = textView.text ?? ""
        saveErrorBanner.show(String(localized: "\(document.displayName) wasn’t saved and no recovery copy could be kept. The text is read-only here: copy it before you leave."),
                             actionTitle: state.offersCopyAll ? String(localized: "Copy All") : nil,
                             action: { UIPasteboard.general.string = text },
                             secondActionTitle: state.offersShare ? String(localized: "Share") : nil,
                             secondAction: { [weak self] in
            guard let self else { return }
            let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            vc.popoverPresentationController?.sourceView = self.saveErrorBanner
            self.sheetPresenter().present(vc, animated: true)
        })
    }

    /// Takes the editor off screen, with anything it shows over itself.
    /// `dismiss` on the editor only dismisses the topmost controller it
    /// presents when there is one: with the Ask Cedric sheet up (its half
    /// height leaves the back chevron tappable) or Settings, closing took
    /// that sheet away, left the editor up with its document closed and
    /// `closing` set, and the back chevron did nothing from then on.
    /// Dismissing from the controller that presented the editor's
    /// navigation controller (the document browser) takes the whole stack.
    func dismissEditor(_ done: @escaping () -> Void) {
        // The browser is on the phone's appearance before it is uncovered,
        // and stays there if the editor is told it appeared after this.
        dismissRequested = true
        handWindowBackToPhone()
        if let hook = dismissEditorForTests { hook(done); return }
        let shown: UIViewController = navigationController ?? self
        if let presenter = shown.presentingViewController {
            presenter.dismiss(animated: true, completion: done)
        } else {
            dismiss(animated: true, completion: done)
        }
    }

    // MARK: Data safety

    func barItem(_ title: String, _ symbol: String, _ id: String, _ action: @escaping () -> Void) -> UIBarButtonItem {
        let i = UIBarButtonItem(image: UIImage(systemName: symbol), primaryAction: UIAction { _ in action() })
        i.title = title
        i.accessibilityLabel = title
        i.accessibilityIdentifier = id
        return i
    }

    @objc func undoChanged(_ note: Notification) {
        guard let um = note.object as? UndoManager, um === textView.undoManager else { return }
        if note.name == .NSUndoManagerDidUndoChange || note.name == .NSUndoManagerDidRedoChange {
            scheduleWritingUpdate(center: true)
        }
        // After the group is closed (WillClose comes before it is counted).
        DispatchQueue.main.async { [weak self] in self?.updateUndoItems() }
    }

    func updateUndoItems() {
        let um = textView.undoManager
        undoItem.isEnabled = editGate.isEditable && um?.canUndo ?? false
        redoItem.isEnabled = editGate.isEditable && um?.canRedo ?? false
        updateHistoryMenuRow()
    }

    /// Collapsed into the ••• menu (a narrow bar): Undo, Redo and Edit /
    /// Done side by side in one row at its top, not a row each (b18 gate:
    /// a 402-pt iPhone showed nine rows, Undo and Redo a row each). Undo's
    /// button carries the row; Redo's and Edit's add nothing: by priority
    /// they collapse only after Undo's, so the row is there when they go.
    /// Without the priorities (before iOS 27: barPrioritiesInForce) any of
    /// the three may go alone, first: each is then its own entry, so none
    /// is ever collapsed out of reach. Pinned (an iPad) they never
    /// collapse; their own entries all the same.
    private func updateHistoryMenuRow() {
        if Self.barPrioritiesInForce && !Self.pinsHistory {
            undoItem.menuRepresentation = historyMenuRow()
            redoItem.menuRepresentation = Self.notInOverflowMenu
            editItem.menuRepresentation = Self.notInOverflowMenu
        } else {
            let h = historyActions()
            undoItem.menuRepresentation = h.undo
            redoItem.menuRepresentation = h.redo
            editItem.menuRepresentation = h.edit ?? Self.notInOverflowMenu
        }
        // The pinned group's one button (a narrow iPad bar), as they are now.
        navigationItem.pinnedTrailingGroup?.representativeItem?.menu = UIMenu(children: [historyMenuRow()])
    }

    /// Undo, Redo (and Edit / Done, in read mode's use) as one row of small
    /// items (as the edit menu's Cut / Copy / Paste), enabled as the bar's
    /// buttons are.
    func historyMenuRow() -> UIMenu {
        let h = historyActions()
        let row = UIMenu(options: .displayInline, children: [h.undo, h.redo] + (h.edit.map { [$0] } ?? []))
        row.preferredElementSize = .small
        return row
    }

    /// Undo, Redo and Edit / Done (nil: read mode not in use) as menu
    /// actions, enabled as the bar's buttons are.
    private func historyActions() -> (undo: UIAction, redo: UIAction, edit: UIAction?) {
        let undo = UIAction(title: String(localized: "Undo"), image: UIImage(systemName: "arrow.uturn.backward"),
                            attributes: undoItem.isEnabled ? [] : .disabled) { [weak self] _ in
            self?.textView.undoManager?.undo()
        }
        undo.accessibilityIdentifier = "editor.menu.undo"
        let redo = UIAction(title: String(localized: "Redo"), image: UIImage(systemName: "arrow.uturn.forward"),
                            attributes: redoItem.isEnabled ? [] : .disabled) { [weak self] _ in
            self?.textView.undoManager?.redo()
        }
        redo.accessibilityIdentifier = "editor.menu.redo"
        let edit: (title: String, symbol: String)?
        switch editGate.button {
        case .none: edit = nil
        case .edit: edit = (String(localized: "Edit"), "pencil")
        case .done: edit = (String(localized: "Done"), "checkmark")
        case .readOnly: edit = (String(localized: "Read Only"), "lock")
        }
        if let edit {
            let a = UIAction(title: edit.title, image: UIImage(systemName: edit.symbol),
                             attributes: editGate.button == .readOnly ? .disabled : []) { [weak self] _ in
                self?.toggleEditing()
            }
            a.accessibilityIdentifier = "editor.menu.edit"
            return (undo, redo, a)
        }
        return (undo, redo, nil)
    }

    /// Sets one reason the text is read-only, and the text view to match.
    func setEditLock(_ reason: EditGate.Reason, _ on: Bool) {
        editGate.set(reason, on)
        applyEditGate()
    }

    func applyEditGate() {
        if let r = recoveryWaiting, editGate.allowsExplicitChange, !closing {
            recoveryWaiting = nil
            offerRecovered(r)   // locks the text, and comes back here
            return
        }
        let editable = editGate.isEditable
        if textView.isEditable != editable {
            if !editable { textView.resignFirstResponder() }
            textView.isEditable = editable
        }
        _ = configuredEditItem()
        updateUndoItems()
        if isViewLoaded { updateStatus() }
        askModel?.documentEdited()
        contextBar?.refreshStates()
    }

    /// Edit / Done / Read Only for the bar (nil: read mode not in use).
    func configuredEditItem() -> UIBarButtonItem? {
        switch editGate.button {
        case .none:
            return nil
        case .edit:
            editItem.title = String(localized: "Edit")
            editItem.isEnabled = true
            editItem.accessibilityHint = String(localized: "Lets you change the text.")
        case .done:
            editItem.title = String(localized: "Done")
            editItem.isEnabled = true
            editItem.accessibilityHint = String(localized: "Back to reading: the text can’t be changed until you tap Edit.")
        case .readOnly:
            editItem.title = String(localized: "Read Only")
            editItem.isEnabled = false
            editItem.accessibilityHint = String(localized: "This file looks binary, so Owlink opened it read-only.")
        }
        return editItem
    }

    /// The Edit / Done button.
    @objc func toggleEditing() {
        switch editGate.button {
        case .edit: startEditing()
        case .done: stopEditing()
        case .none, .readOnly: break
        }
    }

    /// Edit: leaves read mode and puts the caret in the text.
    func startEditing() {
        let editable = editGate.beginEditing()
        applyEditGate()
        if editable { textView.becomeFirstResponder() }
    }

    /// Done: back to read mode.
    func stopEditing() {
        editGate.endEditing()
        applyEditGate()
    }

    /// For changes that come from a command rather than typing (Fix it, an
    /// Ask Cedric edit): only while the text is editable.
    func editableOrSay() -> Bool {
        if editGate.isEditable { return true }
        switch editGate.button {
        case .edit: toast(String(localized: "Tap Edit to change the text."))
        case .readOnly: toast(String(localized: "This file is open read-only."))
        default: toast(String(localized: "The text can’t be changed right now."))
        }
        return false
    }

    /// For a confirmed change to the whole text (Revert, Restore): leaves
    /// read mode, but not while the file is binary, locked or in conflict.
    func explicitChangeAllowed() -> Bool {
        if editGate.allowExplicitChange() {
            applyEditGate()
            return true
        }
        return editableOrSay()
    }

    /// "Edited" as soon as there are unsaved changes, gone once saved:
    /// UIDocument's own hasUnsavedChanges, no separate flag.
    func updateEdited() {
        let edited = document.hasUnsavedChanges
        let name = document.displayName
        if #available(iOS 26.0, *) {
            navigationItem.title = name
            navigationItem.subtitle = edited ? String(localized: "Edited") : nil
        } else {
            navigationItem.title = edited ? String(localized: "\(name) — Edited") : name
        }
        view.window?.windowScene?.title = edited ? String(localized: "\(name) — Edited") : name
        // Setting `title` drops an attributed title. Colour it again.
        applyBarStyle()
        saveItem.isEnabled = edited
    }

    var undoBarItem: UIBarButtonItem { undoItem }
    var editBarItem: UIBarButtonItem { editItem }
    var redoBarItem: UIBarButtonItem { redoItem }
    var saveBarItem: UIBarButtonItem { saveItem }
    /// The Edited mark is showing (the subtitle, or the title before iOS 26).
    var editedShown: Bool {
        let edited = String(localized: "Edited")
        if #available(iOS 26.0, *), navigationItem.subtitle == edited { return true }
        return navigationItem.title?.hasSuffix(edited) == true
    }

    /// The open document was renamed or moved on disk (opus-13): update the open-document
    /// registry, recovery copy key, last-open bookmark, and title so reopening the moved
    /// file reuses this window and crash recovery finds the copy under the new path.
    func documentMoved(from oldURL: URL, to newURL: URL) {
        guard !closing else { return }
        OpenDocuments.registry.move(from: oldURL.standardizedFileURL.path,
                                    to: newURL.standardizedFileURL.path,
                                    window: windowID)
        recoveryWriter.documentMoved(to: newURL)
        WindowDocuments.moved(from: oldURL, to: newURL, in: windowID)
        navigationItem.documentProperties = UIDocumentProperties(url: newURL)
        updateEdited()
    }

    @objc func enteredBackground() {
        commitDailyWords()
        recoveryWriter.writeNow()
        RecoveryBackgroundTime.holdUntilWritten()
    }

    /// The window is going (iPad scene disconnect) while the app keeps running: the recovery copy of the
    /// text still waiting on its throttle is stored now, and autosave runs (it writes the file only
    /// with Save Automatically on). Skipped when the editor is already closing itself.
    func flushForWindowClose() {
        guard !closing else { return }
        // What Cedric was asked goes with the window, as when the document is closed: no Stop is left for it (astra-803).
        askModel?.stop()
        owl.cancel()
        // The editor is released right after this, and the document's text callback reads the editor's
        // text view ("" once it is gone): any save from here on writes this text, never an empty file.
        let text = textView.text ?? ""
        document.currentText = { text }
        recoveryWriter?.writeNow()
        RecoveryBackgroundTime.holdUntilWritten()
        document.autosave(completionHandler: nil)
    }

    /// iOS may end a suspended app: today's count is kept before that.
    @objc func resignedActive() {
        // Nothing the person didn't ask for runs on while Owlink isn't in front, as on the Mac (astra-769).
        owl.cancelAutomatic()
        commitDailyWords()
    }

    func revertAction() -> UIAction {
        let a = UIAction(title: String(localized: "Revert to Opened Version…"), image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in
            self?.confirmRevert()
        }
        a.accessibilityIdentifier = "editor.revert"
        if editGate.button == .readOnly { a.attributes = .disabled; return a }
        switch document.openedCopy {
        case .kept?:
            break
        case .tooLarge?:
            a.attributes = .disabled
            a.subtitle = String(localized: "Not available for files over 20 MB")
        case .failed?, nil:
            a.attributes = .disabled
            a.subtitle = String(localized: "No copy of the opened version")
        }
        return a
    }

    /// Restore Previous Version: the safety copies of this file (before
    /// Owlink saves, conflict versions, text kept before a reload),
    /// newest first, kept up to 7 days.
    func previousVersionsMenu() -> UIMenuElement {
        let copies = SaveSafetyStores.copies.copies(forDocumentPath: document.recoveryPath)
        let title = String(localized: "Restore Previous Version…")
        let image = UIImage(systemName: "archivebox")
        guard !copies.isEmpty, editGate.button != .readOnly else {
            let a = UIAction(title: title, image: image, attributes: .disabled) { _ in }
            a.subtitle = String(localized: "No previous versions kept")
            a.accessibilityIdentifier = "editor.previousVersions"
            return a
        }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        let items = copies.map { c in
            UIAction(title: f.string(from: c.sourceDate ?? c.savedAt), subtitle: c.kindTitle) { [weak self] _ in
                self?.confirmRestore(c)
            }
        }
        let m = UIMenu(title: title, image: image, children: items)
        m.accessibilityIdentifier = "editor.previousVersions"
        return m
    }

    private func confirmRestore(_ c: SafetyCopy) {
        let a = UIAlertController(title: String(localized: "Restore this version?"),
                                  message: String(localized: "The text is replaced with \(c.kindTitle.lowercased()) (\(c.byteCount) bytes). You can undo this with Undo."),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        a.addAction(UIAlertAction(title: String(localized: "Restore"), style: .destructive) { [weak self] _ in self?.restore(c) })
        present(a, animated: true)
    }

    /// Replaces the entire buffer, format, and mixed line breaks as one atomic
    /// undoable step (Restore Previous Version, Revert to Opened Version).
    /// Replaces through textStorage rather than UITextView.replace so Undo
    /// and Redo never pass through shouldChangeTextIn and wipe out the
    /// restored LineBreaks (astra-111, astra-112).
    /// `encodingGuess`: Reopen with Encoding, which also settles the guess.
    func replaceDocumentVersion(text: String, format: FormatChange, lineBreaks: LineBreaks?,
                                actionName: String, restoringSelection: NSRange? = nil,
                                encodingGuess: (guessed: Bool, kept: Bool)? = nil) {
        let previousGuess = encodingGuess.map { _ in (guessed: document.encodingGuessed, kept: encodingNoticeKept) }
        let previousText = textView.text ?? ""
        let previousSelection = textView.selectedRange
        let previousBreaks = document.currentLineBreaks
        let undo = textView.undoManager
        let grouping = undo != nil && !(undo!.isUndoing || undo!.isRedoing)
        if grouping, let undo, undo.groupingLevel > 0, undo.groupsByEvent {
            if pendingGroupsByEvent == nil {
                pendingGroupsByEvent = undo.groupsByEvent
                DispatchQueue.main.async { [weak self, undo] in
                    if let restore = self?.pendingGroupsByEvent { undo.groupsByEvent = restore }
                    self?.pendingGroupsByEvent = nil
                }
            }
            undo.groupsByEvent = false
            undo.endUndoGrouping()
        }
        if grouping { undo?.beginUndoGrouping() }
        undo?.disableUndoRegistration()
        let full = NSRange(location: 0, length: textView.textStorage.length)
        // The breaks come with the version (adoptLineBreaks).
        replacingVersion = true
        textView.textStorage.replaceCharacters(in: full, with: NSAttributedString(string: text, attributes: textView.typingAttributes))
        replacingVersion = false
        if grouping { document.noteCommandEdit() }
        document.encoding = format.to.encoding
        document.lineEnding = format.to.lineEnding
        document.mixedLineEndings = format.to.mixedLineEndings
        document.adoptLineBreaks(lineBreaks)
        if let encodingGuess {
            document.encodingGuessed = encodingGuess.guessed
            encodingNoticeKept = encodingGuess.kept
        }
        let newLength = textView.textStorage.length
        if let sel = restoringSelection {
            let loc = min(sel.location, newLength)
            let len = min(sel.length, max(0, newLength - loc))
            textView.selectedRange = NSRange(location: loc, length: len)
        } else {
            textView.selectedRange = NSRange(location: 0, length: 0)
        }
        undo?.enableUndoRegistration()
        undo?.registerUndo(withTarget: self) { target in
            target.replaceDocumentVersion(text: previousText, format: format.undo, lineBreaks: previousBreaks,
                                          actionName: actionName, restoringSelection: previousSelection,
                                          encodingGuess: previousGuess)
        }
        if grouping, let undo, undo.groupingLevel > 0 {
            undo.setActionName(actionName)
            undo.endUndoGrouping()
        }
        textViewDidChange(textView)
        reevaluateWritingLarge()
        textView.scrollRangeToVisible(textView.selectedRange)
        if encodingGuess != nil { refreshEncodingNotice() }
        updateStatus()
        updateUndoItems()
    }

    func restore(_ c: SafetyCopy) {
        guard explicitChangeAllowed() else { return }
        guard let data = SaveSafetyStores.copies.data(for: c), let decoded = c.decode(data) else {
            toast(String(localized: "Couldn’t read that version."))
            return
        }
        let change = FormatChange(from: currentFormat, to: .init(encoding: decoded.encoding, lineEnding: decoded.lineEnding,
                                                                 mixedLineEndings: decoded.mixedLineEndings))
        let nextBreaks = decoded.mixedLineEndings ? decoded.lineBreaks : nil
        replaceDocumentVersion(text: decoded.text, format: change, lineBreaks: nextBreaks,
                               actionName: String(localized: "Restore"))
        toast(String(localized: "Restored the previous version. Undo brings back the text before it."))
    }

    private func confirmRevert() {
        let a = UIAlertController(title: String(localized: "Revert to the version you opened?"),
                                  message: String(localized: "The text goes back to how \(document.displayName) was when you opened it. You can undo this with Undo."),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        a.addAction(UIAlertAction(title: String(localized: "Revert"), style: .destructive) { [weak self] _ in self?.revertToOpened() })
        present(a, animated: true)
    }

    func revertToOpened() {
        guard explicitChangeAllowed() else { return }
        guard let data = document.openedBytes(), let decoded = TextCodec.decode(data) else {
            toast(String(localized: "Couldn’t read the opened version."))
            return
        }
        let change = FormatChange(from: currentFormat, to: .init(encoding: decoded.encoding, lineEnding: decoded.lineEnding,
                                                                 mixedLineEndings: decoded.mixedLineEndings))
        let nextBreaks = decoded.mixedLineEndings ? decoded.lineBreaks : nil
        replaceDocumentVersion(text: decoded.text, format: change, lineBreaks: nextBreaks,
                               actionName: String(localized: "Revert"))
        toast(String(localized: "Reverted to the opened version."))
    }

    /// Restore / Discard. The text is locked until one is chosen: the draft is the only copy, and the first edit
    /// here would replace it on disk (astra-651).
    func offerRecovered(_ r: RecoveryRecord) {
        setEditLock(.recoveryOffer, true)
        let a = RecoveryOffer.alert(for: r) { [weak self] restore in
            self?.recoveryOffer = nil
            if !restore { SaveSafetyStores.recovery.clear(documentPath: r.documentPath, onlyIfSavedAt: r.savedAt) }
            self?.setEditLock(.recoveryOffer, false)
            if restore { self?.restoreRecovered(r) }
        }
        recoveryOffer = a
        keepOffering(a)
    }

    /// Shows the offer, and again whenever it isn't up (UIKit refuses an alert while another is up or on its
    /// way), until it is answered: nothing else unlocks the text.
    private func keepOffering(_ a: UIAlertController) {
        guard !closing, recoveryOffer === a else { return }
        if a.presentingViewController == nil { presentWhenFree(a, triesLeft: 0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak a] in
            if let a { self?.keepOffering(a) }
        }
    }

    /// The unsaved text comes back as an edit (Undo shows the file's text).
    func restoreRecovered(_ r: RecoveryRecord) {
        // The file can't be changed now (a conflict, a reload): offered again as soon as it can, before anything
        // is typed over the draft.
        guard explicitChangeAllowed() else {
            recoveryWaiting = r
            return
        }
        // A draft from an older version doesn't say whether the file mixed its endings: as the file is now.
        let breaks = r.mixedLineEndings == nil ? (document.mixedLineEndings ? document.currentLineBreaks : nil) : r.lineBreaks
        let change = FormatChange(from: currentFormat, to: .init(encoding: r.encoding, lineEnding: r.lineEnding,
                                                                 mixedLineEndings: r.mixedLineEndings ?? document.mixedLineEndings))
        replaceDocumentVersion(text: r.text, format: change, lineBreaks: breaks, actionName: String(localized: "Restore"))
        recoveryWriter.writeNow()
        toast(String(localized: "Restored the unsaved changes."))
    }

    @objc func documentStateChanged() {
        let state = document.documentState
        setEditLock(.documentLocked, state.contains(.editingDisabled))
        if state.contains(.savingError), saveErrorBanner.isHidden { saveFailed(nil) }
        if state.contains(.inConflict) {
            if conflictResolver == nil, !closing { beginConflict() }
        } else if conflictBackUpFailed {
            // Settled elsewhere (another device) after no copy could be made here: nothing is left to ask,
            // and the text may be edited again (astra-58).
            endConflict()
        }
    }

    // MARK: Failed saves

    func setUpSaveErrorBanner() {
        saveErrorBanner.isHidden = true
        saveErrorBanner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(saveErrorBanner)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            saveErrorBanner.topAnchor.constraint(equalTo: g.topAnchor, constant: 6),
            saveErrorBanner.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 10),
            saveErrorBanner.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -10),
        ])
    }

    /// A save failed: the text stays here, unsaved (and in the recovery
    /// copy), and a strip says why until a save succeeds. Not an alert:
    /// typing goes on.
    func saveFailed(_ error: Error?) {
        guard !closing else { return }
        lastSaveFailed = true
        recoveryCopyFailureShown = false
        let name = document.displayName
        recoveryWriter.writeNow()
        if let error, case TextDocument.OpenError.unencodable(let enc) = error {
            saveErrorBanner.show(String(localized: "\(name) isn’t saved: some characters can’t be saved as \(enc.displayName). Your text is kept here."),
                                 actionTitle: String(localized: "Save as UTF-8"), action: { [weak self] in
                self?.saveAsUTF8()
            })
            return
        }
        let why = error.map { " " + $0.localizedDescription } ?? ""
        saveErrorBanner.show(String(localized: "Couldn’t save \(name).\(why) Your text is kept here, unsaved."),
                             actionTitle: String(localized: "Try Again"), action: { [weak self] in
            self?.saveDocument()
        })
    }

    /// A background recovery-copy write failed (astra-15): say so while the text is still here.
    /// A later write that succeeds puts back the save-error strip if the file is still unsaved.
    func recoveryCopyWriteFailed(_ failed: Bool) {
        guard !closing else { return }
        if failed {
            guard document.hasUnsavedChanges else { return }
            recoveryCopyFailureShown = true
            saveErrorBanner.show(String(localized: "Couldn’t keep a recovery copy of \(document.displayName). Your text is still here; copy it before leaving if it can’t be saved."))
        } else if recoveryCopyFailureShown {
            recoveryCopyFailureShown = false
            saveErrorBanner.hide()
            if document.hasUnsavedChanges, lastSaveFailed { saveFailed(nil) }
        }
    }

    private func saveAsUTF8() {
        applyFormat(FormatChange(from: currentFormat, to: .init(encoding: .utf8, lineEnding: document.lineEnding,
                                                                mixedLineEndings: document.mixedLineEndings)),
                    actionName: String(localized: "Save as UTF-8"))
        saveDocument()
    }

    // MARK: iCloud conflicts

    /// Copies every version (and any unsaved text) first, then asks which
    /// to keep. Editing is off until it is resolved.
    private func beginConflict() {
        let resolver = ConflictResolver(document: document)
        conflictResolver = resolver
        setEditLock(.conflict, true)
        let v = resolver.versions()
        guard !v.others.isEmpty else { endConflict(); return }
        resolver.backUp(v, unsavedText: document.hasUnsavedChanges ? textView.text : nil) { [weak self] failure in
            guard let self else { return }
            if let failure {
                self.conflictNotBackedUp(failure)
                return
            }
            self.askConflict(resolver, v)
        }
    }

    /// Nothing resolved and nothing removed: the conflict stays (iCloud keeps every version), and so does
    /// the lock, until the conflict is settled elsewhere (`documentStateChanged`).
    func conflictNotBackedUp(_ failure: ConflictResolver.Failure) {
        conflictBackUpFailed = true
        showAlert(String(localized: "This file has a conflict"), failure.localizedDescription)
    }

    private func askConflict(_ resolver: ConflictResolver, _ v: ConflictResolver.Versions, note: String? = nil) {
        let a = ConflictResolver.chooser(name: document.displayName, v, note: note) { [weak self] choice in
            self?.resolveConflict(choice, resolver, v)
        }
        present(a, animated: true)
    }

    func resolveConflict(_ choice: ConflictResolution.Choice, _ resolver: ConflictResolver, _ v: ConflictResolver.Versions) {
        resolver.resolve(choice, v) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(.versionsChanged):
                // A version arrived meanwhile: nothing was removed. Start over so every version is copied and listed.
                self.endConflict()
            case .failure(let f):
                // Ask again: every version is still there (or copied).
                self.askConflict(resolver, v, note: f.localizedDescription)
            case .success(let savedName):
                switch choice {
                case .keepThis:
                    self.toast(String(localized: "Kept this version. The other is in Restore Previous Version for 7 days."))
                    self.document.markDiskStateStale()
                    self.endConflict()
                case .keepBoth:
                    self.toast(String(localized: "Kept this version and saved the other as “\(savedName ?? "")”."))
                    self.document.markDiskStateStale()
                    self.endConflict()
                case .keepOther:
                    // The other version is the file now: read it. The text
                    // shown here (saved or not) is copied already.
                    // Its recovery copy goes only once the other version is here.
                    self.document.revertAfterChoice { [weak self] reloaded in
                        if reloaded { self?.recoveryWriter.clear() }
                        switch ConflictResolution.outcome(for: .keepOther, reloaded: reloaded) {
                        case .reloadFailed:
                            self?.toast(EditorViewController.reloadFailedMessage)
                        default:
                            self?.toast(String(localized: "Kept the other version. This one is in Restore Previous Version for 7 days."))
                        }
                        self?.endConflict()
                    }
                }
            }
        }
    }

    // MARK: Changed elsewhere with unsaved edits

    /// The file changed on disk while the text here had unsaved edits: the
    /// document did not reload. The text here goes to the recovery store
    /// and both sides to the safety copies, then Keep Mine / Use Theirs.
    func externalChange() {
        guard !closing, document.externalChangePending else { return }
        // From here on: a Save while the other version is still being copied
        // must not ask as well (two alerts, one after the other).
        externalChoiceUp = true
        setEditLock(.externalChange, true)
        recoveryWriter.writeNow()
        // A text over the copy cap is refused: then Use Theirs would discard
        // it with no copy anywhere (astra-05), so it isn't offered.
        let kept = DocumentCopies.keepUnsaved(textView.text, of: document)
        DocumentCopies.keepDisk(of: document, kind: .externalVersion) { [weak self] diskKept in
            self?.askExternalChange(unsavedKept: kept, diskKept: diskKept)
        }
    }

    /// What the Keep Mine / Use Theirs alert says about the copies it made.
    static func externalChangeMessage(unsavedKept: Bool, diskKept: Bool) -> String {
        if !diskKept {
            // Their text could not be copied (too large, or the copy failed): Keep Mine would overwrite the only one.
            return unsavedKept
                ? String(localized: "You have unsaved changes here. Owlink couldn’t keep a copy of the other version, so Keep Mine would replace it with no copy anywhere. Use Theirs shows the other one; your text is kept in Restore Previous Version for 7 days.")
                : String(localized: "You have unsaved changes here, but Owlink couldn’t keep a copy of either version (too large, or the copy failed). Keep Mine would replace the other version with no copy anywhere; Use Theirs isn’t offered because it would discard your text.")
        }
        return unsavedKept
            ? String(localized: "You have unsaved changes here. Keep Mine saves your version over the other one; Use Theirs shows the other one. Both are kept in Restore Previous Version for 7 days.")
            : String(localized: "You have unsaved changes here, but they are too large to keep a copy of, so Use Theirs isn’t offered: it would discard them. Keep Mine saves your version over the other one, which is kept in Restore Previous Version for 7 days.")
    }

    func askExternalChange(unsavedKept: Bool, diskKept: Bool) {
        guard !closing else {
            // Not asked: if the close stops, the next Save may ask.
            externalChoiceUp = false
            return
        }
        externalChoiceUp = true
        let message = Self.externalChangeMessage(unsavedKept: unsavedKept, diskKept: diskKept)
        let a = UIAlertController(title: String(localized: "\(document.displayName) was changed somewhere else"),
                                  message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Keep Mine"), style: .default) { [weak self] _ in
            self?.keepMineChosen(diskKept: diskKept)
        })
        // Only offered when the unsaved text has a copy (astra-05).
        if unsavedKept {
            a.addAction(UIAlertAction(title: String(localized: "Use Theirs"), style: .default) { [weak self] _ in
                self?.useTheirsChosen()
            })
        }
        var tries = 40
        #if DEBUG
        if let forced = testChooserTries { tries = forced }
        #endif
        // Nothing took the alert: free the editor and let Save ask again (saveHeldForConflict returns early while
        // externalChoiceUp is set). The change is still pending, so the next Save re-asks (astra-612).
        presentWhenFree(a, triesLeft: tries) { [weak self] in
            self?.externalChoiceUp = false
            self?.setEditLock(.externalChange, false)
        }
    }

    /// Keep Mine was chosen in the changed-elsewhere alert.
    func keepMineChosen(diskKept: Bool) {
        externalChoiceUp = false
        // Said once it is true: a save that fails says so itself (astra-853).
        let kept: (Bool) -> Void = { [weak self] ok in
            guard let self, ok, !self.closing, !self.document.externalChangePending else { return }
            self.toast(String(localized: "Kept your version."))
        }
        document.keepMineAfterExternalChange(copyDeclined: !diskKept, saved: kept)
        setEditLock(.externalChange, false)
        // The alert promises "Keep Mine saves your version over the other one".
        // With Save Automatically on, keepMineAfterExternalChange autosaves;
        // with it off, save explicitly so the other version doesn't stay on disk (astra-424).
        if !document.saveAutomatically(), !document.documentState.contains(.closed) {
            save(then: kept)
        }
    }

    /// Use Theirs was chosen in the changed-elsewhere alert.
    func useTheirsChosen() {
        externalChoiceUp = false
        document.revertAfterChoice { [weak self] reloaded in
            // Until the other version is here, the text on screen is unsaved and keeps its recovery copy.
            if reloaded { self?.recoveryWriter.clear() }
            self?.setEditLock(.externalChange, false)
            switch ConflictResolution.useTheirsOutcome(reloaded: reloaded) {
            case .reloadFailed:
                self?.toast(EditorViewController.reloadFailedMessage)
            default:
                self?.toast(String(localized: "Showing the other version. Your text is in Restore Previous Version for 7 days."))
            }
        }
    }

    /// The Keep Mine / Use Theirs alert (the editor is locked until one is
    /// chosen) went to the editor's navigation controller, which was
    /// already presenting the Go to Line alert: UIKit refused it and
    /// nothing retried. It now goes on top of whatever is up, Go to Line
    /// included (that one stays under it, and Cancel closes it). Any other
    /// alert is waited for, up to about ten seconds. If UIKit still did
    /// not take it, Go to Line is dismissed and it is tried again.
    /// `onGiveUp` runs when the wait ends with the alert never shown.
    func presentWhenFree(_ alert: UIAlertController, triesLeft: Int = 40, onGiveUp: (() -> Void)? = nil) {
        guard !closing, alert.presentingViewController == nil else { return }
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let kind: AlertPresentation.Top = top is GoToLineAlertController ? .goToLine
            : top is UIAlertController ? .otherAlert
            : top === (navigationController ?? self) ? .nothing : .sheet
        var seen = kind
        #if DEBUG
        if let forced = testAlertTop { seen = forced }
        #endif
        switch AlertPresentation.step(top: seen, triesLeft: triesLeft) {
        case .giveUp:
            onGiveUp?()
            return
        case .wait:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.presentWhenFree(alert, triesLeft: triesLeft - 1, onGiveUp: onGiveUp)
            }
        case .present:
            top.present(alert, animated: true)
        case .presentThenCheck:
            top.present(alert, animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak top] in
                guard let self, !self.closing, alert.presentingViewController == nil else { return }
                top?.dismiss(animated: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.presentWhenFree(alert, triesLeft: triesLeft - 10, onGiveUp: onGiveUp)
                }
            }
        }
    }

    /// Shown when the other version is the file but the document could not reload it.
    private static var reloadFailedMessage: String {
        String(localized: "Couldn't reload the other version. The text shown is the old one; your text is in Restore Previous Version for 7 days. Close and reopen the document.")
    }

    private func endConflict() {
        conflictResolver = nil
        conflictBackUpFailed = false
        setEditLock(.conflict, false)
        // Another conflict may have come in meanwhile.
        if document.documentState.contains(.inConflict),
           NSFileVersion.unresolvedConflictVersionsOfItem(at: document.fileURL)?.isEmpty == false {
            beginConflict()
        }
    }

    private func showAlert(_ title: String, _ message: String?) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(a, animated: true)
    }
}
