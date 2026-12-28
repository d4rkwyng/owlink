import UIKit
import CedricCore

extension EditorViewController {
    /// The ••• menu's Preview submenu: the preview modes side by side, on
    /// every width (the bar's eye and Focus Preview buttons may or may not
    /// fit, and never add themselves to the menu). Nil without a preview.
    func previewSubmenu() -> UIMenu? {
        guard hasEditorPreview else { return nil }
        let toggle = UIAction(title: String(localized: "Preview"), image: UIImage(systemName: "eye"),
                              state: previewOn ? .on : .off) { [weak self] _ in
            self?.togglePreview()
        }
        toggle.accessibilityIdentifier = "editor.menu.preview"
        let focus = UIAction(title: String(localized: "Focus Preview"), image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { [weak self] _ in
            self?.toggleFocusPreview()
        }
        focus.accessibilityIdentifier = "editor.menu.focusPreview"
        let children: [UIMenuElement] = [toggle, focus] + [detachPreviewAction(), refreshPreviewAction(), drawDiagramsAction()].compactMap { $0 } + previewTrustActions()
        return UIMenu(title: String(localized: "Preview"), image: UIImage(systemName: previewOn ? "eye.fill" : "eye"), children: children)
    }

    /// The preview button's long-press menu.
    func previewMenuItems() -> [UIMenuElement] {
        let focus = UIAction(title: String(localized: "Focus Preview"), image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { [weak self] _ in
            self?.toggleFocusPreview()
        }
        focus.accessibilityIdentifier = "editor.previewMenu.focus"
        return [focus] + [detachPreviewAction(), refreshPreviewAction(), drawDiagramsAction()].compactMap { $0 } + previewTrustActions()
    }

    /// Draw Diagrams and Math: Mermaid and KaTeX, bundled, for this
    /// document's preview only. Off until chosen, and off again for
    /// another document or a reload from disk. Markdown with the preview open.
    private func drawDiagramsAction() -> UIAction? {
        guard document.language.language == .markdown, previewOn, let preview, PreviewRichAssets.available else { return nil }
        let a = UIAction(title: String(localized: "Draw Diagrams and Math"), image: UIImage(systemName: "function"),
                         state: preview.drawDiagramsAndMath ? .on : .off) { [weak self] _ in
            guard let preview = self?.preview else { return }
            preview.drawDiagramsAndMath.toggle()
        }
        a.subtitle = String(localized: "Runs the bundled Mermaid and KaTeX in this preview. Nothing is downloaded.")
        a.accessibilityIdentifier = "editor.menu.drawDiagrams"
        return a
    }

    /// "Open Preview in New Window": where there can be two windows (iPad, iPhone Duo).
    private func detachPreviewAction() -> UIAction? {
        guard document.language.language == .markdown, DetachedPreviews.available else { return nil }
        let a = UIAction(title: String(localized: "Open Preview in New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { [weak self] _ in
            self?.openPreviewInNewWindow()
        }
        a.accessibilityIdentifier = "editor.menu.detachPreview"
        return a
    }

    /// The overflow menu in Focus Preview: back to the text, the text size.
    func focusMenuItems() -> [UIMenuElement] {
        let back = UIAction(title: String(localized: "Exit Focus Preview"), image: UIImage(systemName: "arrow.down.right.and.arrow.up.left")) { [weak self] _ in
            self?.exitFocusPreview()
        }
        let bigger = UIAction(title: String(localized: "Bigger Text"), image: UIImage(systemName: "textformat.size.larger")) { [weak self] _ in
            self?.preview?.bigger()
        }
        let smaller = UIAction(title: String(localized: "Smaller Text"), image: UIImage(systemName: "textformat.size.smaller")) { [weak self] _ in
            self?.preview?.smaller()
        }
        let actual = UIAction(title: String(localized: "Actual Size"), image: UIImage(systemName: "textformat.size")) { [weak self] _ in
            self?.preview?.actualSize()
        }
        return [UIMenu(options: .displayInline, children: [back] + [refreshPreviewAction()].compactMap { $0 }), UIMenu(options: .displayInline, children: [bigger, smaller, actual])]
    }

    // MARK: Preview

    var hasEditorPreview: Bool {
        document.language.language == .markdown || document.language.language == .csv || document.language.language.hasCardPreview
    }

    @objc func togglePreview() {
        guard hasEditorPreview else { return }
        // ⇧⌘P in Focus Preview: back to the text.
        if focusOn { exitFocusPreview(); return }
        // Hiding it: the front matter block's state is kept first.
        if previewOn { preview?.recordFrontMatterState() }
        previewOn.toggle()
        if previewOn { makePreview() }
        if document.language.language == .csv {
            refreshPreview()
            layoutPreview()
        } else {
            layoutPreview()
            refreshPreview()
        }
        updateBarButtons()
        contextBar?.refreshStates()
    }

    private func makePreview() {
        guard preview == nil else { return }
        let p = PreviewController()
        addChild(p)
        p.didMove(toParent: self)
        p.onZoom = { [weak self] (z: Double) in
            let pct = Int((z * 100).rounded())
            self?.zoomNote(String(localized: "Text \(pct)%"))
        }
        p.onRefreshHome = { [weak self] in self?.refreshPreview() }
        p.onOpenFile = { [weak self] url in self?.openLinked(url) }
        preview = p
        updatePreviewHeader()
    }

    /// The preview's own corner controls: Focus Preview in and out, and
    /// (iPad, iPhone Duo) Open Preview in New Window (also dragged out to make one).
    func updatePreviewHeader() {
        guard let p = preview else { return }
        let detach = document.language.language == .markdown && DetachedPreviews.available
        p.configureHeader(focusOn: focusOn,
                          onFocus: { [weak self] in self?.toggleFocusPreview() },
                          onDetach: detach ? { [weak self] in self?.openPreviewInNewWindow() } : nil,
                          detachActivity: detach ? { [weak self] in self?.detachedPreviewActivity() } : nil)
    }

    // MARK: Detached preview (iPad, iPhone Duo)

    private var detachedTarget: PreviewWindows.Target {
        PreviewWindows.Target(documentPath: document.recoveryPath, editorWindow: windowID, title: document.displayName)
    }

    private var detachedSnapshot: DetachedPreviews.Snapshot {
        DetachedPreviews.Snapshot(url: document.fileURL, markdown: textView.text, palette: palette)
    }

    func detachedPreviewActivity() -> NSUserActivity {
        DetachedPreviews.dragActivity(for: detachedTarget, snapshot: detachedSnapshot)
    }

    /// A window with the preview alone, following this text live. It never
    /// writes the document (it has none of its own).
    @objc func openPreviewInNewWindow() {
        guard document.language.language == .markdown, DetachedPreviews.available else { return }
        DetachedPreviews.open(detachedTarget, snapshot: detachedSnapshot, from: view.window?.windowScene) { [weak self] error in
            self?.toast(String(localized: "Couldn’t open a new window: \(error.localizedDescription)"))
        }
    }

    @objc func detachedPreviewNeedsText(_ n: Notification) {
        guard let path = n.userInfo?["path"] as? String,
              OpenDocumentRegistry.key(forPath: path) == OpenDocumentRegistry.key(forPath: document.recoveryPath), !closing else { return }
        DetachedPreviews.publish(path: document.recoveryPath, snapshot: detachedSnapshot)
        if !textView.isHidden { DetachedPreviews.scroll(path: document.recoveryPath, fraction: textScrollFraction) }
    }

    /// iPad (regular width): side by side. iPhone: the preview replaces the
    /// text. Focus Preview: the preview alone, everywhere.
    /// Never three columns: Ask Cedric's panel takes the preview's place on
    /// a wide screen (EditorPanes).
    var paneLayout: EditorPanes.Layout {
        // Only the docked panel takes a column. The sheet floats over the
        // editor, so a phone in landscape keeps text and preview side by side.
        EditorPanes.layout(previewOn: previewOn, askOpen: askPanel != nil, focus: focusOn,
                           regularWidth: traitCollection.horizontalSizeClass == .regular)
    }

    func layoutPreview() {
        guard let p = preview else { return }
        let l = paneLayout
        if l.preview {
            let wasShowing = p.view.superview === split && !p.view.isHidden
            if p.view.superview !== split { split.addArrangedSubview(p.view) }
            p.view.isHidden = false
            if !l.text, !textView.isHidden { hideTextKeepingState(previewWasShowing: wasShowing) }
            if l.text, textView.isHidden { showTextRestoringState() }
        } else {
            p.view.isHidden = true
            if textView.isHidden { showTextRestoringState() }
        }
        view.setNeedsLayout()
    }

    /// The text's scroll share (0 top, 1 bottom).
    var textScrollFraction: Double {
        let i = textView.adjustedContentInset
        return ScrollSync.fraction(offset: textView.contentOffset.y, contentHeight: textView.contentSize.height,
                                   visibleHeight: textView.bounds.height, insetTop: i.top, insetBottom: i.bottom)
    }

    /// The preview takes the whole screen (Focus Preview, or an iPhone Duo
    /// folded shut with the preview on): remember the caret, selection,
    /// scroll and keyboard. A preview that wasn't showing opens at the
    /// text's place.
    private func hideTextKeepingState(previewWasShowing: Bool) {
        continuity = EditorContinuity(selection: textView.selectedRange, contentOffset: textView.contentOffset,
                                      wasEditing: textView.isFirstResponder)
        if let p = preview {
            if !previewWasShowing { p.scrollFraction = textScrollFraction }
            previewFractionAtHide = p.scrollFraction
        }
        textView.resignFirstResponder()
        textView.isHidden = true
    }

    /// The text is back (opened again, the preview turned off, Focus
    /// Preview left): as it was, or, if the preview was scrolled meanwhile,
    /// at the preview's place (the keyboard then stays down, so the caret
    /// doesn't pull the text back).
    private func showTextRestoringState() {
        textView.isHidden = false
        let moved: Double? = {
            guard let at = previewFractionAtHide, let now = preview?.scrollFraction, abs(now - at) > 0.02 else { return nil }
            return now
        }()
        previewFractionAtHide = nil
        guard let c = continuity else { return }
        continuity = nil
        textView.selectedRange = c.restoredSelection(length: (textView.text as NSString).length)
        view.layoutIfNeeded()
        let maxOffset = CGPoint(x: textView.contentSize.width + textView.adjustedContentInset.right - textView.bounds.width,
                                y: textView.contentSize.height + textView.adjustedContentInset.bottom - textView.bounds.height)
        if let f = moved {
            let i = textView.adjustedContentInset
            let y = ScrollSync.offset(fraction: f, contentHeight: textView.contentSize.height, visibleHeight: textView.bounds.height,
                                      insetTop: i.top, insetBottom: i.bottom)
            textView.setContentOffset(CGPoint(x: c.restoredOffset(maxOffset: maxOffset).x, y: y), animated: false)
            return
        }
        textView.setContentOffset(c.restoredOffset(maxOffset: maxOffset), animated: false)
        if c.wasEditing { textView.becomeFirstResponder() }
    }

    // MARK: Focus Preview

    /// One tap: the preview alone (turned on if it was off), on any screen.
    @objc func toggleFocusPreview() {
        guard hasEditorPreview else { return }
        if focusOn { exitFocusPreview(); return }
        // The preview alone: a docked Ask Cedric panel closes. An answer in its sheet goes on.
        if askPanel != nil { closeAskPanel() }
        previewOnBeforeFocus = previewOn
        focusOn = true
        previewOn = true
        makePreview()
        closeHint()
        setFocusChrome(true)
        updatePreviewHeader()
        if document.language.language == .csv {
            refreshPreview()
            layoutPreview()
        } else {
            layoutPreview()
            refreshPreview()
        }
        updateBarButtons()
        updateOwlBadge()
        UIAccessibility.post(notification: .screenChanged, argument: String(localized: "Focus Preview. Edit returns to the text."))
    }

    /// Back to the text: side by side again on a wide screen if the preview
    /// was beside it before; on a phone-sized screen, the text.
    @objc func exitFocusPreview() {
        guard focusOn else { return }
        focusOn = false
        let regular = traitCollection.horizontalSizeClass == .regular
        previewOn = regular && previewOnBeforeFocus
        setFocusChrome(false)
        updatePreviewHeader()
        layoutPreview()
        updateBarButtons()
        updateOwlBadge()
        UIAccessibility.post(notification: .screenChanged, argument: textView)
    }

    /// The status line goes in Focus Preview (the preview runs to the bottom).
    private func setFocusChrome(_ focus: Bool) {
        statusBar.isHidden = focus
        if focus {
            splitBottom.isActive = false
            splitBottomFocus.isActive = true
        } else {
            splitBottomFocus.isActive = false
            splitBottom.isActive = true
        }
        if focus { hintBar.isHidden = true }
        focusGestures.forEach { $0.isEnabled = focus }
        divider.isHidden = true
        view.setNeedsLayout()
        // The status bar and home indicator step aside where the system
        // lets them (not while a hardware status bar is forced, or in a
        // Split View / Stage Manager window).
        navigationController?.setNeedsStatusBarAppearanceUpdate()
        setNeedsStatusBarAppearanceUpdate()
        navigationController?.setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    /// Ways back besides Edit and Esc: a swipe down with the preview at its
    /// top, and a swipe in from the leading edge.
    func setUpFocusGestures() {
        let down = UISwipeGestureRecognizer(target: self, action: #selector(swipedDownInFocus))
        down.direction = .down
        down.delegate = self
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwipedInFocus(_:)))
        edge.edges = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        for g in [down, edge] as [UIGestureRecognizer] {
            g.isEnabled = false
            view.addGestureRecognizer(g)
        }
        focusGestures = [down, edge]
    }

    @objc private func swipedDownInFocus() { exitFocusPreview() }

    @objc private func edgeSwipedInFocus(_ g: UIScreenEdgePanGestureRecognizer) {
        guard g.state == .ended, abs(g.translation(in: view).x) > 60 else { return }
        exitFocusPreview()
    }

    private func zoomNote(_ text: String) {
        zoomLabel?.removeFromSuperview()
        toast(text)
        zoomLabel = view.subviews.last { $0.accessibilityIdentifier == "editor.toast" } as? UILabel
    }

    // MARK: Resizable split

    var splitStore: PreviewSplitStore { PreviewSplitStore(defaults: AppSettings.defaults) }

    func setUpDivider() {
        view.insertSubview(divider, aboveSubview: split)
        divider.isHidden = true
        splitPosition = splitStore.position(regularWidth: traitCollection.horizontalSizeClass == .regular,
                                            regularHeight: traitCollection.verticalSizeClass == .regular)
        divider.onDrag = { [weak self] (x: CGFloat, ended: Bool) in self?.dividerDragged(to: x, ended: ended) }
        divider.onReset = { [weak self] in self?.setSplit(.fold) }
        divider.onStep = { [weak self] (direction: Int) in
            guard let self else { return }
            // Increment gives the preview (the trailing pane) more room.
            self.setSplit(PreviewSplit.step(self.splitPosition, by: -direction, content: self.split.frame, folds: self.folds(),
                                            rightToLeft: self.rightToLeft))
        }
        divider.value = { [weak self] in self?.dividerValue() ?? "" }
    }

    private func dividerValue() -> String {
        let pct = PreviewSplit.previewPercent(splitPosition, content: split.frame, folds: folds(), rightToLeft: rightToLeft)
        if splitPosition == .fold, PreviewSplit.foldFraction(content: split.frame, folds: folds()) != nil {
            return String(localized: "At the fold, preview \(pct)%")
        }
        return String(localized: "Preview \(pct)%")
    }

    func layoutDivider() {
        guard sideBySide, split.frame.width > 0 else {
            if !divider.isHidden { divider.isHidden = true }
            return
        }
        divider.isHidden = false
        let x = PreviewSplit.seamX(effectiveSplit, content: split.frame, folds: folds(), spacing: 1, rightToLeft: rightToLeft)
        divider.frame = CGRect(x: x - SplitDivider.hitWidth / 2, y: split.frame.minY,
                               width: SplitDivider.hitWidth, height: split.frame.height)
    }

    private func dividerDragged(to x: CGFloat, ended: Bool) {
        let f = PreviewSplit.fraction(seamAt: x, content: split.frame, rightToLeft: rightToLeft)
        guard ended else {
            dragFraction = f
            view.setNeedsLayout()
            view.layoutIfNeeded()
            return
        }
        dragFraction = nil
        setSplit(PreviewSplit.snap(f, content: split.frame, folds: folds(), rightToLeft: rightToLeft))
    }

    /// Moves the seam to `p` (snapped, animated) and keeps it for this size class.
    private func setSplit(_ p: SplitPosition) {
        let changed = p != splitPosition
        splitPosition = p
        splitStore.set(p, regularWidth: traitCollection.horizontalSizeClass == .regular,
                       regularHeight: traitCollection.verticalSizeClass == .regular)
        if changed { UISelectionFeedbackGenerator().selectionChanged() }
        view.setNeedsLayout()
        if UIAccessibility.isReduceMotionEnabled {
            view.layoutIfNeeded()
        } else {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.view.layoutIfNeeded() }
        }
        UIAccessibility.post(notification: .layoutChanged, argument: divider)
    }

    /// Refresh Preview (menu, ⌥⌘R): Markdown, a calendar, contacts or an email with its preview open.
    var canRefreshPreview: Bool {
        previewOn && !closing && (document.language.language == .markdown || document.language.language.hasCardPreview)
    }

    @objc func refreshPreviewMenu() {
        guard canRefreshPreview else { return }
        preview?.refresh()
    }

    func refreshPreview() {
        if DetachedPreviews.hasPreviews(forPath: document.recoveryPath) {
            DetachedPreviews.publish(path: document.recoveryPath, snapshot: detachedSnapshot)
        }
        guard previewOn, let p = preview else { return }
        p.documentURL = document.fileURL
        if document.language.language == .csv {
            let snapshot = textView.textStorage.string as NSString
            let oldFraction = p.scrollFraction
            let sourceGeneration = generation
            p.showCSV(text: snapshot, fileName: document.fileURL.lastPathComponent,
                      large: LargeDocument.reason(for: lineIndex) != nil, sourceGeneration: sourceGeneration,
                      palette: palette, scrollFraction: oldFraction,
                      isSourceCurrent: { [weak self] in self?.generation == sourceGeneration }) { [weak self] offset, sourceGeneration in
                guard let self, self.generation == sourceGeneration else { return }
                if self.focusOn { self.exitFocusPreview() }
                if self.textView.isHidden { self.togglePreview() }
                let selection = NSRange(location: min(offset, self.textView.textStorage.length), length: 0)
                self.textView.selectedRange = selection
                self.revealRange(selection)
                if self.textView.isEditable { self.textView.becomeFirstResponder() }
            }
        } else {
            p.documentEncoding = document.encoding
            p.show(markdown: textView.text, language: document.language.language, palette: palette)
        }
    }

    func openLinked(_ url: URL, expecting: Beneath.FileID? = nil) {
        guard url.standardizedFileURL != document.fileURL.standardizedFileURL else { return }
        let opener = linkedNoteOpenerForTests ?? navigationController?.presentingViewController as? LinkedNoteOpener
        close { [weak opener] in opener?.openLinkedNote(at: url, expecting: expecting) }
    }
}
