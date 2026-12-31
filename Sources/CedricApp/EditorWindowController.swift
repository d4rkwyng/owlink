import AppKit
import CedricCore

/// Holds the gutter beside the scroll view.
final class EditorContainer: NSView {
    let gutter: GutterView
    let scrollView: NSScrollView
    var gutterWidth: CGFloat = 40 { didSet { needsLayout = true } }
    /// The owl's layer over the editor (nil while the owl is off).
    var overlay: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let overlay { addSubview(overlay) }
            needsLayout = true
        }
    }
    var showsGutter = true { didSet { gutter.isHidden = !showsGutter; needsLayout = true } }
    /// The outline at the left (nil while it is hidden).
    var sidebar: NSView? {
        didSet {
            guard oldValue !== sidebar else { return }
            oldValue?.removeFromSuperview()
            if let sidebar { addSubview(sidebar) }
            needsLayout = true
        }
    }
    /// Backlinks, beside the outline (nil while hidden; BacklinksSidebar.swift).
    var backlinks: NSView? {
        didSet {
            guard oldValue !== backlinks else { return }
            oldValue?.removeFromSuperview()
            if let backlinks { addSubview(backlinks) }
            needsLayout = true
        }
    }

    /// Tags, beside Backlinks (nil while hidden; TagsSidebar.swift).
    var tags: NSView? {
        didSet {
            guard oldValue !== tags else { return }
            oldValue?.removeFromSuperview()
            if let tags { addSubview(tags) }
            needsLayout = true
        }
    }

    init(gutter: GutterView, scrollView: NSScrollView) {
        self.gutter = gutter
        self.scrollView = scrollView
        super.init(frame: .zero)
        addSubview(gutter)
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let outlineW = sidebar == nil ? 0 : min(OutlineSidebar.width, max(0, bounds.width - 200))
        let backW = backlinks == nil ? 0 : min(BacklinksSidebar.width, max(0, bounds.width - 200 - outlineW))
        let tagsW = tags == nil ? 0 : min(TagsSidebar.width, max(0, bounds.width - 200 - outlineW - backW))
        let side = outlineW + backW + tagsW
        sidebar?.frame = NSRect(x: 0, y: 0, width: outlineW, height: bounds.height)
        backlinks?.frame = NSRect(x: outlineW, y: 0, width: backW, height: bounds.height)
        tags?.frame = NSRect(x: outlineW + backW, y: 0, width: tagsW, height: bounds.height)
        let g = showsGutter ? gutterWidth : 0
        // Beside the scroll view, at the window edge. Readable Width draws
        // it in the column's margin instead, just left of the text.
        var gutterX = side
        var scrollX = side + g
        var scrollW = max(0, bounds.width - side - g)
        if g > 0, let tv = gutter.textView, let column = tv.readableColumnWidth {
            let fullW = max(0, bounds.width - side)
            let textLeft: CGFloat
            if abs(scrollView.frame.minX - CGFloat(side)) < 0.5, abs(scrollView.frame.width - fullW) < 0.5 {
                textLeft = tv.convert(NSPoint(x: tv.textContainerOrigin.x, y: 0), to: self).x
            } else {
                // The scroll view is about to take the gutter's width too.
                // A legacy scroller keeps the text that much narrower.
                let extra = fullW - scrollView.frame.width
                let contentW = scrollView.contentSize.width > 1 ? scrollView.contentSize.width + extra : fullW
                textLeft = CGFloat(side) + CGFloat(ReadableWidth.inset(viewWidth: Double(contentW), column: Double(column)))
            }
            if let x = ReadableWidth.overlaidGutterMinX(textMinX: Double(textLeft), gutterWidth: Double(g), sidebarWidth: Double(side)) {
                gutterX = CGFloat(x)
                scrollX = side
                scrollW = fullW
                // On top of the margin, so a click on a line number hits the gutter.
                if let si = subviews.firstIndex(of: scrollView), let gi = subviews.firstIndex(of: gutter), gi < si {
                    addSubview(gutter, positioned: .above, relativeTo: scrollView)
                }
            }
        }
        gutter.frame = NSRect(x: gutterX, y: 0, width: g, height: bounds.height)
        scrollView.frame = NSRect(x: scrollX, y: 0, width: scrollW, height: bounds.height)
        if let overlay {
            // Over the text area, clear of the scrollers, above the gutter.
            scrollView.layoutSubtreeIfNeeded()
            overlay.frame = scrollView.convert(scrollView.contentView.frame, to: self)
            if subviews.last !== overlay { addSubview(overlay) }
        }
    }
}

/// One tab: a window (grouped with others by native window tabbing) with
/// the editor, line numbers, the optional preview, the find bar and the
/// status bar, for one `EditorDocument`.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSSplitViewDelegate {
    let doc: EditorDocument
    /// The first (or only) pane: its text view, gutter and scroll view.
    let primaryPane = EditorPane(textView: EditorTextView.make())
    var primaryTextView: EditorTextView { primaryPane.textView }
    /// View › Split Editor (SplitEditor.swift): the second pane, nil until
    /// the tab is split and again once it is unsplit.
    var splitEditor: SplitEditor?
    /// The split as it was when the tab closed: it is taken down before
    /// the tab is remembered for Reopen Closed Tab.
    private(set) var closingSplit: SplitEditorState?
    /// The pane commands act on: the focused one (the last one focused,
    /// while the find bar or a panel has the focus). The primary unsplit.
    var activePane: EditorPane { splitEditor?.activePane ?? primaryPane }
    /// The active pane's text view: what commands, Find, Go to Line,
    /// bookmarks and the status bar use. The text storage, undo manager
    /// and line index are the same for both panes; per-view state (the
    /// spelling and grammar marks, the owl) uses `primaryTextView`.
    var textView: EditorTextView { activePane.textView }
    var scrollView: NSScrollView { activePane.scrollView }
    var gutter: GutterView { activePane.gutter }
    /// Both panes when split, else the primary.
    var panes: [EditorPane] {
        guard let s = splitEditor else { return [primaryPane] }
        return [primaryPane, s.second]
    }
    func setGuttersNeedDisplay() {
        primaryPane.gutter.needsDisplay = true
        splitEditor?.second.gutter.needsDisplay = true
    }
    private(set) var lineIndex = LineIndex()
    /// The running Keep / Delete Lines Matching (FilterLines.swift), if any.
    var filterLinesTask: Task<Void, Never>?
    /// `baseAttributes()`, and what it was made from.
    private var baseAttributesCache: (key: BaseAttributesKey, attributes: [NSAttributedString.Key: Any])?
    /// The status pull-downs' inputs when they were last built, and those
    /// menus (`updateStatus()`); for the checks, how often they were built
    /// and skipped.
    struct WeakMenu { weak var menu: NSMenu? }
    private var lastStatusMenus: (key: StatusMenusKey, menus: [WeakMenu])?
    private(set) var statusMenuBuilds = 0
    private(set) var statusMenuSkips = 0
    private(set) var colorizer: SyntaxColorizer!
    /// Built the first time it is used (an NSSearchField and its row cost
    /// ~5 ms of every tab's launch otherwise).
    private(set) lazy var findBar: FindBar = makeFindBar()
    /// Whether the find bar exists and shows (without building it).
    var isFindBarOpen: Bool { findBarBuilt && !findBar.isHidden }
    private var findBarBuilt = false
    private(set) var stack: NSStackView!
    let statusBar = StatusBar()
    let split = PaneSplitView()
    private var container: EditorContainer { primaryPane.container }
    /// The gutter and text (both panes' split view when split): the pane
    /// in `split` the side panels dock around.
    var editorArea: NSView { splitEditor?.view ?? container }
    /// The preview with its header, docked in `split` or in `previewWindow`.
    private(set) var previewPane: PreviewPane?
    /// The web preview (Markdown, HTML), for its JavaScript and network switches.
    var preview: PreviewController? { previewPane?.renderer as? PreviewController }
    /// The detached preview's window (View › Detach Preview).
    private(set) var previewWindow: PreviewWindowController?
    var previewDetached: Bool { previewWindow != nil }
    /// The docked preview's width in points, or nil when it isn't docked
    /// (hidden, detached, or the split has no size yet).
    var dockedPreviewWidth: Double? {
        guard let pane = previewPane, pane.superview === split, !previewDetached else { return nil }
        split.layoutSubtreeIfNeeded()
        let w = pane.frame.width
        guard w.isFinite, w >= 1 else { return nil }
        return w.rounded()
    }
    /// Shown: detached, or docked in this tab's split. By identity, not by
    /// counting the split's panes: Find in Files and the folder sidebar
    /// dock there too.
    var previewVisible: Bool {
        guard let pane = previewPane else { return false }
        return previewDetached || pane.superview === split
    }
    private var previewTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    /// While loading text, edits aren't user changes.
    private(set) var loading = false
    var onChange: ((EditorWindowController) -> Void)?
    var onClose: ((EditorWindowController) -> Void)?
    /// Cedric the owl, while Cedric › Show Cedric is on.
    private(set) var owl: OwlController?
    /// Ask Cedric's panel, made on first use (OwlChatPanel.swift).
    private(set) var owlChat: OwlChatPanel?
    func chatPanel() -> OwlChatPanel {
        if let p = owlChat { return p }
        let p = OwlChatPanel(tab: self)
        owlChat = p
        return p
    }
    /// Spell checking in scope (Spelling.swift).
    private(set) lazy var spelling = EditorSpelling(tab: self)
    /// Fix Typos… while its panel is open (SpellStepPanel.swift).
    var spellStep: SpellStepController?
    var checkDocumentPanel: CheckDocumentController?
    var privateInfoPanel: CheckDocumentController?
    /// Grammar in prose (Grammar.swift), and Fix Grammar… while its panel is open.
    private(set) lazy var grammar: EditorGrammar = {
        let g = EditorGrammar(tab: self)
        primaryTextView.grammar = g
        return g
    }()
    var grammarStep: GrammarStepController?
    /// File › Follow File (EditorTools.swift).
    /// Follow File watches the file itself: no second watch beside it (FileWatch.swift).
    var tail: FileTail? { didSet { if (tail == nil) != (oldValue == nil) { syncFileWatch() } } }
    /// Large mode (LargeDocumentMode.swift): why, and "Turn On Anyway".
    var largeReason: LargeDocument.Reason?
    var largeOverride = false
    /// An edit made the document large; applied on the next turn.
    var largePending = false
    /// Over the auto-review cap (AutoReviewCapMode.swift): Cedric does
    /// nothing on his own for this document. Not large mode.
    var autoReviewCapReason: AutoReviewCap.Reason?
    /// The user confirmed asking Cedric about this capped document (until
    /// its text is replaced: open, reload, restore).
    var autoReviewAskConfirmed = false
    var isLargeDocument: Bool { largeReason != nil }
    let largeBar = LargeDocumentBar()
    /// A file that looks binary (BinaryFile.swift): nil for text.
    var binary: BinaryFileState? {
        didSet {
            // Its text isn't the file's: no save, no line-ending change (BinaryHeldPolicy).
            doc.saveBlockedAsBinary = binaryBlocksSave
            statusBar.lineEndingButton.isEnabled = BinaryHeldPolicy.allowsLineEndingConversion(binaryBlocksSave: binaryBlocksSave)
            if oldValue != nil, binary == .editable, doc.missingOnDisk { showMissingBar() }
        }
    }
    /// Its bar, built only for such a file.
    var binaryBar: BinaryFileBar?
    /// The hex view that stands in for the editor while a binary file is
    /// held (HexView.swift); nil otherwise.
    var hexPane: HexPane?
    /// The hex find bar's results while it is open (HexFindBar.swift).
    var hexFind: HexFindState?
    /// The file can't be written (ReadOnlyFile.swift): permissions, locked,
    /// or a read-only volume; nil when it can (or the tab has no file).
    var fileReadOnly: FileWriteAccess.Blocked?
    /// Allow Editing on a read-only file: the buffer takes typing; Save
    /// still won't write over the file and Apply stays off.
    var readOnlyEditingAllowed = false
    /// Its bar, built when first needed.
    var readOnlyBar: NoticeBar?
    /// "Follow stopped: …" (EditorTools.swift), and what a change of the file's URL means now:
    /// a Save As sets it while it writes; otherwise a rename or move.
    var followStoppedBar: NoticeBar?
    var followURLChange: FollowStop = .movedOrRenamed
    /// "This file isn’t valid UTF-8…" and "mixed line endings" (FileNotices.swift).
    var encodingBar: NoticeBar?
    var lineEndingBar: NoticeBar?
    /// "Unsaved work isn’t being backed up" (AppDelegate.noteSessionSave):
    /// a bar of its own, so another notice never hides it.
    var backupBar: NoticeBar?
    /// Keep / Keep Mixed was chosen: the bar stays away for this tab.
    var encodingNoticeKept = false
    var lineEndingNoticeKept = false
    /// A mixed file's breaks that edits took, waiting for the undo or redo
    /// that puts their text back, and what undo and redo inserted so far
    /// (LineBreakTracking.swift).
    var pendingBreaks: [(location: Int, removed: [Int])] = []
    var undoInserted: [NSRange] = []
    /// Reload's ⌘Z (or redo): the format the text it brings back had.
    var pendingFormatSnapshot: DocumentFormat?
    /// The line endings the status bar and the mixed bar last showed
    /// (`lineEndingShown`): an edit or undo that changes them refreshes the bar.
    var lastLineEndingShown: (ending: LineEnding, mixed: Bool)?
    /// A whole-line edit about to be made that keeps every line
    /// (LineBreaks.keepsLines): the range it replaces and its breaks' kinds.
    var keptLineBreaks: (range: NSRange, kinds: [LineEnding])?
    /// "Changed on disk — Reload / Keep Mine" (DiskChange.swift), built when first needed.
    var diskBar: NoticeBar?
    /// The Changed on disk bar is up because the file is now another kind (a clean tab's reload asked first).
    var diskFormatChanged = false
    /// Background catch-up reads (reloadIfChangedOnDisk(inBackground:))
    /// not yet back on the main thread; the checks wait for none.
    var catchUpReads = 0
    /// A big file's bytes are being compared off the main thread (`reloadIfChangedOnDisk`).
    private var comparingContent = false
    /// What that comparison is for, while it runs.
    private var comparingFor: DiskCheck.Purpose?
    /// Counts looks at the file, so a slow comparison's answer is dropped
    /// when a later look (the file gone, say) has been acted on.
    private var diskLooks = 0
    /// A save's, the conflict sheet's or Keep Mine's check of a big file,
    /// running off the main thread (`checkOffMain`).
    private(set) var offMainCheck: OpenProgressPanel?
    /// That check is for a write (⌘S, Keep), not only for a question.
    private var offMainCheckSaves = false
    /// The tab was closed while a save's check ran: it closes once saved.
    private var closeOnceSaved = false
    /// The find bar's search or Replace All now running off the main
    /// thread (Find section), and the typing pause it waits out first.
    var findToken: FindCancelToken?
    /// Next / Previous presses, one step searching at a time (FindStepper).
    var findStepper = FindStepper()
    var findDebounce: DispatchWorkItem?
    /// The find bar's count, made again once typing in the text pauses.
    private var findRecount: DispatchWorkItem?
    /// How long the last search took, its wait included.
    private var lastFindTime: TimeInterval = 0
    /// Bookmark All Matches' search running off the main thread (EditingFeatures.swift).
    var bookmarkToken: FindCancelToken?
    /// Watches this tab's file for changes by other processes (FileWatch.swift).
    var fileWatch: FileChangeWatch?
    var fileWatchClosed = false
    /// The file changed while this tab was hidden: checked when it is shown.
    var diskCheckPending = false
    let missingFileProbe = MissingFileProbe()
    /// For the checks: watch events acted on at once, and deferred to show.
    var fileWatchChecks = 0
    var fileWatchDeferrals = 0
    /// A one-off notice in this tab (the closed-tab "not saved" notice).
    var noticeBar: NoticeBar?
    /// View › Context Bar (ContextBar.swift): nil while it is off or the
    /// file type has no set.
    var contextBar: ContextBarView?
    /// The title bar's Preview eye; nil until the file has a preview.
    var previewEye: PreviewEyeAccessory?
    /// Highlight-all, marks, bookmarks and the other editing extras
    /// (EditingFeatures.swift).
    let editing = EditingState()
    /// Branch, change bars and GitHub links (GitIntegration.swift); made
    /// after the first frame, for files only.
    var gitState: GitTabState?
    /// Every gitStateChanged() (a gutter and status bar redraw), for the checks.
    var gitStateChanges = 0
    /// Which lines are in fenced code, for the Markdown editing keys
    /// (cached per line start; dropped from an edited line down).
    let fences = FenceIndex()
    /// The Markdown outline sidebar (OutlineSidebar.swift).
    let outline = OutlineState()
    /// `[[` completion and Backlinks (WikiLinksApp.swift, BacklinksSidebar.swift).
    let wiki = WikiTabState()
    /// The owl's disk facts (OwlFacts.swift), made when first asked.
    var fileProbe: FileProbe?
    /// The file has the quarantine attribute (read after open, OwlFacts.swift).
    var quarantined = false
    /// The .editorconfig values for `editorConfigFor` (OwlFacts.swift).
    var editorConfigValues: EditorConfig.Values?
    var editorConfigFor: URL?
    var editorConfigPending: URL?
    var editorContainer: EditorContainer { container }
    /// Code folding (Folding.swift): nil until the first fold.
    var folding: FoldingController?
    /// How long the last Fold All / Fold to Level took (the folding check logs it).
    var lastFoldAllMs: Double = 0
    /// How long laying out the last split's new pane took (the split check logs it).
    var lastSplitLayoutMs: Double = 0
    /// True after the first `applyAppearance`. `setText` on a live tab uses it
    /// so the initial load (setText, then applyAppearance) does not apply twice
    /// before the first frame.
    private var didApplyAppearance = false

    /// What a background open worked out off the main thread for the
    /// text it hands the window: its line index and, for a long text, the
    /// saved-text fingerprint (EditedState).
    struct PreparedText: Sendable {
        let lineIndex: LineIndex
        let fingerprint: TextFingerprint?
    }

    init(doc: EditorDocument, text: String, prepared: PreparedText? = nil) {
        self.doc = doc
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "CedricEditor"
        window.minSize = NSSize(width: 420, height: 240)
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        OpenSignpost.interval("build views") { buildViews() }
        // The text gets the keyboard when the tab is first shown. Without
        // this AppKit picks the first view of the key-view loop, and with
        // Full Keyboard Access on that is a button: the Context Bar's
        // heading pull-down (0.4.0, on by default for Markdown) or the
        // folder sidebar's close button, so typing missed the text.
        window.initialFirstResponder = primaryTextView
        PerfTrace.mark("build_views")
        colorizer = SyntaxColorizer(textView: primaryTextView, language: doc.language)
        primaryTextView.language = doc.language
        // [weak self] everywhere a view keeps a closure: AppKit can keep a
        // closed tab's window and views alive (and drawing) after this
        // controller is gone, and an unowned self there aborted the app.
        colorizer.lineIndexProvider = { [weak self] in self?.lineIndex ?? LineIndex() }
        textView.contentStorage?.lineRange = { [weak self] offset in
            guard let self else { return nil }
            let index = self.lineIndex
            guard index.length == self.textView.textStorage?.length else { return nil }
            let line = index.line(containing: offset)
            return NSRange(location: index.starts[line], length: index.lineLength(line))
        }
        doc.currentText = { [weak self] in self?.textView.textStorage?.mutableString }
        OpenSignpost.interval("setText") { setText(text, prepared: prepared) }
        OpenSignpost.interval("applyAppearance") { applyAppearance() }
        PerfTrace.mark("apply_appearance")
        observe()
        OpenSignpost.interval("context bar") { updateContextBar() }
        updateTitle()
        OpenSignpost.interval("owl visible") { setOwlVisible(Settings.shared.showOwl) }
        PerfTrace.mark("owl")
        OpenSignpost.interval("write access") { recheckWriteAccess() }
        AfterFirstFrame.run { [weak self] in OpenSignpost.interval("git tab shown") { self?.gitTabShown() } }
        // Not on the launch path: one descriptor per open file (FileWatch.swift).
        doc.onFileURLChange = { [weak self] in self?.enforceFollowRule(); self?.syncFileWatch(); self?.retargetHex() }
        AfterFirstFrame.run { [weak self] in self?.syncFileWatch() }
        // The visible text's misspellings as soon as the first frame is up
        // (AppKit's own first pass comes about 1 s after layout).
        AfterFirstFrame.run { [weak self] in OpenSignpost.interval("spelling visible") { self?.spelling.checkVisibleNow() } }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Views

    /// Wires one pane's text view, scroll view and gutter to this tab
    /// (the primary at build time; the second pane on split).
    func configure(_ pane: EditorPane) {
        let textView = pane.textView, scrollView = pane.scrollView, gutter = pane.gutter
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder
        textView.delegate = self
        textView.onFocus = { [weak self] tv in self?.paneFocused(tv) }
        // A hidden tab's window is ordered in and still draws when the system appearance
        // flips: only the tab on screen applies from here. `appearanceStale` first: this runs
        // on every draw (typing, scrolling, live resize) and `isShownTab` builds an array.
        textView.onWillShow = { [weak self] in
            guard let self, self.appearanceStale else { return }
            if self.isShownTab { self.applyStaleAppearance() } else { self.watchTabSelection() }
        }
        textView.onCutLine = { [weak self] in self?.cutLine() }
        textView.indentation = { [weak self] in self?.indentation ?? Settings.shared.defaultIndentation }
        textView.onShiftLines = { [weak self] right in self?.shiftLines(right: right) }
        textView.tabInsertsSpaces = { [weak self] in self?.tabKeyInsertsSpaces ?? false }
        textView.onEdit = { [weak self] e, name in self?.apply(e, actionName: name) }
        textView.inFence = { [weak self] offset in
            guard let self else { return false }
            let index = self.lineIndex
            guard index.length == self.primaryTextView.textStorage?.length else { return false }
            return self.fences.isInFence(self.primaryTextView.string as NSString, index: index, line: index.line(containing: offset))
        }
        textView.onImages = { [weak self] files, bitmap, at in self?.insertImages(files, bitmap: bitmap, at: at) }
        textView.onDropFiles = { urls in FileDrop.open(urls) }
        textView.lineStartFor = { [weak self] offset in
            guard let index = self?.lineIndex, index.lineCount > 0 else { return 0 }
            return index.starts[index.line(containing: offset)]
        }
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        gutter.textView = textView
        gutter.clipsToBounds = true
        gutter.lineIndex = { [weak self] in self?.lineIndex ?? LineIndex() }
        gutter.bookmarks = { [weak self] in self?.editing.bookmarks ?? Bookmarks() }
        gutter.onClickLine = { [weak self] line in self?.toggleBookmark(line: line) }
        gutter.onClickFold = { [weak self] line in self?.toggleFold(line: line) ?? false }
        gutter.foldMarks = { [weak self] hovering in self?.foldMarks(hovering: hovering) }
        gutter.gitChanges = { [weak self] in
            guard let git = self?.gitState, git.showsGutter else { return nil }
            return git.changes
        }
        if !editing.writing.isOff { wireWriting(pane) }
    }

    private func buildViews() {
        guard let window else { return }
        configure(primaryPane)

        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(container)

        largeBar.isHidden = true
        largeBar.onTurnOn = { [weak self] in self?.turnOnExtras() }
        let stack = FileDropStackView(views: [largeBar, split, statusBar])
        // A file or folder dropped beside the text (gutter, status bar) opens too.
        stack.onDropFiles = { urls in FileDrop.open(urls) }
        stack.acceptFileDrops()
        self.stack = stack
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.detachesHiddenViews = true
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        split.setContentHuggingPriority(.init(1), for: .vertical)
        window.contentView = stack
        configureStatusBar()
        // The status items follow the editor column (a docked preview or a
        // folder sidebar beside it has none of them under it).
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(editorColumnMoved(_:)),
                                               name: NSView.frameDidChangeNotification, object: container)
    }

    @objc func editorColumnMoved(_ note: Notification) { alignStatusBar() }

    /// Insets the status bar's items to the editor column's span in the split.
    /// The column is the editor, or with a split editor both of its panes.
    func alignStatusBar() {
        let column = hexPane ?? editorArea
        let f = column.superview === split ? column.frame : split.bounds
        statusBar.setInsets(left: max(0, f.minX), right: max(0, split.bounds.width - f.maxX))
    }

    private func makeFindBar() -> FindBar {
        let findBar = FindBar()
        findBar.isHidden = true
        findBar.onChange = { [weak self] in self?.findChanged() }
        findBar.onFind = { [weak self] back in self?.find(backwards: back) }
        findBar.onReplace = { [weak self] in self?.replaceOne() }
        findBar.onTemplateChange = { [weak self] in self?.refreshReplaceState() }
        findBar.onReplaceAll = { [weak self] in self?.replaceAll() }
        findBar.onClose = { [weak self] in self?.hideFindBar() }
        // Between the large-document bar and the editor.
        stack.insertArrangedSubview(findBar, at: 1)
        findBarBuilt = true
        return findBar
    }

    private func observe() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: textView.textStorage, queue: nil) { [weak self] n in
            MainActor.assumeIsolated { self?.storageEdited() }
        })
        observePane(primaryPane)
        // The end of an undo or redo: breaks it brought back (LineBreakTracking.swift).
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] n in
                let source = (n.object as AnyObject?).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self, let um = self.textView.undoManager, source == ObjectIdentifier(um) else { return }
                    self.undoOrRedoEnded()
                    self.readOnlyAfterUndo()
                }
            })
        }
        // Before one: a read-only file's text takes it (ReadOnlyFile.swift).
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] n in
                let source = (n.object as AnyObject?).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self, let um = self.textView.undoManager, source == ObjectIdentifier(um) else { return }
                    self.undoWillStart()
                }
            })
        }
        observers.append(nc.addObserver(forName: .cedricAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        })
        observers.append(nc.addObserver(forName: .cedricContextBarChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateContextBar() }
        })
        observers.append(nc.addObserver(forName: .cedricFocusUnitChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyFocusNow(force: true) }
        })
    }

    /// One pane's scrolling and resizing (its observers live and go with the pane).
    func observePane(_ pane: EditorPane) {
        let nc = NotificationCenter.default
        let scrollView = pane.scrollView, textView = pane.textView
        // Before NSTextView registers its undo (LineBreakTracking.swift,
        // EditingFeatures.swift).
        textView.beforeChange = { [weak self] ranges, strings in
            self?.textWillChange(ranges)
            self?.bookmarksWillChange(ranges, strings)
        }
        // A script may have made the file writable while this window stayed in front.
        textView.keyWhileLocked = { [weak self] in
            guard let self, self.fileBlocksTyping else { return }
            self.recheckWriteAccess()
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        textView.onHeading = { [weak self, weak pane] end in
            guard let self, let pane else { return }
            if let end { self.headTo(end, in: pane) } else { self.stopHeading(pane) }
        }
        // The wheel, the trackpad or the scroll bar takes over from Home and End.
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
            pane.observers.append(nc.addObserver(forName: name, object: scrollView, queue: .main) { [weak self, weak pane] _ in
                MainActor.assumeIsolated { if let pane { self?.stopHeading(pane) } }
            })
        }
        pane.observers.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self, weak pane] _ in
            MainActor.assumeIsolated { if let pane { self?.scrolled(pane) } }
        })
        // The owl's overlay sits on the primary pane: its caret check runs
        // again once TextKit has laid out a new viewport there.
        textView.onViewportLayout = { [weak self, weak pane] in
            MainActor.assumeIsolated { if let pane, pane === self?.primaryPane { self?.owl?.paneLayoutChanged() } }
        }
        scrollView.postsFrameChangedNotifications = true
        pane.observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView, queue: .main) { [weak self, weak pane] _ in
            MainActor.assumeIsolated {
                guard let pane, let self else { return }
                if self.editing.writing.typewriter { self.updateTypewriterInset(pane) }
                self.keepAnchor(pane)
            }
        })
        pane.observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: textView, queue: .main) { [weak self, weak pane] _ in
            MainActor.assumeIsolated {
                // TextKit 2 re-estimates heights as it lays out, which resizes
                // the text view and would slide a different line under the
                // same scroll offset: keep the top line where it was.
                guard let pane else { return }
                self?.keepAnchor(pane)
                pane.gutter.needsDisplay = true
                self?.colorizer.scheduleViewport()
            }
        })
        pane.observers.append(nc.addObserver(forName: NSTextView.willSwitchToNSLayoutManagerNotification, object: textView, queue: .main) { _ in
            FileHandle.standardError.write(Data("warning: text view fell back to TextKit 1\n".utf8))
        })
    }

    // MARK: Text

    /// Replaces the whole text (open, reload, restore): not a user edit.
    /// `prepared`: its line index (and saved-text fingerprint), made off
    /// the main thread by a background open.
    func setText(_ text: String, prepared: PreparedText? = nil) {
        // The words Fix Typos queued belong to the old text (a stale Change would overwrite the new).
        spellStep?.closeWithTab()
        loading = true
        doc.detectedIndentation = nil
        // Large mode first, so TextKit never lays out a huge line whole.
        let ns = text as NSString
        let incoming = prepared.map(\.lineIndex).flatMap { $0.length == ns.length ? $0 : nil }
            ?? OpenSignpost.interval("line index") { LineIndex(ns) }
        let large = LargeDocument.setupDecision(for: incoming)
        OpenSignpost.interval("large mode") { applyLargeMode(large.reason, newText: true, chunks: large.needsChunks) }
        PerfTrace.mark("large_check")
        let attrs = baseAttributes()
        let storage = textView.textStorage!
        OpenSignpost.interval("set storage") {
            storage.beginEditing()
            storage.setAttributedString(NSAttributedString(string: text, attributes: attrs))
            storage.endEditing()
        }
        PerfTrace.mark("set_text_storage")
        // The storage holds exactly `text`: its index is the one just made.
        lineIndex = incoming.length == storage.length ? incoming : LineIndex(storage.string as NSString)
        updateAutoReviewCap(newText: true)
        fences.invalidateAll()
        folding?.reset()
        PerfTrace.mark("line_index")
        editing.bookmarks.clamp(lineCount: lineIndex.lineCount)
        for pane in panes {
            pane.textView.typingAttributes = attrs
            pane.textView.setSelectedRange(NSRange(location: 0, length: 0))
        }
        textView.undoManager?.removeAllActions()
        pendingBreaks = []
        pendingFormatSnapshot = nil
        loading = false
        // Opening is the first setText, before the appearance is applied,
        // and there are no proposals yet. A later replacement (disk reload,
        // encoding reopen, Follow File reset) drops every pending card and
        // moves the generation: a `.lines` proposal matches a stored offset,
        // and the new buffer can hold the same substring there. Follow's
        // Apply button otherwise stayed enabled until the next refresh.
        if didApplyAppearance {
            doc.noteBufferReplacement()
            owlChat?.documentBufferReplaced()
        } else {
            // Opening: the text undo comes back to (a clean tab only).
            doc.rebaseIfClean(fingerprint: prepared?.fingerprint)
        }
        // The storage already has `editorFont`. Crossing the large-document
        // boundary (either way) leaves `textView.font` on the previous face,
        // and the gutter, Readable Width and typewriter metrics read that.
        if ProseFont.replacementNeedsAppearance(viewFontMatchesEditor: textView.font == editorFont,
                                                didApplyAppearance: didApplyAppearance) {
            let font = editorFont
            let attrs = baseAttributes()
            for tv in panes.map(\.textView) {
                tv.font = font
                tv.typingAttributes = attrs
            }
            applyReadableWidth()
            for pane in panes { updateTypewriterInset(pane) }
        }
        updateGutterWidth()
        OpenSignpost.interval("highlighting") { colorizer.recolorAll() }
        PerfTrace.mark("recolor_all")
        OpenSignpost.interval("status") { updateStatus() }
        PerfTrace.mark("status")
        gitState?.scheduleRefresh()
        // Opening or reloading is not writing: this count is the baseline.
        OpenSignpost.interval("word count baseline") { armDailyBaseline() }
        // Not valid UTF-8, or mixed line endings: say so (FileNotices.swift).
        refreshFileNotices()
    }

    var text: String { textView.string }

    /// The tab's font: Settings' prose font for Markdown and plain text
    /// when "Use a prose font" is on (0.4.1), else the monospaced editor
    /// font. A large document (large mode, even after Turn On Anyway) keeps
    /// the monospaced font: laying out a 600,000-character line in a
    /// proportional font made typing 20-29 % slower (perf-compare).
    var editorFont: NSFont { largeReason != nil ? Settings.shared.font : Settings.shared.font(for: doc.language) }

    /// The text's own attributes: the tab's font, tab stops a tab width of
    /// spaces apart and the theme's text colour. Made again only when one
    /// of those changes: measuring the spaces with CoreText ran on every
    /// selection change.
    func baseAttributes() -> [NSAttributedString.Key: Any] {
        let key = BaseAttributesKey(font: editorFont, tabWidth: tabWidth, foreground: palette.foreground)
        if let cached = baseAttributesCache, cached.key == key { return cached.attributes }
        let para = NSMutableParagraphStyle()
        let space = (String(repeating: " ", count: key.tabWidth) as NSString).size(withAttributes: [.font: key.font]).width
        para.tabStops = []
        para.defaultTabInterval = space
        // Immutable: every caller shares this one.
        let attributes: [NSAttributedString.Key: Any] = [.font: key.font, .paragraphStyle: para.copy() as! NSParagraphStyle,
                                                         .foregroundColor: NSColor(hex: key.foreground)]
        baseAttributesCache = (key, attributes)
        return attributes
    }

    /// For the checks: the next `baseAttributes()` and `updateStatus()`
    /// build afresh, as before they were cached.
    func forgetStatusAndAttributeCachesForChecks() {
        baseAttributesCache = nil
        lastStatusMenus = nil
    }

    /// What `baseAttributes()` is made from.
    struct BaseAttributesKey: Equatable {
        let font: NSFont
        let tabWidth: Int
        let foreground: UInt32
    }

    /// Where the last edit began and how much it inserted (the language
    /// sniff only reads the start; a paste sniffs at once).
    private var lastEditLocation = 0
    private var lastEditLength = 0
    /// Character edits seen by the storage, and how many textDidChange has
    /// handled: NSTextView's undo and redo change the text without calling
    /// textDidChange, so storageEdited catches up for them on the next turn
    /// (else an undo after a save left the tab marked saved, and its text
    /// unsaved).
    private var storageEdits = 0
    /// Character edits so far (large mode's queued steps check nothing
    /// changed in between).
    var textEditCount: Int { storageEdits }
    private var handledEdits = 0
    private var sniffTimer: Timer?

    /// Auto-detection for an untitled tab (see textDidChange).
    func sniffLanguage() {
        sniffTimer?.invalidate()
        sniffTimer = nil
        guard doc.fileURL == nil, !extrasPaused, doc.languageChoice.textChanged(textView.string, isUntitled: true) else { return }
        languageChanged()
    }

    private func storageEdited() {
        guard let storage = textView.textStorage, storage.editedMask.contains(.editedCharacters) else { return }
        // The text the first-frame spell check saw has changed.
        primaryTextView.spellCoverage.clear()
        let edited = storage.editedRange
        let delta = storage.changeInLength
        // Every change, loading or not: a long saved text is chunk hashes,
        // and the document has to know where the text can differ from it.
        doc.noteStorageEdit(edited, delta: delta)
        let oldRange = NSRange(location: edited.location, length: edited.length - delta)
        let oldLines = lineIndex.lineCount
        lastEditLocation = edited.location
        lastEditLength = edited.length
        editing.documentCounts = nil
        // Bookmarks follow their lines (EditingFeatures.swift).
        var bookmarkEdit: (first: Int, removed: Int, wholeLines: Bool)?
        if !loading, !editing.bookmarks.isEmpty {
            let a = lineIndex.line(containing: oldRange.location), b = lineIndex.line(containing: NSMaxRange(oldRange))
            bookmarkEdit = (a, b - a, lineIndex.starts[a] == oldRange.location && lineIndex.starts[b] == NSMaxRange(oldRange))
        }
        // A mixed file's odd breaks move with their "\n" (LineBreakTracking.swift).
        if !loading, doc.lineBreaks != nil { trackLineBreaks(oldRange, edited) }
        primaryTextView.textEdited(oldRange: oldRange, newLength: edited.length)
        splitEditor?.second.textView.textEdited(oldRange: oldRange, newLength: edited.length)
        if let folding, !loading { folding.textEdited(oldRange: oldRange, newLength: edited.length, storage: storage) }
        let first = lineIndex.replace(oldRange, newLength: edited.length, in: storage.string as NSString)
        fences.invalidate(fromLine: first)
        if loading { return }
        spellStep?.textEdited(oldRange, newLength: edited.length)
        if !primaryTextView.grammarRanges.isEmpty { grammar.textEdited(oldRange, newLength: edited.length) }
        grammarStep?.textEdited(oldRange, newLength: edited.length)
        if let chat = owlChat, chat.hasProposals { DispatchQueue.main.async { MainActor.assumeIsolated { chat.documentEdited() } } }
        storageEdits += 1
        let seen = storageEdits
        // Only undo and redo: Follow File appends on purpose without a
        // user change (the tab stays clean).
        if let um = textView.undoManager, um.isUndoing || um.isRedoing {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.handledEdits < seen, self.window != nil else { return }
                self.textDidChange(Notification(name: NSText.didChangeNotification, object: self.textView))
            }
        }
        if let e = bookmarkEdit {
            editing.bookmarks.adjust(firstLine: e.first, removed: e.removed, inserted: lineIndex.lineCount - oldLines + e.removed,
                                     wholeLines: e.wholeLines)
        }
        colorizer.textDidChange(firstLine: first, lastLine: lineIndex.line(containing: NSMaxRange(edited)),
                                lineDelta: lineIndex.lineCount - oldLines, lineCount: lineIndex.lineCount)
        if lineIndex.lineCount != oldLines { updateGutterWidth() }
        gitState?.edited(firstLine: first, lineDelta: lineIndex.lineCount - oldLines)
        checkLargeAfterEdit(lines: lineIndex.lines(from: first, throughEditIn: edited))
    }

    func textDidChange(_ notification: Notification) {
        guard !loading else { return }
        handledEdits = storageEdits
        let wasDirty = doc.isDirty
        doc.noteChange()
        if wasDirty != doc.isDirty {
            updateTitle()
            // The bar says whether there are unsaved edits (astra-743).
            if doc.changedOnDisk, !doc.missingOnDisk, diskBar?.isHidden == false { showDiskBar() }
        }
        // An untitled tab nobody picked a language for follows what is
        // typed or pasted (LanguageChoice): a paste at once, typing when
        // it pauses. The sniff reads the first 4 KB, so edits further down
        // skip it.
        // A paste may bring the first indented lines: look again when needed.
        if lastEditLength > 1, case .some(nil) = doc.detectedIndentation { doc.detectedIndentation = nil }
        if doc.fileURL == nil, doc.languageChoice.isAuto, lastEditLocation < 4096, !extrasPaused {
            sniffTimer?.invalidate()
            if lastEditLength > 1 {
                sniffLanguage()
            } else {
                let t = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sniffLanguage() }
                }
                RunLoop.main.add(t, forMode: .common)
                sniffTimer = t
            }
        }
        setGuttersNeedDisplay()
        editingTextChanged()
        updateStatus()
        scheduleFindRecount()
        refreshLineEndingNoticeIfChanged()
        schedulePreview()
        outlineTextChanged()
        wikiTextChanged()
        // Before the owl hears of the edit: a paste may take it over the cap.
        updateAutoReviewCap(newText: false)
        if let owl {
            owl.noteTyping()
            OwlHub.shared.activity(in: self)
        }
        grammar.schedule()
        onChange?(self)
        // Today's words: one count after typing pauses, not on this keystroke.
        scheduleDailyWords()
    }

    /// Folding: a key move skips hidden text, anything else opens it (Folding.swift).
    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRanges oldSelectedCharRanges: [NSValue],
                  toCharacterRanges newSelectedCharRanges: [NSValue]) -> [NSValue] {
        guard let folding else { return newSelectedCharRanges }
        return folding.selectionWillChange(from: oldSelectedCharRanges, to: newSelectedCharRanges,
                                           byKey: (textView as? EditorTextView)?.keyNavigating ?? false)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        // New text starts in the theme's text colour, never in the colour
        // of the token before the caret (or a default black); the
        // highlighter recolours it a moment later.
        let tv = notification.object as? EditorTextView ?? textView
        if !tv.hasMarkedText() { tv.typingAttributes = baseAttributes() }
        // An edit in one pane moves the other's selection too: the status
        // bar and the highlights follow the active pane only.
        guard tv === textView else { (tv.enclosingScrollView?.superview as? EditorContainer)?.gutter.needsDisplay = true; return }
        contextBar?.refreshInlineSelectionStates()
        updateStatus()
        gutter.needsDisplay = true
        owl?.caretMoved(byUser: true)
        scheduleHighlights()
        updateBracketMatch()
        updateOutlineCurrent()
        wikiSelectionChanged()
        if !editing.writing.isOff { writingSelectionChanged() }
    }

    /// A pane's top line when the user last scrolled it (`pane.anchorLine`)
    /// is kept there when the window is resized (re-wrapping would
    /// otherwise drift the view).
    private func keepAnchor(_ pane: EditorPane) {
        guard !pane.restoringAnchor, pane.headingTo == nil, pane.anchorLine > 0, topLine(in: pane) != pane.anchorLine else { return }
        pane.restoringAnchor = true
        scrollToLine(pane.anchorLine, in: pane)
        pane.restoringAnchor = false
    }

    private func scrolled(_ pane: EditorPane) {
        if !pane.restoringAnchor { pane.anchorLine = topLine(in: pane) }
        waitForRest(pane)
        colorizer.scheduleViewport()
        // Once more after TextKit has laid out the new viewport.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak pane] in
            self?.colorizer.colorViewport()
            pane?.gutter.needsDisplay = true
            // Mark All's marks show in both panes of a split (astra-398).
            if let self, pane === self.activePane || self.hasMarks { self.refreshHighlights() }
            self?.scheduleFocus()
        }
        pane.gutter.needsDisplay = true
        // The preview and the owl follow the active pane (the owl's
        // overlay is on the primary: only that one moves it).
        if pane === activePane { syncPreviewScroll() }
        guard pane === primaryPane else { return }
        owl?.caretMoved()
        if owl != nil { OwlHub.shared.visibleChanged(in: self) }
    }

    // MARK: Appearance

    var palette: EditorPalette { Settings.shared.palette(for: window?.effectiveAppearance) }

    /// A theme, font or size change reached this tab while it was not the
    /// one on screen (a background tab, a minimized window): its colours,
    /// font and the rewrite of the whole text storage wait until it is
    /// shown (`applyStaleAppearance`). A 50 MB log in a hidden tab
    /// otherwise had every character's attributes rewritten, and TextKit's
    /// element index rebuilt, on each Light/Dark flip (0.6.5).
    private(set) var appearanceStale = false
    /// For the checks: `applyAppearance` runs that did the full work, and
    /// the ones that were deferred.
    private(set) var appearanceApplies = 0
    private(set) var appearanceDeferrals = 0
    private var gitSettingHandledWhileStale = false
    private(set) var appearanceWholePassesSkipped = 0

    /// Whether this tab is on screen: the selected tab of its group, or a
    /// lone window that is visible.
    var isShownTab: Bool {
        guard let w = window else { return false }
        if let g = w.tabGroup, g.windows.count > 1 { return g.selectedWindow === w && !w.isMiniaturized }
        return w.isVisible && !w.isMiniaturized
    }

    /// Selecting this tab (a click, ⌃Tab, ⇧⌘], the app's own code) changes
    /// its group's `selectedWindow` before anything is drawn, and needs no
    /// key window or event: the one place that catches every way in.
    private var tabSelectionWatch: (group: NSWindowTabGroup, token: NSKeyValueObservation)?

    fileprivate func watchTabSelection() {
        guard let group = window?.tabGroup else { tabSelectionWatch = nil; return }
        if tabSelectionWatch?.group === group { return }
        let token = group.observe(\.selectedWindow, options: []) { [weak self] _, _ in
            MainActor.assumeIsolated { if self?.isShownTab == true { self?.applyStaleAppearance() } }
        }
        tabSelectionWatch = (group, token)
    }

    /// Runs the deferred `applyAppearance`, synchronously, as the tab is
    /// shown: from the text view just before it lays out or draws, and from
    /// becoming key (before the first frame, so no wrong-colour flash).
    func applyStaleAppearance() {
        guard appearanceStale else { return }
        applyAppearance(force: true)
    }

    func applyAppearance(force: Bool = false) {
        let s = Settings.shared
        // Cheap, and the tab bar follows the selected window's appearance.
        window?.appearance = s.windowAppearance
        if !force, didApplyAppearance, !isShownTab {
            appearanceStale = true
            appearanceDeferrals += 1
            watchTabSelection()
            // Not a look: "Show git changes" arrives by this same notification and a hidden tab
            // drops (or starts) its git work at once, as before; the apply later skips it.
            if let git = gitState {
                git.settingChanged()
                gitSettingHandledWhileStale = true
            }
            return
        }
        appearanceStale = false
        tabSelectionWatch = nil   // nothing left to wait for; the next deferral watches again
        appearanceApplies += 1
        let p = palette
        for pane in panes { applyPaneAppearance(pane, palette: p) }
        statusBar.background = NSColor(hex: p.statusBar)
        contextBar?.applyPalette(p)
        hexPane?.applyPalette(p)
        if editing.writing.focus { applyFocusNow(force: true) }
        // Font and foreground over the whole text: one attribute run.
        let attrs = baseAttributes()
        let font = editorFont
        if let storage = textView.textStorage, storage.length > 0,
           (storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) != font
            || (storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) != NSColor(hex: p.foreground) {
            // Only the colour changed (a theme flip) and the colorizer is about to paint the
            // whole text in it (`colorizer.setPalette` below: `recolorAll`): one whole-text
            // pass instead of two, each of which makes TextKit rebuild its element index.
            let fontKept = (storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) == font
            let colorizerPaintsAll = !colorizer.paused && !primaryTextView.hasMarkedText() && !textView.hasMarkedText()
            // The skipped setAttributes also carried the paragraph style (tab interval): that stays
            // right only because `tabWidthChanged()` below rewrites it when it differs, so keep
            // that call after this block. The marked-text test covers both panes: a split's
            // second pane shares this storage (EditorTextView.make(sharing:)), `textView` is the
            // active pane and `primaryTextView` the first.
            if fontKept, colorizerPaintsAll {
                appearanceWholePassesSkipped += 1
            } else {
            loading = true
            storage.beginEditing()
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
            loading = false
            }
        }
        for tv in panes.map(\.textView) {
            // On a plain-text view `font` and `textColor` write over the whole text storage (and
            // read it back): after the pass above the text has both already. Setting them again
            // was two more whole-text attribute edits, each one a TextKit element-index rebuild
            // (0.6.5). An empty text takes them for what the next typing gets.
            if tv.font != font { tv.font = font }
            if tv.textStorage?.length == 0 { tv.textColor = NSColor(hex: p.foreground) }
            tv.typingAttributes = attrs
        }
        tabWidthChanged()
        applyWrap(s.wrapLines)
        updateGutterWidth()
        colorizer.setPalette(p)
        statusBar.zoom.stringValue = "\(Int((s.fontSize / Settings.defaultFontSize * 100).rounded()))%"
        panes.forEach { $0.textView.needsDisplay = true }
        splitEditor?.applyPalette(p)
        if previewVisible { renderPreview() }
        outline.sidebar?.applyPalette(p)
        wiki.backlinks?.applyPalette(p)
        wiki.tags?.applyPalette(p)
        owl?.layoutViews()
        spelling.apply()
        if gitSettingHandledWhileStale { gitSettingHandledWhileStale = false } else { gitState?.settingChanged() }
        // Grammar waits for the first frame (a pass is scheduled, never run, here).
        AfterFirstFrame.run { [weak self] in self?.grammar.apply() }
        didApplyAppearance = true
    }

    /// One pane's colours and switches (applyAppearance; a new second pane).
    func applyPaneAppearance(_ pane: EditorPane, palette p: EditorPalette) {
        let s = Settings.shared
        let textView = pane.textView
        textView.palette = p
        textView.backgroundColor = NSColor(hex: p.background)
        pane.scrollView.backgroundColor = NSColor(hex: p.background)
        textView.insertionPointColor = NSColor(hex: p.caret)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(hex: p.selection)]
        textView.showInvisibles = s.showInvisibles
        pane.gutter.palette = p
        pane.container.showsGutter = s.showLineNumbers
    }

    private(set) var wrapsLines = true

    /// Perf experiments only (CEDRIC_PERF_WRAP).
    func forceWrapForPerf(_ wrap: Bool) { applyWrap(wrap) }

    private func applyWrap(_ wrap: Bool) {
        wrapsLines = wrap
        for pane in panes { applyWrap(wrap, to: pane) }
    }

    func applyWrap(_ wrap: Bool, to pane: EditorPane) {
        let textView = pane.textView, scrollView = pane.scrollView
        guard let container = textView.textContainer else { return }
        if wrap {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            container.widthTracksTextView = true
            textView.frame.size.width = scrollView.contentSize.width
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            container.widthTracksTextView = false
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        applyReadableWidth(to: pane)
    }

    func updateGutterWidth() {
        let fold = foldingAvailable ? GutterView.foldColumnWidth : 0
        for pane in panes {
            pane.gutter.foldColumn = fold
            pane.container.gutterWidth = pane.gutter.requiredWidth(lines: lineIndex.lineCount, font: editorFont)
            pane.gutter.needsDisplay = true
        }
    }

    // MARK: Title and status

    func updateTitle() {
        guard let window else { return }
        let name = doc.displayName, dirty = doc.isDirty
        // Unsaved: a trailing • on the title, so on the tab's label too
        // (a background tab's edited dot is easy to miss), beside the
        // close button's own edited dot. VoiceOver hears "Edited".
        // A read-only file: "name — Read-Only", the unsaved mark still last.
        window.title = EditedIndicator.windowTitle(displayName: FileWriteAccess.windowTitle(name, readOnly: fileReadOnly != nil),
                                                   isDirty: dirty)
        let spoken = EditedIndicator.accessibilityTitle(displayName: name, isDirty: dirty, edited: String(localized: "Edited"))
        window.setAccessibilityTitle(fileReadOnly != nil ? spoken + ", " + String(localized: "Read-Only") : spoken)
        window.representedURL = doc.fileURL
        window.isDocumentEdited = dirty
        window.tab.toolTip = doc.fileURL?.path
        previewWindow?.updateTitle()
    }

    private func configureStatusBar() {
        statusBar.gitButton.target = self
        statusBar.gitButton.action = #selector(showGitMenu(_:))
        statusBar.languageButton.target = self
        statusBar.encodingButton.target = self
        statusBar.previewButton.target = self
        statusBar.previewButton.action = #selector(previewStatusItemPressed(_:))
        statusBar.counts.onClick = { [weak self] in self?.toggleStatsPopover() }
        statusBar.counts.toolTip = String(localized: "Words, reading time, a word goal and a daily target")
    }

    /// What the status bar's three pull-downs show: they are built again
    /// only when one of these changes (not on every caret move).
    struct StatusMenusKey: Equatable {
        let languageChoice: LanguageChoice
        let language: Language
        let encoding: TextEncoding
        let encodingGuessed: Bool
        let hasFile: Bool
        let lineEnding: LineEnding
        let mixedLineEndings: Bool
    }

    var statusMenusKey: StatusMenusKey {
        let shown = lineEndingShown
        return StatusMenusKey(languageChoice: doc.languageChoice, language: doc.language, encoding: doc.encoding,
                              encodingGuessed: doc.encodingGuessed, hasFile: doc.fileURL != nil,
                              lineEnding: shown.ending, mixedLineEndings: shown.mixed)
    }

    func updateStatus() {
        let sel = textView.selectedRange()
        let line = lineIndex.line(containing: sel.location)
        let col = sel.location - lineIndex.starts[line] + 1
        var pos = String(localized: "Ln \(line + 1), Col \(col)")
        if let marks = editing.markCount { pos += "  " + String(localized: "\(marks) marked") }
        scheduleCounts()
        editing.statsPopover?.scheduleRefresh()
        statusBar.position.stringValue = pos
        updatePreviewEyes()
        let key = statusMenusKey
        let menus = [statusBar.languageButton.menu, statusBar.encodingButton.menu, statusBar.lineEndingButton.menu]
        // The same inputs, and the pull-downs still hold the menus made from them.
        if let last = lastStatusMenus, last.key == key, last.menus.count == menus.count,
           zip(last.menus, menus).allSatisfy({ $0.menu != nil && $0.menu === $1 }) {
            statusMenuSkips &+= 1
            return
        }
        StatusBar.fill(statusBar.languageButton, title: doc.languageChoice.displayTitle,
                       items: Language.allCases.map { ($0.displayName, $0.rawValue, $0 == doc.language) },
                       target: self, action: #selector(pickLanguage(_:)))
        var encItems: [(String, Any?, Bool)] = [(String(localized: "Save with Encoding"), nil, false)]
        encItems += TextEncoding.allCases.map { ($0.displayName, "save:" + $0.rawValue, $0 == doc.encoding) }
        if doc.fileURL != nil {
            encItems += [("-", nil, false), (String(localized: "Reopen with Encoding"), nil, false)]
            encItems += TextEncoding.allCases.map { ($0.displayName, "reopen:" + $0.rawValue, false) }
        }
        // Not valid UTF-8: the 8-bit encoding is a guess until kept or picked (FileNotices.swift).
        let encTitle = doc.encodingGuessed ? String(localized: "\(doc.encoding.shortName) (guessed)") : doc.encoding.displayName
        StatusBar.fill(statusBar.encodingButton, title: encTitle, items: encItems,
                       target: self, action: #selector(pickEncoding(_:)))
        let shown = lineEndingShown
        let leTitle = shown.mixed ? String(localized: "\(shown.ending.displayName) (mixed)") : shown.ending.displayName
        StatusBar.fill(statusBar.lineEndingButton, title: leTitle,
                       items: [(String(localized: "Convert Line Endings To"), nil, false)]
                        + LineEnding.allCases.map { ($0.displayName, $0.rawValue, $0 == shown.ending) },
                       target: self, action: #selector(pickLineEnding(_:)))
        lastStatusMenus = (key, [statusBar.languageButton.menu, statusBar.encodingButton.menu, statusBar.lineEndingButton.menu]
                                .map { WeakMenu(menu: $0) })
        statusMenuBuilds &+= 1
    }

    /// The Preview eye, for every language with a preview: in the title
    /// bar, or in the status bar in full screen, which hides the title bar.
    /// On while the preview is docked or detached. Run by `updateStatus()`
    /// and wherever the preview opens, closes, detaches or attaches
    /// (`refreshPreviewToggles()`).
    func updatePreviewEyes() {
        let shown = doc.language.hasPreview, full = window?.styleMask.contains(.fullScreen) == true
        if shown, previewEye == nil, let window {
            let a = PreviewEyeAccessory()
            a.eye.target = self
            a.eye.action = #selector(previewStatusItemPressed(_:))
            window.addTitlebarAccessoryViewController(a)
            previewEye = a
        }
        if let a = previewEye, a.isHidden == shown { a.isHidden = !shown }
        if shown, let window { previewEye?.fit(title: window.title, width: window.frame.width) }
        let low = statusBar.previewButton
        if low.isHidden == (shown && full) { low.isHidden = !(shown && full) }
        guard shown else { return }
        for eye in [previewEye?.eye, low] {
            guard let eye else { continue }
            if eye.toolTip == nil || eye.toolTip?.isEmpty == true {
                let tip = ContextBarView.toggleLabel(ContextBarView.menuItem("togglePreview:"), fallback: String(localized: "Preview")).tooltip
                if !tip.isEmpty { eye.toolTip = tip }
            }
            eye.setOn(previewVisible)
        }
    }

    func windowDidResize(_ notification: Notification) {
        if let window, let a = previewEye, !a.isHidden { a.fit(title: window.title, width: window.frame.width) }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { updatePreviewEyes() }
    func windowDidExitFullScreen(_ notification: Notification) { updatePreviewEyes() }

    /// The eye's click (and VoiceOver's press): View › Show Preview, the
    /// same command as the menu and ⌥⌘P.
    @objc func previewStatusItemPressed(_ sender: NSButton) {
        togglePreview()
        refreshPreviewToggles()
    }

    /// The preview's on/off changed: the eyes follow.
    func refreshPreviewToggles() {
        contextBar?.refreshStates()
        updatePreviewEyes()
    }

    @objc func pickLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let l = Language(rawValue: raw) else { return }
        setLanguage(l)
    }

    /// Picked by the user (status bar or Format › Language): fixed from now on.
    func setLanguage(_ l: Language) {
        doc.languageChoice.choose(l)
        languageChanged()
    }

    /// A language change that belongs to an edit (the owl's to-do fix
    /// colours the tab as Markdown): registered in the same undo group,
    /// so one ⌘Z restores the text and the language, and ⇧⌘Z redoes both.
    func setLanguageWithUndo(_ l: Language) {
        let old = doc.languageChoice
        setLanguage(l)
        registerLanguageUndo(back: old)
    }

    private func registerLanguageUndo(back old: LanguageChoice) {
        guard let um = textView.undoManager else { return }
        // Undo runs on the main thread (AppKit's undo manager); the 6.1
        // compiler sees registerUndo's handler as nonisolated and Sendable.
        um.registerUndo(withTarget: self) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = self.doc.languageChoice
                self.doc.languageChoice = old
                self.languageChanged()
                self.registerLanguageUndo(back: now)
            }
        }
    }

    private func languageChanged() {
        let l = doc.language
        colorizer.setLanguage(l)
        panes.forEach { $0.textView.language = l }
        // Prose and code can use different fonts (Settings › Writing › prose font).
        if textView.font != editorFont { applyAppearance() }
        foldingContextChanged()
        updateGutterWidth()
        applyReadableWidth()
        // What counts as a word changed (code vs prose): check again
        // (or not at all: data such as JSON isn't checked). Spelling is
        // the primary pane's.
        if primaryTextView.isContinuousSpellCheckingEnabled { primaryTextView.isContinuousSpellCheckingEnabled = false }
        primaryTextView.markedMisspellings = []
        spelling.apply()
        spellStep?.languageChanged()
        grammar.apply()
        updateStatus()
        previewLanguageChanged()
        updateContextBar()
        if outlineVisible, !l.hasOutline { hideOutline() } else if outlineVisible { refreshOutline() }
        // Cedric's cards: a verdict worked out for the old language is
        // checked again for the new one (OwlEditProposal.revalidated).
        if owlChat?.hasProposals == true { owlChat?.refreshCards() }
        onChange?(self)
    }

    @objc func pickEncoding(_ sender: NSMenuItem) {
        guard let rep = sender.representedObject as? String else { return }
        let parts = rep.split(separator: ":")
        guard parts.count == 2, let enc = TextEncoding(rawValue: String(parts[1])) else { return }
        if parts[0] == "save" {
            convertEncoding(to: enc)
        } else {
            reopen(with: enc)
        }
    }

    func convertEncoding(to enc: TextEncoding) {
        guard enc != doc.encoding else {
            // The guess, picked: the user's now (as Keep), nothing to convert.
            if doc.encodingGuessed { keepGuessedEncoding() }
            return
        }
        if !FollowConversion.stopsFollow(text: textView.string, converting: enc) {
            let a = NSAlert()
            a.messageText = String(localized: "Some characters can’t be represented in \(enc.displayName).")
            a.informativeText = String(localized: "Keep the current encoding, or remove those characters first.")
            a.beginSheetModal(for: window!)
            return
        }
        // Only an accepted conversion ends Follow: a refused one changed nothing.
        enforceFollowRule(encoding: enc, rereads: true, encodingChange: .encodingChanged)
        let old = doc.format, chosen = doc.encodingChosen, mark = doc.formatMark
        doc.encoding = enc
        doc.encodingGuessed = false
        doc.encodingChosen = true
        markConverted()
        registerFormatUndo(back: old, chosen: chosen, mark: mark, actionName: String(localized: "Encoding"))
    }

    func reopen(with enc: TextEncoding) {
        guard let url = doc.fileURL else { return }
        if doc.isDirty {
            let a = NSAlert()
            a.messageText = String(localized: "Reopen “\(doc.displayName)” as \(enc.displayName)?")
            a.informativeText = String(localized: "Your unsaved changes in this tab will be lost.")
            a.addButton(withTitle: String(localized: "Reopen"))
            a.addButton(withTitle: String(localized: "Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        // A reread of the whole file: Follow ends first, so the tail's old
        // encoding and offset never decode what comes after.
        enforceFollowRule(encoding: enc, rereads: true)
        do {
            let (d, mod) = try EditorDocument.read(url, encoding: enc)
            doc.apply(d)
            doc.noteDisk(mod)
            // Picked: no longer a guess, and the encoding bar's question is answered.
            doc.encodingGuessed = false
            doc.encodingChosen = true
            // A hex tab: Open as Text shows the held text, which must follow the new encoding.
            if case .held(let cached) = binary {
                binary = .held(BinaryHeldPolicy.heldText(afterReopening: d.text, current: cached))
                hexPane?.reload()
            }
            setText(d.text)
            doc.markSaved()
            gitState?.reopenedWithEncoding()
            updateTitle()
            onChange?(self)
        } catch {
            showError(error)
        }
    }

    @objc func pickLineEnding(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let le = LineEnding(rawValue: raw) else { return }
        convertLineEndingsWithUndo(to: le)
    }

    /// Picked (status bar, Format › Line Endings, the mixed bar's
    /// Convert): every break is written as `le` from the next save on.
    func convertLineEndings(to le: LineEnding) {
        // Every caller: a tab holding a binary file has nothing to convert, and the change would make it unsaved.
        guard BinaryHeldPolicy.allowsLineEndingConversion(binaryBlocksSave: binaryBlocksSave) else { NSSound.beep(); return }
        guard le != doc.lineEnding || doc.mixedLineEndings else {
            // The kind it already is, no odd break left: nothing to write
            // differently, but picked, so the breaks are no longer followed.
            doc.lineBreaks = nil
            return
        }
        // The next line of a followed file would count as a save, and the conversion with it.
        enforceFollowRule(rereads: true, encodingChange: .lineEndingsChanged)
        doc.lineEnding = le
        doc.lineBreaks = nil
        markConverted()
    }

    /// Picked by the user, wherever: `convertLineEndings` as one undo step.
    func convertLineEndingsWithUndo(to le: LineEnding) {
        let old = doc.format, mark = doc.formatMark
        let changes = BinaryHeldPolicy.allowsLineEndingConversion(binaryBlocksSave: binaryBlocksSave)
            && (le != doc.lineEnding || doc.mixedLineEndings)
        convertLineEndings(to: le)
        if changes { registerFormatUndo(back: old, mark: mark, actionName: String(localized: "Line Endings")) }
    }

    /// Undo is linear: when this runs the text is as it was at the change,
    /// so the format's line breaks fit it.
    private func registerFormatUndo(back format: DocumentFormat, chosen: Bool? = nil, mark: EditedState.FormatMark, actionName: String) {
        guard let um = textView.undoManager else { return }
        um.registerUndo(withTarget: self) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = self.doc.format, nowMark = self.doc.formatMark, nowChosen = self.doc.encodingChosen
                self.enforceFollowRule(encoding: format.encoding, rereads: true,
                                       encodingChange: format.encoding == self.doc.encoding ? .lineEndingsChanged : .encodingChanged)
                self.doc.restore(format)
                if let chosen { self.doc.encodingChosen = chosen }
                self.doc.noteFormatRestored(to: mark)
                self.formatShown()
                self.registerFormatUndo(back: now, chosen: chosen == nil ? nil : nowChosen, mark: nowMark, actionName: actionName)
            }
        }
        um.setActionName(actionName)
    }

    /// Encoding and line endings apply on save: the tab becomes unsaved.
    private func markConverted() {
        doc.noteFormatChange()
        formatShown()
    }

    private func formatShown() {
        updateTitle()
        updateStatus()
        refreshFileNotices()
        onChange?(self)
    }

    // MARK: Saving

    /// Runs `read`, which reads the whole file at `url`, off the main
    /// thread, with the open panel's progress bar and Cancel when it takes
    /// a while, then on the main thread one of: `done`, if the tab is still
    /// what it was (DiskCheck.Ticket); `stale`, if it was saved or reloaded
    /// meanwhile, and the result is dropped; `cancelled`. None if the tab
    /// closed or the app is quitting: an unsaved text is kept then as for
    /// any close. One runs at a time per tab. `saves`: a write follows, so
    /// a ⌘W meanwhile waits for it.
    func checkOffMain<T: Sendable>(_ url: URL, saves: Bool, read: @escaping @Sendable (LoadProgress) -> T, cancelled: @escaping @MainActor () -> Void,
                                   stale: @escaping @MainActor () -> Void, done: @escaping @MainActor (T) -> Void) {
        guard offMainCheck == nil else { NSSound.beep(); return }
        let ticket = DiskCheck.Ticket(url: url, stamp: doc.diskStamp)
        let progress = LoadProgress()
        let panel = OpenProgressPanel(window: String(localized: "Checking a File"), title: String(localized: "Checking “\(doc.displayName)” for changes on disk"),
                                      detail: nil, progress: progress) {}
        offMainCheck = panel
        offMainCheckSaves = saves
        catchUpReads += 1
        panel.show()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = read(progress)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    panel.close()
                    guard let self else { return }
                    self.offMainCheck = nil
                    self.catchUpReads -= 1
                    let closing = self.closeOnceSaved
                    self.closeOnceSaved = false
                    @MainActor func isOpen(_ app: AppDelegate) -> Bool { app.tabs.contains { $0 === self } }
                    guard let app = NSApp.delegate as? AppDelegate, !app.terminating, isOpen(app) else { return }
                    if progress.isCancelled { cancelled(); return }
                    if ticket.holds(url: self.doc.fileURL, stamp: self.doc.diskStamp) { done(result) } else { stale() }
                    guard closing else { return }
                    if self.offMainCheck != nil {
                        // The save started over: the ⌘W still waits for it.
                        self.closeOnceSaved = self.offMainCheckSaves
                    } else if !self.doc.isDirty, isOpen(app) {
                        self.window?.performClose(nil)
                    }
                }
            }
        }
    }

    /// ⌘S. True when there is nothing left to save. A big file whose bytes
    /// must be compared first is checked off the main thread: then false
    /// for now, and `later` gets the answer. What is written is the text
    /// as it is then. A reload or another save meanwhile starts the check
    /// over (`tries`).
    @discardableResult
    func save(tries: Int = 3, later: (@MainActor (Bool) -> Void)? = nil) -> Bool {
        guard !binaryBlocksSave else { NSSound.beep(); return false }
        guard let url = doc.fileURL else { return saveAs() }
        // A file that became read-only (or always was): never write over it.
        recheckWriteAccess()
        if let reason = fileReadOnly { askSaveReadOnly(url, reason); return false }
        // The file changed since it was read or saved here: ask
        // (DiskChange.swift) rather than overwrite the change.
        // One check for this and for the writer: it checks the file it
        // opens against the same stamp (a link pointed elsewhere since this
        // check isn't written through) and against this exact version (a
        // write in between, however small and quick, is a change).
        // Against what this tab read or wrote, bytes included when only the
        // change time moved: an edit that kept the size and put the date
        // back is a change, a Finder tag or a chmod isn't.
        guard offMainCheck == nil else { NSSound.beep(); return false }
        let known = doc.diskStamp
        guard let check = DiskCheck.runWithoutBigRead(known: known, at: url, for: .save) else {
            // Nothing to save (a followed log, say): looked at in the
            // background, once Follow has stopped; a change reloads the tab.
            if doc.comparesLater {
                reloadIfChangedOnDisk(inBackground: true, for: DiskCheck.isEvicted(url) ? .look : .save)
                return true
            }
            checkOffMain(url, saves: true, read: { DiskCheck.run(known: known, at: url, for: .save, progress: $0) }, cancelled: { later?(false) },
                         stale: { [weak self] in
                             guard let self else { return }
                             guard tries > 1 else { self.sayNotSaved(); later?(false); return }
                             // Not pending again: that is the answer.
                             let saved = self.save(tries: tries - 1, later: later)
                             if self.offMainCheck == nil { later?(saved) }
                         },
                         done: { [weak self] check in
                             guard let self else { return }
                             // On its own line: `later?(…)` without a `later`
                             // never evaluates its argument, so ⌘S saved nothing.
                             let saved = self.save(to: url, checked: check)
                             later?(saved)
                         })
            return false
        }
        return save(to: url, checked: check)
    }

    /// The tab was reloaded or saved each time its file was checked: the save gave up.
    func sayNotSaved() {
        NSSound.beep()
        showNotice(String(localized: "“\(doc.displayName)” was not saved: the file kept changing while it was being checked."),
                   buttons: [(String(localized: "Save"), { [weak self] in self?.noticeBar?.isHidden = true; _ = self?.save() })])
    }

    /// `save` once the file was looked at.
    private func save(to url: URL, checked check: DiskCheck) -> Bool {
        // CleanSave decides (conflict, then nothing-to-save, else write): a
        // tab with nothing to save never rewrites the file, which would
        // replace its inode and lose a live writer's next append.
        switch doc.cleanSaveAction(fileExists: check.seen != nil, changedOnDisk: check.status == .changed) {
        case .askConflict: askSaveConflict(url); return false
        case .skip: return true
        case .write:
            let saved = write(to: url, expecting: check.expected, seen: check.seen)
            if !saved, check.seen == nil { failedToSaveMissing(url) }
            // The user wants this text in the file: one that comes back must not replace it.
            if !saved, doc.missingOnDisk { doc.keepTextOfMissing() }
            return saved
        }
    }

    /// The file was gone when ⌘S looked, and couldn't be written back: the
    /// text is nowhere else, so the tab is unsaved from here on.
    private func failedToSaveMissing(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { showFileMissing(); return }
        let plan = DiskLossGuard.afterFailedSaveOfMissing()
        if plan.markUnsaved, !doc.isDirty { doc.markDirtyFromSession() }
        if plan.schedulesSessionSave { updateTitle(); updateStatus(); onChange?(self) }
    }

    @discardableResult
    func saveAs() -> Bool {
        guard !binaryBlocksSave else { NSSound.beep(); return false }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = doc.fileURL?.lastPathComponent
            ?? UntitledNames.suggestedFileName(doc.untitledName, namedLikeFile: doc.namedLikeFile, markdown: doc.language == .markdown)
        panel.directoryURL = doc.fileURL?.deletingLastPathComponent()
        panel.isExtensionHidden = false
        panel.allowsOtherFileTypes = true
        // Checks only: the place a check "chooses" in the panel.
        if DevEnvironment.checksEnabled, let url = Self.checkSaveAsURL { Self.checkSaveAsURL = nil; return write(to: url, confirmedReplace: true) }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        // The panel asked about replacing an existing file: confirmed.
        return write(to: url, confirmedReplace: true)
    }

    /// Checks only (DevEnvironment.checksEnabled): what the next Save As
    /// panel chooses, without showing it. Only DevChecks sets it.
    static var checkSaveAsURL: URL?

    func write(to url: URL, expecting: DiskStamp? = nil, seen: DiskStamp.Exact? = nil, confirmedReplace: Bool = false) -> Bool {
        followURLChange = .savedElsewhere
        defer { followURLChange = .movedOrRenamed }
        do {
            try doc.write(textView.string, to: url, expecting: expecting, seen: seen, confirmedReplace: confirmedReplace)
        } catch {
            // This tab's own file, written into by the save that failed
            // (the writer says so): the next ⌘S's sheet says Owlink did it
            // (DiskConflict). Anything else keeps the neutral wording.
            if let left = DiskConflict.failedSaveStamp(error, saving: url, fileURL: doc.fileURL) {
                doc.failedSaveStamp = left
            }
            showSaveError(error, saving: url, offer: .saveAs)
            return false
        }
        // A binary plist keeps no comments or formatting: the tab shows what
        // the file now says (one undo step), and says so.
        if doc.isBinaryPlist, let saved = doc.plistOriginal?.data,
           let r = PlistFile.regenerated(fromSaved: saved, shown: textView.string) {
            // A composition under way was saved as it stood. It is confirmed: over it, the text can't change (hunt30-14).
            if textView.hasMarkedText() {
                textView.unmarkText()
                textView.inputContext?.discardMarkedText()
            }
            let caret = textView.selectedRange()
            if replaceAsOneStep(r.range, with: r.replacement, actionName: String(localized: "Save as Binary Property List")) {
                let loc = min(r.caret(caret.location), (textView.string as NSString).length)
                textView.setSelectedRange(NSRange(location: loc, length: 0))
                doc.plistOriginal = (saved, r.text)
                doc.markSaved()
                showNotice(PlistFile.formattingNote, buttons: [])
            }
        }
        // Typing after a save starts a new undo step, so ⌘Z comes back to
        // the saved text (and the tab is clean again) instead of past it.
        for pane in panes { pane.textView.breakUndoCoalescing() }
        if doc.languageChoice.saved(fileName: url.lastPathComponent, content: textView.string) { languageChanged() }
        hideDiskBar()
        // A save that left the file uniform: no mixed bar.
        refreshFileNotices()
        // Save As to a writable file: a normal tab from here on.
        recheckWriteAccess()
        (NSApp.delegate as? AppDelegate)?.noteRecent(url)
        // A word goal follows the tab to its (new) path.
        if let goal = editing.wordGoal { (NSApp.delegate as? AppDelegate)?.setFileWordGoal(goal, path: url.path) }
        updateTitle()
        updateStatus()
        // A save counts toward today even if typing hasn't paused.
        commitDailyWords()
        owl?.noteSave()
        gitSaved()
        onChange?(self)
        return true
    }

    func showError(_ error: Error) {
        let a = NSAlert(error: error)
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
    }

    /// A failed save, export or copy (SaveFailure): the reason in plain
    /// words, that the text is still in the tab, and Save As… (Save a
    /// Copy… for a copy) with Cancel; an export gets OK.
    func showSaveError(_ error: Error, saving url: URL, offer: SaveFailure.Offer) {
        let text = SaveFailure.text(for: error, saving: url, offer: offer)
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = text.message
        a.informativeText = text.detail
        let again: (() -> Void)?
        switch offer {
        case .saveAs:
            a.addButton(withTitle: String(localized: "Save As…"))
            again = { [weak self] in _ = self?.saveAs() }
        case .saveCopy:
            a.addButton(withTitle: String(localized: "Save a Copy…"))
            again = { [weak self] in self?.saveCopy() }
        case .none:
            a.addButton(withTitle: String(localized: "OK"))
            again = nil
        }
        if again != nil { a.addButton(withTitle: String(localized: "Cancel")) }
        // The panel opens after the sheet has gone.
        let answer: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertFirstButtonReturn, let again else { return }
            DispatchQueue.main.async { again() }
        }
        if let window {
            a.beginSheetModal(for: window, completionHandler: answer)
        } else {
            answer(a.runModal())
        }
    }

    /// Reloads from disk if the file changed and the tab has no unsaved
    /// edits; with unsaved edits, shows the "Changed on disk" bar (and
    /// flags it for the owl's "Reload?"). A file deleted or moved away
    /// shows the "deleted" bar and makes the tab unsaved. Never drops
    /// unsaved edits.
    /// `inBackground`: the read and decode happen off the main thread
    /// (stopping Follow on a big live log) and the text is replaced when
    /// they're done, if the tab is still clean, not following, and its
    /// stamp hasn't moved meanwhile; edits made meanwhile get the bar.
    /// `purpose`: `.save` compares the bytes as a save does, also on a
    /// volume whose change time says nothing.
    func reloadIfChangedOnDisk(inBackground: Bool = false, for purpose: DiskCheck.Purpose = .look) {
        // A save's check of the same file is running: it finds the change.
        guard tail == nil, offMainCheck == nil, let url = doc.fileURL else { return }
        let known = doc.diskStamp
        // Only its change time moved (a tag, a chmod, our own save's rename,
        // or an edit that put the date back): the bytes decide, and a big
        // file's are read off the main thread.
        if DiskReloadPolicy.readsInBackground(fileSize: known.size.map(Int64.init)) {
            if let quick = DiskCheck.quickLook(known: known, at: url, for: purpose) {
                // (A missing file that is back still drops its bar.)
                guard doc.missingOnDisk || DiskCheck.counts(quick.status, for: purpose, during: comparingFor) else { return }
                diskLooks += 1
                diskChecked(quick, url, inBackground: inBackground)
                return
            }
            guard !comparingContent else { return }
            comparingContent = true
            comparingFor = purpose
            diskLooks += 1
            let look = diskLooks, ticket = DiskCheck.Ticket(url: url, stamp: known, replacements: doc.bufferReplacements)
            catchUpReads += 1
            DispatchQueue.global(qos: .userInitiated).async {
                let check = DiskCheck.run(known: known, at: url, for: purpose)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.comparingContent = false
                    self.comparingFor = nil
                    self.catchUpReads -= 1
                    // Followed, saved, reloaded or retargeted meanwhile: not about this tab's file any more.
                    guard self.tail == nil, self.diskLooks == look,
                          ticket.holds(url: self.doc.fileURL, stamp: self.doc.diskStamp, replacements: self.doc.bufferReplacements) else { return }
                    self.diskChecked(check, url, inBackground: true)
                }
            }
            return
        }
        diskChecked(DiskCheck.run(known: known, at: url, for: purpose), url, inBackground: inBackground)
    }

    /// `reloadIfChangedOnDisk` once the file was looked at.
    private func diskChecked(_ check: DiskCheck, _ url: URL, inBackground: Bool) {
        switch check.status {
        case .missing:
            showFileMissing()
            return
        case .same:
            // Moved back untouched: nothing was lost, drop the bar.
            if doc.missingOnDisk { fileCameBack(unchanged: true) }
            // Its bytes were compared: not again for the same touch.
            doc.noteDisk(check.stamp)
            return
        case .changed:
            if doc.missingOnDisk { fileCameBack(unchanged: false, refresh: false) }
        }
        if doc.isDirty {
            changedUnderEdits()
            return
        }
        // A tab showing a binary file as hex (astra-582): only the descriptor,
        // the length and the pages in view are refreshed, never the whole
        // file read and decoded on the main thread. The held text is dropped:
        // Open as Text reads and decodes the file when it is asked for.
        if case .held = binary, let hexPane {
            guard let stamp = hexPane.reload() else {
                if !doc.changedOnDisk { doc.changedOnDisk = true; showDiskBar() }
                return
            }
            hideDiskBar()
            binary = .held("")
            doc.noteDisk(stamp)
            return
        }
        // A file iCloud has evicted is downloaded by the read, whatever its size.
        guard inBackground || DiskCheck.isEvicted(url) else {
            // A held binary file may not have a real encoding yet (0.6.1:
            // open skipped the decode). Detect this version's format, as
            // reloadClean's held branch already applies "its own format".
            reloadClean(try? rereadForReload(url, shareBytes: false), prepared: nil)
            return
        }
        let ticket = DiskCheck.Ticket(url: url, stamp: doc.diskStamp, replacements: doc.bufferReplacements)
        let (encoding, chosen, wasBinary) = rereadSettings()
        let held: Bool = { if case .held = binary { return true }; return false }()
        catchUpReads += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let read: DocumentRead.Reread? = held
                ? (try? EditorDocument.read(url, encoding: nil, shareBytes: true)).map { DocumentRead.Reread(decoded: $0.0, stamp: $0.1, formatChanged: false) }
                : try? EditorDocument.reread(url, encoding: encoding, chosen: chosen, wasBinary: wasBinary, shareBytes: true)
            let prepared = read.flatMap { $0.decoded.looksBinary ? nil : PreparedText(lineIndex: LineIndex($0.decoded.text as NSString, expectedLineCount: $0.decoded.newlineCount.map { $0 + 1 }), fingerprint: nil) }
            let result = read
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.catchUpReads -= 1
                // Followed again, saved, reloaded or retargeted meanwhile:
                // this read is no longer the catch-up for this tab. (A link
                // pointed elsewhere and back leaves the same stamp.)
                guard self.tail == nil,
                      ticket.holds(url: self.doc.fileURL, stamp: self.doc.diskStamp, replacements: self.doc.bufferReplacements) else { return }
                if self.doc.isDirty { self.changedUnderEdits(); return }
                self.reloadClean(result, prepared: prepared)
            }
        }
    }

    /// The file changed under unsaved edits: the bar, never a reload.
    private func changedUnderEdits() {
        if !doc.changedOnDisk {
            doc.changedOnDisk = true
            if owl != nil { OwlHub.shared.activity(in: self) }
        }
        showDiskBar()
    }

    /// What reading this tab's file again starts from: its encoding, whether
    /// the user picked it, and whether the tab shows a binary file the user
    /// let through. A held binary file has no real encoding yet: it
    /// detects, as a fresh open.
    private func rereadSettings() -> (TextEncoding, Bool, Bool) {
        if case .held = binary { return (doc.encoding, false, false) }
        return (doc.encoding, doc.encodingChosen, binary != nil)
    }

    private func rereadForReload(_ url: URL, shareBytes: Bool) throws -> DocumentRead.Reread {
        let (encoding, chosen, wasBinary) = rereadSettings()
        if case .held = binary {
            let (d, s) = try EditorDocument.read(url, encoding: nil, shareBytes: shareBytes)
            return DocumentRead.Reread(decoded: d, stamp: s, formatChanged: false)
        }
        return try EditorDocument.reread(url, encoding: encoding, chosen: chosen, wasBinary: wasBinary, shareBytes: shareBytes)
    }

    /// A clean tab takes the file as read (nil: it couldn't be). A file
    /// that is now another kind (another encoding family, or looks binary
    /// when it didn't) is not taken silently: the Changed on disk bar,
    /// whose Reload takes it (reloadFromDisk detects the encoding again).
    private func reloadClean(_ read: DocumentRead.Reread?, prepared: PreparedText?) {
        if let read, read.formatChanged {
            diskFormatChanged = true
            changedUnderEdits()
            return
        }
        guard let (d, newMod) = read.map({ ($0.decoded, $0.stamp) }) else {
            // Changed into something that can't be read (a link pointed
            // at a folder): say so rather than keep it quiet. The text
            // stays; Reload shows the error, Keep Mine keeps this text.
            doc.reloadFailed = true
            if !doc.changedOnDisk { doc.changedOnDisk = true; showDiskBar() }
            // The text on screen is the only copy of what the file held: never clean,
            // and its buffer is scheduled now (astra-586). `fileCameBack` may just have cleared the missing-only flag.
            let plan = DiskLossGuard.afterFailedReload(isDirty: doc.isDirty)
            if plan.markUnsaved, !doc.isDirty { doc.markDirtyFromSession() }
            if plan.schedulesSessionSave { updateTitle(); updateStatus(); onChange?(self) }
            return
        }
        hideDiskBar()
        if case .held = binary {
            // Not shown yet (Open Anyway): only what it will show changes.
            binary = .held(d.text)
            hexPane?.reload()
            // With its own format (encoding, BOM, line breaks), never the
            // version before's: Open Anyway shows this text, and a save
            // after Allow Editing wrote it in the old file's format.
            doc.apply(d)
            doc.noteDisk(newMod)
            return
        }
        if BinaryHeldPolicy.reloadAction(diskLooksBinary: d.looksBinary, wasEditableBinary: binary == .editable) == .holdBinary {
            // File on disk is now binary: re-hold the tab instead of leaving it editable (astra-173).
            doc.apply(d)
            doc.noteDisk(newMod)
            setText("")
            doc.markSaved()
            doc.binaryEditingAllowed = false
            holdBinary(d.text)
            resetPreviewTrust()
            if previewVisible { closePreview() }
            updateTitle()
            updateStatus()
            onChange?(self)
            return
        }
        let sels = panes.map { $0.textView.selectedRange() }
        let tops = panes.map { topLine(in: $0) }
        let folds = sessionFolds
        let marksBefore = editing.bookmarks
        // Undo history survives the reload (opus-07): the new text goes in
        // as one undoable edit, as the owl's Reload does, so ⌘Z brings back
        // the text before (and the edits before that). Only when that edit
        // is refused does the old whole replacement run, which clears undo.
        let formatBefore = doc.format
        let replaced = replaceCleanTextKeepingUndo(with: d.text)
        doc.apply(d)
        if replaced { registerFormatSnapshotUndo(restoring: formatBefore, redoing: doc.format) }
        doc.noteDisk(newMod)
        if !replaced { setText(d.text, prepared: prepared) }
        doc.markSaved()
        let len = (textView.string as NSString).length
        for (pane, sel) in zip(panes, sels) {
            let loc = min(sel.location, len)
            pane.textView.setSelectedRange(NSRange(location: loc, length: min(sel.length, len - loc)))
        }
        if replaced {
            if !marksBefore.isEmpty, editing.bookmarks.isEmpty {
                editing.bookmarks = marksBefore
                editing.bookmarks.clamp(lineCount: lineIndex.lineCount)
                setGuttersNeedDisplay()
            }
            if let folds {
                // largeModeReplacingAll keeps largePending set until the next
                // turn, and folding is off while it is: fold again after it.
                DispatchQueue.main.async { [weak self] in self?.refoldAfterReload(folds) }
            }
            for (pane, top) in zip(panes, tops) where top > 0 { scrollToLine(top, in: pane) }
            armDailyBaseline()
        }
        // The replacing edit was typed text to textDidChange, which showed
        // the tab as unsaved; markSaved changes only the document.
        updateTitle()
        updateStatus()
        onChange?(self)
        resetPreviewTrust()
        if previewVisible { renderPreview() }
        // Replacing the whole text holds large mode's check until the next
        // turn (largePending), so the outline stands aside now: list the
        // reloaded text's headings once that check is done (astra-401).
        DispatchQueue.main.async { [weak self] in self?.outlineTextChanged() }
    }

    /// A clean tab's automatic reload as one undoable edit (opus-07).
    /// False when the edit was refused; the caller then replaces the text
    /// whole (setText).
    private func replaceCleanTextKeepingUndo(with text: String) -> Bool {
        guard let storage = textView.textStorage else { return false }
        spellStep?.closeWithTab()
        doc.detectedIndentation = nil
        let all = NSRange(location: 0, length: storage.length)
        textView.breakUndoCoalescing()
        let replaced = replacingFromDisk { () -> Bool in
            guard textView.shouldChangeText(in: all, replacementString: text) else { return false }
            largeModeReplacingAll {
                storage.replaceCharacters(in: all, with: NSAttributedString(string: text, attributes: baseAttributes()))
                textView.didChangeText()
            }
            textView.undoManager?.setActionName(String(localized: "Reload"))
            return true
        }
        guard replaced else { return false }
        textView.breakUndoCoalescing()
        // The whole buffer was replaced, as setText does: pending Cedric cards were for the old text.
        doc.noteBufferReplacement()
        owlChat?.documentBufferReplaced()
        return true
    }

    /// Folds a clean tab had before an automatic reload, folded again
    /// where their header lines still start a region (opus-07).
    private func refoldAfterReload(_ headers: [Int]) {
        guard let scanner = foldScanner() else { return }
        let regions = headers.filter { $0 >= 0 && $0 < lineIndex.lineCount }.compactMap { scanner.region(at: $0) }
        guard !regions.isEmpty else { return }
        makeFolding().fold(regions)
    }

    /// The owl's "Reload?": replaces the text with the file on disk as one
    /// undoable edit (unlike `setText`, which clears undo). A read-only
    /// file's tab takes it too and stays read-only. Saved state and the
    /// Changed on disk bar change only once the text is replaced: a refused
    /// replacement leaves the unsaved edits unsaved, and returns false.
    @discardableResult
    func reloadFromDisk() -> Bool {
        guard let url = doc.fileURL, let storage = textView.textStorage else { return false }
        do {
            // The file may have been rewritten in another encoding: detect it
            // again unless the user picked this tab's (Revert, Reload, the bar).
            let r = try rereadForReload(url, shareBytes: false)
            let (d, mod) = (r.decoded, r.stamp)
            if BinaryHeldPolicy.reloadAction(diskLooksBinary: d.looksBinary, wasEditableBinary: binary == .editable) == .holdBinary {
                // Reloading a file that became binary must re-hold the tab as binary
                // (hex view, read-only, save blocked) rather than dumping bytes into
                // an editable text tab (astra-173).
                doc.apply(d)
                doc.noteDisk(mod)
                setText("")
                doc.markSaved()
                doc.binaryEditingAllowed = false
                holdBinary(d.text)
                doc.noteBufferReplacement()
                owlChat?.documentBufferReplaced()
                resetPreviewTrust()
                if previewVisible { closePreview() }
                hideDiskBar()
                refreshFileNotices()
                updateTitle()
                updateStatus()
                onChange?(self)
                return true
            }
            if binary != nil, !d.looksBinary { releaseBinary() }
            let all = NSRange(location: 0, length: storage.length)
            let formatBefore = doc.format
            textView.breakUndoCoalescing()
            // Bookmarks stay with the lines that are still there, as in any
            // edit made in one go (replaceAsOneStep).
            var marks = editing.bookmarks.isEmpty ? nil
                : editing.bookmarks.replacing(all, with: d.text, in: storage.string as NSString, firstLine: 0)
            let replaced = replacingFromDisk { () -> Bool in
                if marks != nil, textView.isEditable, !textView.hasMarkedText() { registerBookmarks(editing.bookmarks, setNow: true) }
                guard textView.shouldChangeText(in: all, replacementString: d.text) else { return false }
                largeModeReplacingAll {
                    storage.replaceCharacters(in: all, with: NSAttributedString(string: d.text, attributes: baseAttributes()))
                    textView.didChangeText()
                }
                marks?.clamp(lineCount: lineIndex.lineCount)
                if let marks {
                    editing.bookmarks = marks
                    setGuttersNeedDisplay()
                    registerBookmarks(marks, setNow: false)
                }
                textView.undoManager?.setActionName(String(localized: "Reload"))
                return true
            }
            guard replaced else { doc.reloadFailed = true; NSSound.beep(); return false }
            doc.apply(d)
            // ⌘Z gives the old text its own format back (breaks, encoding
            // and BOM, the guess), ⌘⇧Z these.
            registerFormatSnapshotUndo(restoring: formatBefore, redoing: doc.format)
            doc.noteDisk(mod)
            doc.markSaved()
            // The whole buffer was replaced, as `setText` does: pending Cedric cards were for the old text.
            doc.noteBufferReplacement()
            owlChat?.documentBufferReplaced()
            resetPreviewTrust()
            if previewVisible { renderPreview() }
            hideDiskBar()
            refreshFileNotices()
            updateTitle()
            updateStatus()
            onChange?(self)
            return true
        } catch {
            doc.reloadFailed = true
            showError(error)
            return false
        }
    }

    /// The owl's "Save a copy?": writes the text elsewhere; the tab keeps
    /// its file and stays unsaved.
    func saveCopy() {
        guard !binaryBlocksSave else { NSSound.beep(); return }
        let panel = NSSavePanel()
        let base = (doc.displayName as NSString).deletingPathExtension
        let ext = (doc.displayName as NSString).pathExtension
        panel.nameFieldStringValue = String(localized: "\(base) copy") + (ext.isEmpty ? ".txt" : "." + ext)
        panel.directoryURL = doc.fileURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = textView.string
            let asPlist = PlistFile.savesAsBinary(tabIsBinaryPlist: doc.isBinaryPlist, text: text, to: url, tabFile: doc.fileURL)
            try PlistFile.guardSave(to: url, tabIsBinaryPlist: asPlist)
            let data = try doc.dataToSave(text, asBinaryPlist: asPlist)
            try DocumentWrite.write(data, to: url)
        } catch {
            showSaveError(error, saving: url, offer: .saveCopy)
        }
    }

    // MARK: Owl

    func setOwlVisible(_ on: Bool) {
        if on, owl == nil {
            let o = OwlController(tab: self)
            owl = o
            container.overlay = o.overlay
            o.appeared()
            OwlHub.shared.activity(in: self)
        } else if !on, let o = owl {
            o.detach()
            owl = nil
            container.overlay = nil
        }
    }

    /// What the providers see: the visible lines and their margin. `sent`: for an AI, which is sent 8 KB at most.
    func owlContextWindow(cap: Int = OwlContextWindow.byteCap, sent: Bool = false) -> OwlContextWindow {
        OwlContextWindow(text: textView.string as NSString, visible: textView.visibleCharacterRange ?? NSRange(location: 0, length: 0),
                         selection: textView.selectedRange(), fileName: doc.fileURL?.lastPathComponent,
                         language: doc.language.rawValue, documentID: doc.id, editGeneration: doc.changeCount, cap: cap,
                         maxUTF8: sent ? OwlContextWindow.byteCap : nil)
    }

    func owlFacts(wholeDocument: Bool, textStart: Int = 0) -> OwlDocumentFacts {
        let lead = (!wholeDocument && textStart > 0 && doc.language == .markdown)
            ? EditorGrammar.markdownLead(self, start: textStart)
            : (fence: nil, frontMatter: 0)
        return OwlDocumentFacts(isWholeDocument: wholeDocument, changedOnDisk: doc.changedOnDisk,
                                unsavedSince: doc.isDirty ? doc.unsavedSince : nil, lineEnding: doc.lineEnding,
                                mixedLineEndings: doc.mixedLineEndings, languageIsManual: doc.languageIsManual,
                                styleTips: Settings.shared.owlStyleTips, fileExists: owlFileProbe(),
                                isQuarantined: owlQuarantined, editorConfig: owlEditorConfig(),
                                styleCheck: Settings.shared.styleCheckSettings, hasUTF8BOM: doc.encoding == .utf8BOM,
                                openFence: lead.fence, frontMatterPrefix: lead.frontMatter)
    }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let allow = (NSApp.delegate as? AppDelegate)?.shouldCloseDocumentWindow(sender) { return allow }
        // ⌘S, then ⌘W while its check still runs: closes once it is saved.
        // A check that only asks (the sheet's, Keep Mine's) is dropped instead.
        if offMainCheck != nil, offMainCheckSaves { closeOnceSaved = true; return false }
        guard doc.isDirty, !(doc.fileURL == nil && textView.string.isEmpty) else { return true }
        // Hot close (ClosedTabs.swift): the unsaved text is kept for File ›
        // Reopen Closed Tab. Only if it can't be written do we ask.
        if (NSApp.delegate as? AppDelegate)?.keepTextForClose(self) == true { return true }
        let a = NSAlert()
        a.messageText = String(localized: "Save changes to “\(doc.displayName)”?")
        a.informativeText = String(localized: "Your changes are lost if you don’t save them.")
        a.addButton(withTitle: String(localized: "Save"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.addButton(withTitle: String(localized: "Don’t Save"))
        a.buttons[2].hasDestructiveAction = true
        switch a.runModal() {
        case .alertFirstButtonReturn: return save(later: { [weak self] saved in if saved { self?.window?.performClose(nil) } })
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        // A search or Replace All still running would run on to its time limit.
        cancelFind()
        cancelBookmarkSearch()
        offMainCheck?.cancel()
        filterLinesTask?.cancel()
        wikiHideCompletion()
        if let o = wiki.observer { NotificationCenter.default.removeObserver(o); wiki.observer = nil }
        if tagsVisible { hideTags() }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        closingSplit = sessionSplit
        unsplit(closing: true)
        primaryPane.observers.forEach { NotificationCenter.default.removeObserver($0) }
        primaryPane.observers = []
        previewTimer?.invalidate()
        preview?.keepFrontMatterState()
        if let pw = previewWindow { previewWindow = nil; pw.closeWithTab() }
        owl?.detach()
        sniffTimer?.invalidate()
        // Words typed since the last pause, before the timer goes.
        commitDailyWords()
        editing.stop()
        spellStep?.closeWithTab()
        checkDocumentPanel?.panel.close()
        privateInfoPanel?.panel.close()
        grammar.stop()
        grammarStep?.closeWithTab()
        OwlHub.shared.closed(self)
        owlChat?.close()
        OwlChatStore.shared.closed(doc.id)
        fileWatchClosed = true
        fileWatch?.stop()
        fileWatch = nil
        tail?.stop()
        tail = nil
        doc.onFileURLChange = nil
        gitState?.stop()
        onClose?(self)
        // Last: rememberClosed (onClose) still reads the selection and scroll place.
        detachViews()
    }

    /// The window is closing: AppKit may keep it (and so the views) a
    /// while longer, even drawing it (tab bar), after this controller is
    /// freed. Cut every path from the views back to the controller and
    /// take the views out of the window, so nothing draws or calls in.
    private func detachViews() {
        (stack as? FileDropStackView)?.onDropFiles = nil
        primaryTextView.contentStorage?.lineRange = nil
        colorizer.lineIndexProvider = { LineIndex() }
        detachPane(primaryPane)
        window?.delegate = nil
        // A docked preview's WKWebView comes out first: swapping the content
        // view with a web view inside traps in WebKit (see PreviewWindowController).
        previewPane?.removeFromSuperview()
        window?.contentView = NSView()
    }

    /// Cuts one pane's paths back to this controller (closing, unsplit).
    func detachPane(_ pane: EditorPane) {
        let textView = pane.textView, gutter = pane.gutter
        textView.onFocus = nil
        textView.onCutLine = nil
        textView.indentation = nil
        textView.onShiftLines = nil
        textView.tabInsertsSpaces = nil
        textView.onEdit = nil
        textView.inFence = nil
        textView.onImages = nil
        textView.onDropFiles = nil
        textView.lineStartFor = nil
        gutter.lineIndex = { LineIndex() }
        gutter.bookmarks = { Bookmarks() }
        gutter.gitChanges = { nil }
        gutter.onClickLine = nil
        gutter.onClickFold = nil
        gutter.foldMarks = { _ in nil }
        gutter.textView = nil
        if textView.delegate === self { textView.delegate = nil }
    }

    /// A tab selected (or a window brought back) from behind another: its
    /// views may have no reason to redraw, so a deferred appearance is
    /// applied here, before the system shows the cached frame.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard appearanceStale else { return }
        if window?.occlusionState.contains(.visible) == true, isShownTab { applyStaleAppearance() } else { watchTabSelection() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        applyStaleAppearance()
        updatePreviewEyes()
        // Changed on disk while another tab or app was in front (owl or
        // not). Not before the first frame: nothing new on the launch path.
        if AfterFirstFrame.passed {
            diskCheckPending = false
            // A big file is read again off the main thread (astra-582).
            let size = doc.fileURL.flatMap { DiskStamp.of($0)?.size }.map(Int64.init)
            reloadIfChangedOnDisk(inBackground: DiskReloadPolicy.readsInBackground(fileSize: size))
        }
        // chmod, a Finder lock or a remount while another app was in front.
        recheckWriteAccess()
        gitTabShown()
        (NSApp.delegate as? AppDelegate)?.tabBecameKey(self)
        // The bar's first refresh runs from its initializer, before this
        // window is current, and disables every button (ContextBar.swift).
        contextBar?.refreshStates()
    }

    func windowDidBecomeMain(_ notification: Notification) {
        contextBar?.refreshStates()
    }

    // MARK: Navigation

    /// The active pane's first visible line.
    var topLine: Int { topLine(in: activePane) }
    /// The primary pane's (the session's `topLine`).
    var primaryTopLine: Int { topLine(in: primaryPane) }

    func topLine(in pane: EditorPane) -> Int {
        let textView = pane.textView
        guard let vr = textView.viewportCharacterRange else { return 0 }
        // The viewport range starts above the visible rect; use the visible rect's top instead,
        // a backing pixel down: a line whose top is less than a pixel above it (an estimated,
        // fractional y the scroll view can't stop on) is the one shown.
        let pixel = PixelSnap.pixel(scale: Double(textView.window?.backingScaleFactor ?? 1))
        let visibleTop = pane.scrollView.contentView.bounds.minY + pixel
        if let tlm = textView.textLayoutManager,
           let frag = tlm.textLayoutFragment(for: CGPoint(x: 0, y: max(0, visibleTop - textView.textContainerOrigin.y))) {
            return lineIndex.line(containing: textView.offset(of: frag.rangeInElement.location))
        }
        return lineIndex.line(containing: vr.location)
    }

    /// Scrolls `pane` (the active one by default) so `line` is at the top.
    func scrollToLine(_ line: Int, in pane: EditorPane? = nil) {
        let l = visibleLine(max(0, min(line, lineIndex.lineCount - 1)))
        reveal(NSRange(location: lineIndex.starts[l], length: 0), position: .top, in: pane)
    }

    enum RevealPosition { case top, center }

    /// Scrolls `range` into view. TextKit 2 estimates the heights of text
    /// it hasn't laid out, and laying out the new viewport refines those
    /// estimates and moves everything, so in a big file a single scroll
    /// (or `scrollRangeToVisible`) lands short of the target. This scrolls
    /// to the target's current frame, lays out the viewport, and repeats
    /// until the target is where it should be (a few passes at most).
    func reveal(_ range: NSRange, position: RevealPosition = .center, in pane: EditorPane? = nil) {
        folding?.reveal(range)
        let pane = pane ?? activePane
        let textView = pane.textView, scrollView = pane.scrollView, gutter = pane.gutter
        stopHeading(pane)
        guard let tlm = textView.textLayoutManager, let r = textView.textRange(for: range) else {
            textView.scrollRangeToVisible(range)
            return
        }
        let vlc = tlm.textViewportLayoutController
        let origin = textView.textContainerOrigin.y
        // The second pane's layout manager joined a text it had never laid
        // out: until its viewport is laid out, a fragment far down can
        // report a frame near the top (and look visible already).
        let secondPane = pane !== primaryPane
        // The scroll view stops on whole backing pixels: round the target up to
        // one so the line's top is at or above the visible top, not inside the line above.
        let scale = Double(textView.window?.backingScaleFactor ?? 1)
        for _ in 0..<10 {
            tlm.ensureLayout(for: r)
            if secondPane { vlc.layoutViewport() }
            guard let frag = tlm.textLayoutFragment(for: r.location) else { textView.scrollRangeToVisible(range); break }
            let f = frag.layoutFragmentFrame
            let visible = scrollView.contentView.bounds
            let fy = f.minY + origin
            let inView = fy >= visible.minY && fy + min(f.height, visible.height) <= visible.maxY
            if inView && position == .center { break }
            var y = fy
            if position == .center { y -= max(0, (visible.height - f.height) / 2) }
            y = CGFloat(PixelSnap.up(Double(max(0, y)), scale: scale))
            if abs(y - visible.minY) < CGFloat(PixelSnap.pixel(scale: scale)) / 2 { break }
            textView.scroll(NSPoint(x: 0, y: y))
            // Clamped at the end of the text: it can't get any closer.
            if scrollView.contentView.bounds.minY == visible.minY { break }
            vlc.layoutViewport()
        }
        colorizer.scheduleViewport()
        gutter.needsDisplay = true
    }

    func goToLine(_ line: Int, column: Int = 1) {
        // offset(line:column:) clamps before subtracting so Int.min from a link cannot trap.
        let loc = lineIndex.offset(line: line, column: column, in: textView.string as NSString)
        textView.setSelectedRange(NSRange(location: loc, length: 0))
        reveal(NSRange(location: loc, length: 0))
    }

    @objc func goToLinePrompt(_ sender: Any?) {
        // A file shown as hex has no lines: Go to Offset.
        if let hexPane, let window { hexPane.promptGoToOffset(in: window); return }
        let a = NSAlert()
        a.messageText = String(localized: "Go to Line")
        a.informativeText = String(localized: "Line (1–\(lineIndex.lineCount)), optionally followed by :column.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.placeholderString = String(localized: "42 or 42:7")
        field.setAccessibilityLabel(String(localized: "Line number or line:column"))
        a.accessoryView = field
        a.addButton(withTitle: String(localized: "Go"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            guard let target = GoToLine.parse(field.stringValue) else { return }
            self?.goToLine(target.line, column: target.column ?? 1)
            self?.window?.makeFirstResponder(self?.textView)
        }
    }

    // MARK: Find

    func showFindBar(replace: Bool) {
        if findsInHex { showHexFindBar(); return }
        findBar.isHidden = false
        findBar.showsReplace = replace
        let sel = textView.selectedRange()
        if sel.length > 0, sel.length < 200 {
            findBar.findField.stringValue = (textView.string as NSString).substring(with: sel)
        }
        // ⌘F with the detached preview key: the editor takes the keyboard first.
        if window?.isKeyWindow == false { window?.makeKeyAndOrderFront(nil) }
        window?.makeFirstResponder(findBar.findField)
        findBar.findField.selectText(nil)
        _ = refreshReplaceState()
        runFind(.incremental(from: findOrigin()))
    }

    func hideFindBar() {
        if hexFind != nil { hideHexFindBar(); return }
        cancelFind()
        findBar.isHidden = true
        window?.makeFirstResponder(textView)
    }

    private func currentRegex() -> NSRegularExpression? {
        do {
            let re = try FindEngine.regex(findBar.findField.stringValue, findBar.options)
            return re
        } catch FindEngine.FindError.invalidPattern {
            findBar.status.stringValue = String(localized: "Invalid pattern")
            return nil
        } catch {
            findBar.status.stringValue = ""
            return nil
        }
    }

    /// Why Replace can't run (a `$n` the pattern has no group for), shown in the bar with both Replace buttons disabled; nil if it can.
    private func templateRefusal() -> String? {
        FindEngine.templateError(findBar.replaceField.stringValue, pattern: findBar.findField.stringValue, options: findBar.options)
    }

    @discardableResult
    private func refreshReplaceState() -> Bool {
        let why = templateRefusal()
        findBar.replaceOneButton.isEnabled = why == nil
        findBar.replaceAllButton.isEnabled = why == nil
        if let why { findBar.status.stringValue = why }
        return why == nil
    }

    /// What a finished search does with its matches.
    private enum FindAction {
        /// Typing in the bar: count, and select the first match at or after
        /// the selection start, only if the selection and the text are still
        /// as they were at the keystroke (`from`; FindDelivery.incrementalSelection).
        case incremental(from: FindOrigin)
        /// Next / Previous: count, and go to the match after (or before) the selection.
        case step(backwards: Bool)
        /// The text was edited: count again, and leave the selection alone.
        case recount
    }

    /// A tab's searches run off the main thread, one at a time (a new one
    /// cancels the one running; another tab's never waits), each within a time limit and a match cap
    /// (FindEngine.boundedFind), through FindJob.
    let findQueue = DispatchQueue(label: "owlink.find", qos: .userInitiated)

    /// The selection and the text's revision now: where a search the user
    /// asks for starts from.
    private func findOrigin() -> FindOrigin {
        FindOrigin(selection: textView.selectedRange(), revision: doc.findRevision)
    }

    /// Stops the search or Replace All running, and any waiting out a typing pause.
    func cancelFind() {
        cancelSearchJobs()
        findStepper.reset()
    }

    private func cancelSearchJobs() {
        findDebounce?.cancel()
        findDebounce = nil
        findRecount?.cancel()
        findRecount = nil
        findToken?.cancel()
        findToken = nil
    }

    /// The bar's text or an option changed: search again after a short pause
    /// in typing, so a pattern is not run for every keystroke.
    func findChanged() {
        if hexFind != nil { hexFindChanged(); return }
        _ = refreshReplaceState()
        // The origin is taken now, at the keystroke, not after the pause:
        // a click or a key in the text meanwhile means no selection.
        runFind(.incremental(from: findOrigin()), after: 0.15)
    }

    /// The text was edited or undone with a search in the bar: its count
    /// was the old text's. Any search started meanwhile counts by itself.
    private func scheduleFindRecount() {
        findRecount?.cancel()
        findRecount = nil
        guard hexFind == nil, isFindBarOpen, !findBar.findField.stringValue.isEmpty else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.findRecount = nil
            guard self.findToken == nil, self.findDebounce == nil, self.isFindBarOpen else { return }
            self.startFind(.recount)
        }
        findRecount = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    /// Follow File added lines or started the file again: they are counted too. A wait already running goes on, or
    /// lines that keep coming would put the count off for good.
    func recountFollowed() {
        guard findRecount == nil, hexFind == nil, isFindBarOpen, !findBar.findField.stringValue.isEmpty else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.findRecount = nil
            guard self.isFindBarOpen, self.findDebounce == nil else { return }
            // One is running: that result asks for the next count (`finishFind`).
            if self.findToken == nil { self.startFind(.recount) }
        }
        findRecount = item
        DispatchQueue.main.asyncAfter(deadline: .now() + FindDelivery.followedPause(lastSearch: lastFindTime), execute: item)
    }

    private func runFind(_ action: FindAction, after pause: TimeInterval = 0) {
        cancelFind()
        guard pause > 0 else { startFind(action); return }
        let item = DispatchWorkItem { [weak self] in
            self?.findDebounce = nil
            self?.startFind(action)
        }
        findDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + pause, execute: item)
    }

    /// `origin`: where the user asked from, kept by a search started again
    /// because the text changed (nil: the selection and text now).
    private func startFind(_ action: FindAction, from origin: FindOrigin? = nil) {
        guard let re = currentRegex(), let storage = textView.textStorage else { findStepper.reset(); return }
        // A step goes from the selection as it is now (a press, or the
        // result of the press before it), not as it is when the result arrives.
        let sel = textView.selectedRange()
        let searchFrom: Int = {
            if case .step(let backwards) = action { return backwards ? sel.location : sel.location + sel.length }
            return 0
        }()
        // An immutable copy: the text may change while the search runs.
        let text = NSString(string: storage.string) as String
        let limit = FindEngine.timeLimit(forLength: storage.length)
        let revision = doc.findRevision
        let began = ProcessInfo.processInfo.systemUptime
        // Where this search starts: a user click or edit before it arrives drops the presses queued behind it.
        let started = origin ?? findOrigin()
        let token = FindCancelToken()
        findToken = token
        FindJob.start(token: token, on: findQueue, work: {
            let found = try FindEngine.boundedFind(re, in: text, timeLimit: limit, isCancelled: { token.isCancelled })
            guard case .step(let backwards) = action else { return (found: found, target: nil as NSRange?) }
            // Past a capped list the next match was never listed: search on from the origin.
            let target = try FindEngine.boundedStep(re, in: text, found: found, from: searchFrom, backwards: backwards,
                                                    timeLimit: limit, isCancelled: { token.isCancelled })
            return (found: found, target: target)
        }, deliver: { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.findToken === token else { return }
                self.findToken = nil
                self.lastFindTime = ProcessInfo.processInfo.systemUptime - began
                self.finishFind(action, text: text, revision: revision, started: started, result: result)
            }
        })
    }

    private func finishFind(_ action: FindAction, text: String, revision: Int, started: FindOrigin, result: Result<(found: FindEngine.Found, target: NSRange?), Error>) {
        // Edited while it searched: the ranges may not fit. Search again
        // (an incremental search keeps its origin, so it only counts now).
        let fit = textView.textStorage.map {
            FindDelivery.fit(startText: text, nowText: NSString(string: $0.string), searched: revision, now: doc.findRevision)
        } ?? .changed
        if fit == .grown { recountFollowed() }
        guard fit != .changed else {
            findStepper.textChanged()
            // The user's change since the start still counts at delivery: no selection then.
            startFind(action, from: started)
            return
        }
        let canReplace = templateRefusal() == nil
        switch result {
        case .failure(let error):
            // A search that gave up says why in the bar; the text and the selection stay as they were.
            if canReplace { findBar.status.stringValue = FindEngine.message(for: error) ?? "" }
            if case .step = action { NSSound.beep() }
            findStepper.reset()
        case .success(let (found, target)):
            let n = found.ranges.count
            if canReplace {
                findBar.status.stringValue = found.capped ? String(localized: "More than \(n.formatted()) matches")
                    : n == 1 ? String(localized: "1 match") : String(localized: "\(n) matches")
            }
            switch action {
            case .incremental(let started):
                // The first match at or after the selection start, unless the
                // user has gone back to the text since typing in the bar.
                if let r = FindDelivery.incrementalSelection(from: found.ranges, started: started, now: findOrigin()) { select(r) }
            case .recount: break
            case .step:
                // Read before select(): a change since `started` is the user's, not the bar's.
                let now = findOrigin()
                switch FindDelivery.stepOutcome(target: target, started: started, now: now) {
                case .select(let r): select(r)
                case .notFound: NSSound.beep()
                case .moved(let why):
                    // The user clicked or typed meanwhile: their selection stays (as for typing in the bar).
                    if canReplace { findBar.status.stringValue = why }
                    NSSound.beep()
                }
                // Presses made meanwhile go on from here, one at a time, unless the
                // user clicked or typed in the text while this step searched.
                switch findStepper.finishedStep(started: started, now: now) {
                case .next?: startFind(.step(backwards: false))
                case .previous?: startFind(.step(backwards: true))
                case .replace?: replaceSelectionAndStep()
                case nil: break
                }
            }
        }
    }

    func find(backwards: Bool) {
        if findsInHex { hexFindStep(backwards: backwards); return }
        // With the bar hidden (⌘E, or after Esc) it steps too, as in other Mac apps (astra-886). Nothing to
        // find, or a pattern that needs mending: the bar.
        if FindEngine.stepNeedsBar(hidden: findBar.isHidden, query: findBar.findField.stringValue, options: findBar.options) {
            showFindBar(replace: false)
            return
        }
        if findStepper.press(backwards: backwards) == .start {
            cancelSearchJobs()
            startFind(.step(backwards: backwards))
        }
    }

    private func select(_ r: NSRange) {
        textView.setSelectedRange(r)
        reveal(r)
        textView.showFindIndicator(for: r)
        colorizer.scheduleViewport()
    }

    /// Replace: a press while a step is still searching waits for it, as
    /// Next and Previous do, and then replaces the match that step selected:
    /// each press replaces one match, once (a press that ran at once found
    /// only the caret after the last replacement and replaced nothing).
    private func replaceOne() {
        guard refreshReplaceState(), currentRegex() != nil else { NSSound.beep(); return }
        guard textView.isEditable else {
            findBar.status.stringValue = FindEngine.replaceRefusedMessage
            NSSound.beep()
            return
        }
        guard findStepper.pressReplace() == .start else { return }
        cancelSearchJobs()
        replaceSelectionAndStep()
    }

    /// Replaces the selection if it is exactly a match, then goes to the next.
    private func replaceSelectionAndStep() {
        guard refreshReplaceState(), let re = currentRegex() else { findStepper.reset(); NSSound.beep(); return }
        let ns = textView.string as NSString
        let sel = textView.selectedRange()
        // Replace the selection if it is a match, then move to the next.
        if let m = FindEngine.match(re, in: ns, exactly: sel) {
            let rep = FindEngine.replacement(for: m, in: ns, template: findBar.replaceField.stringValue, regex: re, options: findBar.options)
            if replaceAsOneStep(sel, with: rep, actionName: nil) {
                textView.setSelectedRange(NSRange(location: sel.location + (rep as NSString).length, length: 0))
            }
        }
        // One search: the next match, and the count (the stepper is running for this press).
        startFind(.step(backwards: false))
    }

    private func replaceAll() {
        guard refreshReplaceState(), let re = currentRegex(), let storage = textView.textStorage else { NSSound.beep(); return }
        // Off the main thread, within a longer time limit (it runs once);
        // nothing is replaced unless every match was found.
        cancelFind()
        let text = NSString(string: storage.string) as String
        let limit = FindEngine.timeLimit(forLength: storage.length, interactive: false)
        let template = findBar.replaceField.stringValue
        let options = findBar.options
        let breaks = doc.lineBreaks
        let token = FindCancelToken()
        findToken = token
        findBar.status.stringValue = String(localized: "Replacing…")
        FindJob.start(token: token, on: findQueue, work: {
            try FindEngine.boundedReplaceAll(re, in: text, template: template, options: options, lineBreaks: breaks,
                                             timeLimit: limit, isCancelled: { token.isCancelled })
        }, deliver: { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.findToken === token else { return }
                self.findToken = nil
                self.finishReplaceAll(text: text, breaks: breaks, result: result)
            }
        })
    }

    /// Replace All's result. A search that hit its time or match limit, or a
    /// text that changed meanwhile, replaces nothing (the bar says so); a
    /// complete result is applied as one undo step.
    private func finishReplaceAll(text: String, breaks: LineBreaks?, result: Result<FindEngine.ReplacePlan?, Error>) {
        switch result {
        case .failure(let error):
            findBar.status.stringValue = FindEngine.replaceAllMessage(for: error) ?? ""
            NSSound.beep()
        case .success(let plan):
            guard let plan else {
                findBar.status.stringValue = String(localized: "0 matches")
                NSSound.beep()
                return
            }
            // The same text and the same line breaks: a reload that changed only the break
            // kinds leaves the text equal, and the plan would write the old kinds back.
            guard let storage = textView.textStorage,
                  FindDelivery.replaceAllApplies(startText: text, startBreaks: breaks,
                                                 nowText: NSString(string: storage.string), nowBreaks: doc.lineBreaks) else {
                findBar.status.stringValue = String(localized: "The text changed, so nothing was replaced. Try Replace All again.")
                NSSound.beep()
                return
            }
            // One undo step: register the whole affected span as one change. A mixed file's
            // breaks: each one between the matches stays as it was, whether or not a match
            // gains or loses a break (LineBreaks.replaceAllEdit, which the tests run too).
            let applied = replaceAsOneStep(plan.edit.span, with: plan.edit.text, actionName: String(localized: "Replace All"), breakKinds: plan.edit.kinds)
            findBar.status.stringValue = FindEngine.replaceAllStatus(count: plan.count, applied: applied)
            // "Replaced 3" stays until the next edit.
            findRecount?.cancel()
            findRecount = nil
            if !applied { NSSound.beep() }
        }
    }

    // MARK: Preview

    /// The Certificate panel applies: a certificate file name, or PEM text
    /// near the start, in a language without its own preview. Not for a
    /// file held or shown as binary (a .crt that isn't DER or PEM).
    var showsCertificatePanel: Bool {
        binary == nil && !doc.language.hasPreview && Certificates.isCertificateText(textView.string, fileName: doc.fileURL?.lastPathComponent)
    }

    /// View › Show Preview applies: Markdown, HTML, CSV, or the Certificate panel.
    var previewApplies: Bool { doc.language.hasPreview || showsCertificatePanel }

    /// View › Show Preview (⌥⌘P): docked beside the text, or closed
    /// (detached too).
    func togglePreview() {
        if previewPane != nil {
            if previewPane?.renderer is CertificatePanel { CertificatePanel.closedByUser = true }
            closePreview()
            return
        }
        guard previewApplies else { NSSound.beep(); return }
        if showsCertificatePanel { CertificatePanel.closedByUser = false }
        dock(makePreviewPane())
        renderPreview()
        refreshPreviewToggles()
        onChange?(self)
    }

    private func makePreviewPane() -> PreviewPane {
        let pane = PreviewPane(renderer: makeRenderer(for: doc.language))
        pane.titleLabel.stringValue = pane.renderer is CertificatePanel ? String(localized: "Certificate") : String(localized: "Preview")
        pane.bar.onAction = { [weak self] item in self?.previewBarAction(item) }
        pane.bar.onExport = { [weak self] html in
            guard let self, let source = self.previewExportSource() else { NSSound.beep(); return }
            if html { self.exportHTML(source) } else { self.exportPDF(source) }
        }
        pane.applyPalette(palette)
        previewPane = pane
        updatePreviewBar()
        return pane
    }

    /// The preview bar scrolls the preview in step with the text (both ways, Markdown; the grid follows, CSV).
    private(set) var previewSyncsScroll = true

    /// The preview bar's state from the tab and its renderer.
    func updatePreviewBar() {
        guard let pane = previewPane else { return }
        let r = pane.renderer
        let csv = r as? CSVPreview, web = r as? PreviewController
        var s = PreviewBarState()
        s.items = PreviewBarItem.items(for: doc.language, certificate: r is CertificatePanel)
        s.syncScroll = previewSyncsScroll
        s.zoom = r.zoom
        s.allowJavaScript = web?.allowJavaScript ?? false
        s.allowNetwork = web?.allowNetwork ?? false
        s.detached = previewDetached
        s.sorted = csv?.isSorted ?? false
        s.rowCount = csv?.rowCountText ?? ""
        s.canGoBack = web?.canGoBack ?? false
        s.canGoForward = web?.canGoForward ?? false
        s.canGoHome = web.map { !$0.isHome } ?? false
        if let web, pane.titleLabel.stringValue != web.navigationTitle {
            pane.titleLabel.stringValue = web.navigationTitle
            pane.needsLayout = true
        }
        // Called after every render: a no-op unless something changed.
        if pane.bar.apply(s) { pane.needsLayout = true }
    }

    /// Whether the preview bar shows `item` enabled (View › Preview
    /// follows the bar).
    func previewBarEnables(_ item: PreviewBarItem) -> Bool {
        guard previewVisible, let pane = previewPane else { return false }
        updatePreviewBar()
        let s = pane.bar.state
        guard s.items.contains(item) else { return false }
        switch item {
        case .zoomIn: return PreviewZoom.canStep(s.zoom, in: true)
        case .zoomOut: return PreviewZoom.canStep(s.zoom, in: false)
        case .sortReset: return s.sorted
        case .back: return s.canGoBack
        case .forward: return s.canGoForward
        case .home: return s.canGoHome
        default: return true
        }
    }

    /// A preview bar button.
    func previewBarAction(_ item: PreviewBarItem) {
        guard let pane = previewPane else { return }
        switch item {
        case .back: preview?.goBack()
        case .forward: preview?.goForward()
        case .home: preview?.goHome()
        case .refresh:
            pane.renderer.refresh()
            renderPreview()
        case .syncScroll:
            previewSyncsScroll.toggle()
            if previewSyncsScroll { syncPreviewScroll() }
        case .zoomIn, .zoomOut:
            pane.renderer.zoom = PreviewZoom.step(pane.renderer.zoom, in: item == .zoomIn)
        case .allowJavaScript: previewAllowsJavaScript.toggle()
        case .allowNetwork: previewAllowsNetwork.toggle()
        case .detach: toggleDetachPreviewAction(nil)
        case .sortReset: (pane.renderer as? CSVPreview)?.resetSort()
        case .export, .rowCount: break
        }
        updatePreviewBar()
    }

    private func makeRenderer(for language: Language) -> PreviewRenderer {
        if !language.hasPreview {
            let c = CertificatePanel()
            c.isLarge = { [weak self] in self?.extrasPaused ?? false }
            return c
        }
        if language == .csv {
            let g = CSVPreview()
            g.isLarge = { [weak self] in self?.extrasPaused ?? false }
            g.currentText = { [weak self] in (self?.textView.string ?? "") as NSString }
            g.onApplied = { [weak self] in self?.updatePreviewBar() }
            g.onSelectField = { [weak self] offset in
                guard let self else { return }
                self.window?.makeKeyAndOrderFront(nil)
                self.window?.makeFirstResponder(self.textView)
                self.textView.setSelectedRange(NSRange(location: offset, length: 0))
                self.reveal(NSRange(location: offset, length: 0))
            }
            return g
        }
        let p = PreviewController()
        p.onLoaded = { [weak self] in self?.syncPreviewScroll() }
        p.onScrolledToLine = { [weak self] line in self?.previewScrolled(toLine: line) }
        p.onLink = { [weak self] action in self?.previewLink(action) }
        p.onNavigationChange = { [weak self] in self?.updatePreviewBar() }
        p.onNavigationError = { [weak self] text in self?.showNotice(text, buttons: []) }
        return p
    }

    private func dock(_ pane: PreviewPane, width: Double? = nil) {
        pane.setDetached(false)
        split.addArrangedSubview(pane)
        split.adjustSubviews()
        FolderSidebar.keepWidth(in: split)
        let total = split.bounds.width
        let area: NSView = hexPane ?? editorArea
        guard total > 0, let i = split.arrangedSubviews.firstIndex(of: area) else { return }
        if let width, width.isFinite, width > 0 {
            applyDockedPreviewWidth(width)
        } else {
            // Half the room right of a folder sidebar: the divider right after
            // the editor (the sidebar may sit before it).
            let left = area.frame.minX
            split.setPosition(left + (total - left) / 2, ofDividerAt: i)
        }
    }

    /// Moves the divider so the docked preview is `width` points wide.
    /// The preview is always the pane to the right of the editor (the
    /// split is vertical); the editor takes the difference. No-op when
    /// the preview isn't docked or the split has no size yet. The split's
    /// own 200 pt minimum still applies.
    func applyDockedPreviewWidth(_ width: Double) {
        guard width.isFinite, width >= 1, let pane = previewPane, pane.superview === split, !previewDetached else { return }
        guard let i = split.arrangedSubviews.firstIndex(of: pane), i > 0 else { return }
        split.layoutSubtreeIfNeeded()
        guard split.bounds.width > 1 else { return }
        let current = pane.frame.width
        guard abs(current - CGFloat(width)) >= 0.5 else { return }
        let prev = split.arrangedSubviews[i - 1]
        split.setPosition(prev.frame.maxX - (CGFloat(width) - current), ofDividerAt: i - 1)
    }

    /// A docked Markdown preview from the session, after the first frame
    /// (the same deferral as a detached preview: no preview work on the
    /// launch path). `width` nil: half the room, as Show Preview does.
    func restoreDockedPreview(width: Double?) {
        guard window != nil, previewPane == nil, !previewDetached, doc.language == .markdown else { return }
        dock(makePreviewPane(), width: width)
        renderPreview()
        updatePreviewBar()
        refreshPreviewToggles()
        onChange?(self)
        guard let width, width.isFinite, width > 0 else { return }
        // The split can still be 0 wide on this turn (the window's frame
        // lands with the first frame). Set the width once it has one.
        DispatchQueue.main.async { [weak self] in self?.applyDockedPreviewWidth(width) }
    }

    func closePreview() {
        previewTimer?.invalidate()
        // The front matter block as the reader left it, before it goes.
        preview?.keepFrontMatterState()
        if let pw = previewWindow {
            previewWindow = nil
            pw.closeReleasingPane()
        }
        let docked = previewPane?.superview === split
        previewPane?.removeFromSuperview()
        previewPane = nil
        if docked { FolderSidebar.keepWidth(in: split) }
        refreshPreviewToggles()
        onChange?(self)
    }

    /// View › Detach Preview (⇧⌥⌘P), or the header's Detach: the preview
    /// in its own window, bound to this tab's document. `frame`: where it
    /// was (session restore); `activate` false leaves the focus alone.
    /// Activated, the new window comes to the front and takes the focus
    /// (any preview: Markdown, CSV, HTML, the certificate panel).
    func detachPreview(frame: String? = nil, activate: Bool = true) {
        guard !previewDetached else { return }
        guard previewApplies else { NSSound.beep(); return }
        let pane = previewPane ?? makePreviewPane()
        let docked = pane.superview === split
        pane.removeFromSuperview()
        if docked { FolderSidebar.keepWidth(in: split) }
        let pw = PreviewWindowController(tab: self, pane: pane, frame: frame)
        previewWindow = pw
        if activate { pw.window?.makeKeyAndOrderFront(nil) } else { pw.window?.orderFront(nil) }
        renderPreview()
        updatePreviewBar()
        refreshPreviewToggles()
        onChange?(self)
    }

    /// View › Attach Preview, or the detached window's Attach: docked again.
    func attachPreview() {
        guard let pw = previewWindow, let pane = previewPane else { return }
        previewWindow = nil
        pw.closeReleasingPane()
        dock(pane)
        window?.makeKeyAndOrderFront(nil)
        renderPreview()
        updatePreviewBar()
        refreshPreviewToggles()
        onChange?(self)
    }

    @objc func toggleDetachPreviewAction(_ sender: Any?) {
        if previewDetached { attachPreview() } else { detachPreview() }
    }

    /// The user closed the detached window: the preview is closed.
    func previewWindowClosedByUser() {
        preview?.keepFrontMatterState()
        previewWindow = nil
        previewPane = nil
        previewTimer?.invalidate()
        // The editor may not become key again: the eyes turn off here.
        refreshPreviewToggles()
        onChange?(self)
    }

    /// The language changed: another renderer if this one doesn't draw it.
    private func previewLanguageChanged() {
        guard let pane = previewPane else { return }
        if !previewApplies { closePreview(); return }
        if !pane.renderer.handles(doc.language) {
            pane.replaceRenderer(makeRenderer(for: doc.language))
            pane.titleLabel.stringValue = pane.renderer is CertificatePanel ? String(localized: "Certificate") : String(localized: "Preview")
        }
        renderPreview()
    }

    var previewAllowsJavaScript: Bool {
        get { preview?.allowJavaScript ?? false }
        set { preview?.allowJavaScript = newValue; preview?.trustChanged(); renderPreview() }
    }

    var previewAllowsNetwork: Bool {
        get { preview?.allowNetwork ?? false }
        set { preview?.allowNetwork = newValue; preview?.trustChanged(); renderPreview() }
    }

    /// The file was reloaded from disk (a `git pull`, another editor):
    /// JavaScript and Network go back off, so new content never inherits
    /// a choice made for the old one.
    /// The setting saved for Home is cleared too, also while the preview
    /// shows a linked page, so Back/Home doesn't turn them on again.
    func resetPreviewTrust() {
        guard let p = preview else { return }
        let wasOn = p.allowJavaScript || p.allowNetwork
        p.resetTrust()
        if wasOn { p.trustChanged() }
        updatePreviewBar()
    }

    private func schedulePreview() {
        guard previewVisible else { return }
        previewTimer?.invalidate()
        // The render runs off the main thread; in large mode it waits for
        // a longer pause, so a huge document isn't re-rendered per word.
        previewTimer = Timer.scheduledTimer(withTimeInterval: extrasPaused ? 2 : 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderPreview() }
        }
    }

    func renderPreview() {
        guard let pane = previewPane else { return }
        let start = DispatchTime.now()
        pane.applyPalette(palette)
        previewWindow?.updateTitle()
        // The key of the live document's page (a linked page shown in the
        // preview has its own: its path), the file it resolves to; front
        // matter reads are kept per page.
        (pane.renderer as? PreviewController)?.documentKey = doc.fileURL.map(PreviewController.pageKey(for:)) ?? "untitled-\(ObjectIdentifier(self).hashValue)"
        (pane.renderer as? PreviewController)?.documentEncoding = doc.encoding
        // `string` is a copy (the renderers work on it off the main thread).
        pane.renderer.render(text: textView.string, language: doc.language, palette: palette,
                             baseURL: doc.fileURL?.deletingLastPathComponent(), fileName: doc.fileURL?.lastPathComponent)
        (pane.renderer as? PreviewController)?.noteMainThread(start)
        updatePreviewBar()
    }

    /// The user scrolled the preview: the editor follows (Markdown), and
    /// doesn't send its own scrolling back for a moment.
    private var followingPreviewUntil = Date.distantPast

    private func previewScrolled(toLine line: Double) {
        guard previewVisible, previewSyncsScroll, doc.language == .markdown, lineIndex.lineCount > 0 else { return }
        followingPreviewUntil = Date().addingTimeInterval(0.3)
        guard let target = PreviewScroll.targetLine(line, lineCount: lineIndex.lineCount) else { return }
        if target != topLine { scrollToLine(target) }
    }

    private func syncPreviewScroll() {
        guard let pane = previewPane, previewVisible, previewSyncsScroll, Date() >= followingPreviewUntil,
              !doc.language.hasCardPreview else { return }
        let top = topLine
        let fraction = lineIndex.lineCount > 1 ? Double(top) / Double(lineIndex.lineCount - 1) : 0
        pane.renderer.sync(line: top, fraction: fraction, language: doc.language)
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat { max(proposed, 200) }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat { min(proposed, splitView.bounds.width - 200) }
}

/// The tab's split view (folder sidebar | editor | preview | Find in
/// Files). It knows when the user is dragging one of its dividers: a
/// mouse-down on the split itself (its subviews take every other click)
/// starts a drag that lasts until the button is up. A click elsewhere in
/// the window that docks or closes a panel (the × of Find in Files) is not
/// a drag, though its mouse events are the current event while the panes
/// are resized.
final class PaneSplitView: NSSplitView {
    private(set) var isDraggingDivider = false

    /// The panes' widths with the folder sidebar, noted as it leaves for
    /// another tab, and the others' right after. NSSplitView shares the
    /// sidebar's room by proportion each time, so without this the preview
    /// grew on every return to the tab.
    private var withSidebar: (docked: [CGFloat], left: [CGFloat])?

    /// `leave` takes the sidebar out of the split.
    func sidebarLeaves(_ leave: () -> Void) {
        let docked = arrangedSubviews.map(\.frame.width)
        leave()
        withSidebar = (docked, arrangedSubviews.map(\.frame.width))
    }

    /// Before the sidebar docks again: how the panes right of the editor
    /// were with it. Nil when the panes or the split changed meanwhile.
    func widthsWithSidebar() -> [CGFloat]? {
        guard let w = withSidebar, w.docked.count > 2, w.left.count == arrangedSubviews.count,
              zip(w.left, arrangedSubviews).allSatisfy({ abs($0 - $1.frame.width) < 1.5 }) else { return nil }
        return w.docked
    }

    /// The panes right of the editor at these widths; the editor takes the difference.
    func restorePanes(_ widths: [CGFloat]) {
        guard widths.count == arrangedSubviews.count else { return }
        var right = bounds.width
        for i in stride(from: widths.count - 1, through: 2, by: -1) {
            right -= widths[i] + dividerThickness
            setPosition(right, ofDividerAt: i - 1)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isDraggingDivider = true
        super.mouseDown(with: event)
        // NSSplitView tracks the drag in its own loop: the button is up when it returns.
        if NSEvent.pressedMouseButtons & 1 == 0 { isDraggingDivider = false }
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingDivider = false
        super.mouseUp(with: event)
    }
}
