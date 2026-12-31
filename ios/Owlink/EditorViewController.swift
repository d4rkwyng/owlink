import UIKit
import UniformTypeIdentifiers
import os
import SwiftUI
import CedricCore
import CedricAI

// The field was too transparent on dark custom themes, letting the editor show
// through. Restyle only this alert's field chrome; its private hierarchy keeps
// the walk bounded, and both lifecycle hooks overwrite later UIKit restyles.
final class GoToLineAlertController: UIAlertController {
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        styleTextFieldBackgrounds()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        styleTextFieldBackgrounds()
    }

    private func styleTextFieldBackgrounds() {
        guard let textField = textFields?.first else { return }
        textField.backgroundColor = .systemBackground
        guard textField.isDescendant(of: view) else { return }
        var view = textField.superview
        while let current = view, current !== self.view {
            if current is UIVisualEffectView { break }
            current.backgroundColor = .systemBackground
            view = current.superview
        }
    }
}

/// One open document: a UITextView on an explicit TextKit 2 stack (as the
/// Mac's NSTextView), coloured by the core's highlighter, with the system
/// find and replace (⌘F, ⌥⌘F), a status line (language, encoding, line
/// ending, caret), Cedric's hints, the Markdown preview and Ask Cedric.
final class EditorViewController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate {
    let document: TextDocument
    let textView = EditorDocumentTextView(usingTextLayoutManager: true)
    let invisiblesOverlay = InvisiblesOverlay()
    lazy var regexFind = RegexFind(editor: self)
    /// The `[[` list, made at the first `[[` typed (WikiCompletionIOS).
    var wikiCompletion: WikiCompletionIOS?
    var contextBar: MarkdownContextBar?
    /// The Ask Cedric sheet is up: the format bar is off the keyboard.
    var contextBarHiddenForAsk = false
    private(set) var lineIndex = LineIndex()
    let markdownFenceIndex = FenceIndex()
    /// Left inset of the text before line numbers claim any of it.
    private let editorTextInsetLeft: CGFloat = 8
    /// This file's Readable Width choice. Nil follows Settings, which is off.
    private var readableWidthChoice: Bool?
    var writing = WritingModeState()
    var writingInset: CGFloat = 0
    var writingBaseInset: UIEdgeInsets?
    var writingUpdatePending = false
    var writingCenterPending = false
    private var writingLayoutSize = CGSize.zero
    var writingLargeReason: LargeDocument.Reason?
    /// The text range last dimmed (offsets, from the last paint). Stored
    /// NSTextRanges go stale after edits, so clearing works from this and the
    /// current viewport instead.
    var focusPaintedRange: NSRange?
    var focusCache: [Int]?
    var focusPalette: UInt32?
    /// Counts text edits: part of the dimming's cache key, so an edit before
    /// the focus never leaves the old paint standing.
    var editCount = 0
    private var highlightTimer: Timer?
    /// Painted backgrounds, bottom to top: Mark All's marks, the other
    /// occurrences, the matching bracket pair.
    enum HighlightKind { case mark, occurrence, bracket }
    struct HighlightPaint {
        let range: NSRange
        let textRange: NSTextRange
        let kind: HighlightKind
        var bracket: Bool { kind == .bracket }
    }
    /// The selection, visible range, generation and setting the
    /// occurrences were found for, and the marks' needle.
    struct HighlightKey: Equatable {
        var values: [Int]
        var mark: Occurrences.Needle?
    }
    var highlightPainted: [HighlightPaint] = []
    var highlightKey: HighlightKey?
    var highlightBrackets: [NSRange] = []
    var highlightOccurrenceRanges: [NSRange] = []
    var highlightMarkRanges: [NSRange] = []
    /// Mark All: the needle (nil: no marks), kept until Clear Marks and
    /// searched again in the visible text after edits and scrolls; the
    /// whole-document count for the status bar (nil when not counted).
    var markNeedle: Occurrences.Needle?
    var markCount: Int?
    var markCountTimer: Timer?
    var highlightBracketKey: [Int]?
    var highlightPalette: UInt32?
    var highlightCaretColor: UInt32?
    var highlightContrast = false
    var readableWidthOn: Bool { readableWidthChoice ?? AppSettings.readableWidthDefault }
    private var lastTextScrollOffsetY: CGFloat?
    /// A jump forces numbers on for this tab without changing the setting.
    private var jumpShowsLineNumbers = false
    private var lastLineNumbersSetting = AppSettings.lineNumbers
    /// Bookmarks and folds keep the numbers on too, so their markers show.
    private var showLineNumbers: Bool { AppSettings.lineNumbers || jumpShowsLineNumbers || !bookmarks.isEmpty || hasFolds }
    /// 1-based line drawn stronger in the gutter, the one just jumped to.
    private var markedLine: Int?
    private let lineNumberGutter = LineNumberGutter()
    private var colorizer: SyntaxColorizer!
    /// The highlighter's engine (its tokens find brackets for folding,
    /// and Fix Typos… reads them for SpellScope).
    var highlightEngine: HighlightEngine { colorizer.engine }
    /// Fix Typos…, while its card is up.
    var spellStep: SpellStepController?
    /// Fix Typos' checker, kept so Ignore All lasts while the document is open (astra-416).
    var typoChecker: TextCheckerSpelling?
    /// Each refreshSpellingMarks(): whether the system's checking was
    /// toggled to redraw the underlines (for the tests).
    private(set) var spellingMarkRefreshes: [Bool] = []
    let owl = EditorOwl()
    let hintBar = OwlHintBar()
    let statusBar = UIView()
    private let statusRow = UIStackView()
    let statusLabel = UILabel()
    private let wordsButton = UIButton(type: .system)
    private var wordsTimer: Timer?
    private var wordCount: Int?
    private let dailyKey = UUID().uuidString
    private let dailyQueue = DispatchQueue(label: "app.owlink.dailyWords", qos: .utility)
    private var dailyTimer: Timer?
    private var gutterLayoutScheduled = false
    /// Set while applyTextEdits replaces the text and reveals the selection:
    /// a scroll then defers the gutter to the next turn (TextKit 2 can spin
    /// finding the visible range mid-edit). User scrolling stays inline.
    var isApplyingTextEdits = false
    /// replaceDocumentVersion is changing the storage: it sets the line breaks itself.
    var replacingVersion = false
    /// The edit shouldChangeTextIn last let the system make, until the storage reports it.
    private var askedEdit: (range: NSRange, newLength: Int)?
    /// Gutter layouts run by scheduleGutterLayout (for tests).
    private(set) var scheduledGutterLayoutCount = 0
    /// Layouts forced for the width of unwrapped lines (for tests): each one
    /// measures the whole of a long line.
    private(set) var unwrappedLayoutPasses = 0
    /// The font unwrapped text was last laid out in; nil while it wraps.
    private var unwrappedLayoutFont: UIFont?
    /// A line over `LargeDocument.lineThreshold` wraps even with Wrap Lines off: unwrapped, TextKit measures all of it
    /// with every key (2.7 s at 500,000 characters, 0.15 s wrapped). Like large mode, only a new text ends it.
    private(set) var longLineWraps = false
    /// Whether this document's lines wrap: the setting, or a very long line.
    var wrapsLines: Bool { AppSettings.wrap || longLineWraps }
    private var saidLongLineWraps = false
    var dailyIdleInterval: TimeInterval = 1
    var dailyWordCountLimit = TextStats.maxCounted
    private var wordCountGeneration: Int?
    private var dailyBaselineArm = 0
    private var dailyBaselinePending = false
    private var dailyDropAfterBaseline = false
    private var dailyPendingWords: [Int] = []
    private static let dailyImmediateLimit = 100_000
    var dailyWords = DailyWordCounter.shared
    var copyPasteboard: any CopyPasteboard = SystemCopyPasteboard()
    var announceAccessibility: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }
    private var toolStatesCache: (generation: Int, selection: NSRange, explain: Bool, decode: Bool)?
    private weak var statisticsSheet: StatisticsViewController?
    private var statisticsTimer: Timer?
    let languageButton = UIButton(type: .system)
    let formatButton = UIButton(type: .system)
    /// In the bar that rides on the keyboard, only while it is up.
    let hideKeyboardButton = UIButton(type: .system)
    let split = UIStackView()
    var preview: PreviewController?
    var previewOn = false
    var lineIndentation: Indentation?
    /// Bookmarked lines (0-based) for this open document; they follow
    /// edits (storageEdited, applyTextEdits) and are not kept on close or
    /// reload.
    var bookmarks = Bookmarks()
    /// Whether a folder's files can be opened, for Open Quickly (tests replace it).
    var canReadFolder: @Sendable (_ folder: URL, _ document: URL) -> Bool = {
        PreviewFolderAccess.canRead(PreviewFolderAccess.facts(folder: $0, document: $1))
    }
    /// Code folding (Folding.swift): nil until the first fold. Not kept on
    /// close or reload.
    var folding: FoldingController?
    private(set) var generation = 0
    var markdownPasteboardReader: () -> (urls: [URL], string: String?) = {
        let pasteboard = UIPasteboard.general
        return (pasteboard.urls ?? [], pasteboard.string)
    }
    /// This text view's groupsByEvent, to put back on the next main-queue
    /// turn after applyTextEdit closed an open typing group (per editor:
    /// each has its own undo manager).
    var pendingGroupsByEvent: Bool?
    private var cachedIndentation: (generation: Int, value: Indentation?)?
    /// Offsets of closers inserted by pairing; quote overtype only skips these.
    var autoClosers: [Int] = []
    private var loading = false
    private(set) var palette = EditorPalettes.light
    private var previewTimer: Timer?
    /// Cedric, in the corner (as on the Mac).
    let owlSprite = OwlSprite()
    /// His bubble (the hint bar) is showing the current hint.
    private(set) var bubbleOpen = false
    /// The hint in the open bubble VoiceOver has been told of.
    private var announcedHint: String?
    private var lastHintCount = 0
    private var autoOpenedHint: String?
    private var textWidth: NSLayoutConstraint!
    /// Selection, scroll and keyboard while the preview covers the text
    /// (an iPhone Duo folded shut with the preview on).
    var continuity: EditorContinuity?
    /// Ask Cedric docked beside the text on wide screens.
    var askPanel: UIViewController?
    /// Ask Cedric as a sheet (compact width).
    private weak var askSheet: UIViewController?
    private var askPanelWidth: NSLayoutConstraint?
    private(set) var askModel: AskCedricModel?
    private var splitTrailing: NSLayoutConstraint!
    /// The split's bottom: on the status line, or (Focus Preview, the status
    /// line hidden) on the safe area's bottom.
    var splitBottom: NSLayoutConstraint!
    var splitBottomFocus: NSLayoutConstraint!
    /// Status line's bottom and height, offset from the view's bottom.
    private var statusBarBottomPin: NSLayoutConstraint!
    private var statusBarHeightPin: NSLayoutConstraint!
    /// A keyboard animation owns the pin; layout must not fight it.
    private var animatingStatusBar = false
    /// Focus Preview: the preview alone, editor, status line and owl hidden.
    var focusOn = false
    /// The preview was beside the text before Focus Preview (it comes back so).
    var previewOnBeforeFocus = false
    /// The draggable handle between text and preview (wide screens).
    let divider = SplitDivider()
    /// Where the seam sits, kept per size class; a drag in progress.
    var splitPosition: SplitPosition = .fold
    var dragFraction: Double?
    /// The preview's scroll share when the text was hidden: if it moved
    /// meanwhile, the text follows it when it comes back.
    var previewFractionAtHide: Double?
    var focusGestures: [UIGestureRecognizer] = []
    /// Undo and Redo in the bar, enabled from the text view's undo manager.
    lazy var undoItem = barItem(String(localized: "Undo"), "arrow.uturn.backward", "editor.undo") { [weak self] in
        self?.textView.undoManager?.undo()
    }
    lazy var redoItem = barItem(String(localized: "Redo"), "arrow.uturn.forward", "editor.redo") { [weak self] in
        self?.textView.undoManager?.redo()
    }
    /// Save, in the bar while "Save automatically" is off.
    lazy var saveItem: UIBarButtonItem = {
        let i = barItem(String(localized: "Save"), "square.and.arrow.down", "editor.save") { [weak self] in
            self?.saveDocument()
        }
        // Save is in the ••• menu's file group already.
        i.menuRepresentation = Self.notInOverflowMenu
        return i
    }()
    /// Unsaved text from a crash, for this document.
    enum Recovery {
        /// Ask Restore / Discard when the editor appears.
        case offer(RecoveryRecord)
        /// Restore was chosen already (at launch).
        case restore(RecoveryRecord)
        /// Another file is at the draft's path now: only its text is offered, to copy.
        case offerText(RecoveryRecord)
    }
    private var pendingRecovery: Recovery?
    /// The Restore / Discard question, until it is answered.
    var recoveryOffer: UIAlertController?
    /// Shows the question if it isn't up. (A var for tests: without a window scene an alert never finishes going away.)
    var showRecoveryOffer: (EditorViewController, UIAlertController) -> Void = { editor, a in
        if a.presentingViewController == nil { editor.presentWhenFree(a, triesLeft: 0) }
    }
    /// Restore was chosen while the file could not be changed: offered again once it can.
    var recoveryWaiting: RecoveryRecord?
    var recoveryWriter: RecoveryWriter!
    /// The Keep Mine / Use Theirs chooser is up (or queued to be).
    var externalChoiceUp = false
    #if DEBUG
    /// Tests: what presentWhenFree sees on top (the test bundle has no scene, so a second modal never shows).
    var testAlertTop: AlertPresentation.Top?
    /// Tests: tries the changed-elsewhere alert waits for (default 40, about ten seconds).
    var testChooserTries: Int?
    #endif
    /// The document is closing (Close, or a note opened from a link).
    var closing = false
    /// The folder grants this editor reads and writes beneath (tests: a
    /// registry of their own).
    lazy var folderGrants: PreviewFolderGrants = .shared
    /// Tests: who opens a linked note once this editor has closed (else
    /// the browser that presented it), and how the editor leaves the
    /// screen (a test window's dismissal never finishes without a host app).
    weak var linkedNoteOpenerForTests: LinkedNoteOpener?
    var dismissEditorForTests: ((@escaping () -> Void) -> Void)?
    /// Why the text is read-only right now (nothing: editable).
    var editGate: EditGate
    /// An iCloud conflict is being dealt with (copied, then asked).
    var conflictResolver: ConflictResolver?
    /// The conflict's versions couldn't all be copied, so nothing was asked.
    var conflictBackUpFailed = false
    /// A save failed: shown until one succeeds.
    let saveErrorBanner = SaveErrorBanner()
    /// The strip shows the recovery-copy failure (astra-15).
    var recoveryCopyFailureShown = false
    /// A save failed since the last successful save.
    var lastSaveFailed = false
    /// Insert Image's Files and Photos pickers report here.
    let imagePickerDelegate = ImagePickerDelegate()
    /// "Isn't valid UTF-8, opened as Latin-1 (a guess)": made when first shown.
    var encodingNotice: EncodingNoticeBar?
    /// Keep was chosen: the guess is the user's, the notice doesn't come back.
    var encodingNoticeKept = false
    /// Reopen with Encoding is reading the file.
    var reopenRead: BoundedRead<Data>?

    /// The window (scene session) the editor is in, for `OpenDocuments`.
    let windowID: String
    /// Edit / Done (read mode), or a disabled Read Only (a binary file).
    lazy var editItem: UIBarButtonItem = {
        let i = UIBarButtonItem(title: String(localized: "Edit"), image: nil, primaryAction: UIAction { [weak self] _ in
            self?.toggleEditing()
        })
        i.style = .done
        i.accessibilityIdentifier = "editor.edit"
        return i
    }()

    /// `readModeOnOpen`: nil follows the "Open Files Read-Only" setting.
    init(document: TextDocument, recovery: Recovery? = nil, windowID: String = UUID().uuidString, readModeOnOpen: Bool? = nil) {
        self.document = document
        self.pendingRecovery = recovery
        self.windowID = windowID
        self.editGate = EditGate(readModeOnOpen: readModeOnOpen ?? AppSettings.openReadOnly, binary: document.openBinaryAnyway)
        super.init(nibName: nil, bundle: nil)
        _ = OpenDocuments.registry.register(path: document.recoveryPath, window: windowID)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setUpTextView()
        lastTextScrollOffsetY = textView.contentOffset.y
        setUpStatusBar()
        setUpLayout()
        setUpNavigation()
        colorizer = SyntaxColorizer(textView: textView, language: document.language.language)
        colorizer.lineIndex = { [weak self] in self?.lineIndex ?? LineIndex() }
        document.currentText = { [weak self] in self?.textView.text }
        document.onReload = { [weak self] in self?.loadText() }
        document.onExternalChange = { [weak self] in self?.externalChange() }
        document.onSaveHeldForConflict = { [weak self] in self?.saveHeldForConflict() }
        document.onSaveError = { [weak self] error in self?.saveFailed(error) }
        document.onVersionNotKept = { [weak self] in
            guard let self, !self.closing else { return }
            self.toast(String(localized: "Couldn’t keep the version before this save, so it won’t be in Restore Previous Version."))
        }
        document.onEditingAllowed = { [weak self] allowed in self?.setEditLock(.documentLocked, !allowed) }
        document.onEditedChange = { [weak self] in self?.updateEdited() }
        document.onFileMoved = { [weak self] oldURL, newURL in self?.documentMoved(from: oldURL, to: newURL) }
        recoveryWriter = RecoveryWriter(document: document) { [weak self] in self?.textView.text ?? "" }
        recoveryWriter.onDraftWriteFailureChanged = { [weak self] failed in self?.recoveryCopyWriteFailed(failed) }
        document.onSaved = { [weak self] in
            guard let self, !self.closing else { return }
            self.dailyWordsSaved()
            // Edits made while it saved keep their copy.
            if self.document.hasUnsavedChanges { self.recoveryWriter.textChanged() } else { self.recoveryWriter.clear() }
            self.saveErrorBanner.hide()
            self.lastSaveFailed = false
            self.recoveryCopyFailureShown = false
        }
        owl.onChange = { [weak self] in self?.showHint() }
        owl.onNote = { [weak self] note in self?.toast(note) }
        // Said once there is an engine to ask: with none, the note says that instead (astra-680).
        owl.onLooking = { [weak self] in self?.toast(String(localized: "Cedric is looking…")) }
        owl.onReconsentNeeded = { [weak self] in self?.presentReconsent() }
        lastLineNumbersSetting = AppSettings.lineNumbers
        applySettings()
        loadText()
        // Until the offer is up and answered (viewDidAppear), nothing is typed.
        if case .offer? = pendingRecovery { editGate.set(.recoveryOffer, true) }
        applyEditGate()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: AppSettings.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(highlightContrastChanged),
                                               name: UIAccessibility.darkerSystemColorsStatusDidChangeNotification, object: nil)
        // As the Mac does: TextKit 2's content storage owns the storage's delegate.
        NotificationCenter.default.addObserver(self, selector: #selector(storageEdited),
                                               name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
        NotificationCenter.default.addObserver(self, selector: #selector(documentStateChanged),
                                               name: UIDocument.stateChangedNotification, object: document)
        for n in [NSNotification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                  .NSUndoManagerWillCloseUndoGroup] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoChanged(_:)), name: n, object: nil)
        }
        // With "Save automatically" off nothing saves on the way out: the
        // recovery copy is written now rather than up to 3 s later.
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resignedActive),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        // A detached preview window of this document wants its text.
        NotificationCenter.default.addObserver(self, selector: #selector(detachedPreviewNeedsText(_:)),
                                               name: DetachedPreviews.needsText, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameWillChange(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        // Opening or closing an iPhone Duo is a size-class change (compact
        // outside, regular inside; outer landscape is compact both ways).
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self,
                                 UITraitVerticalSizeClass.self]) { (self: Self, _: UITraitCollection) in
            self.splitPosition = self.splitStore.position(regularWidth: self.traitCollection.horizontalSizeClass == .regular,
                                                          regularHeight: self.traitCollection.verticalSizeClass == .regular)
            self.applySettings()
            self.layoutPreview()
            self.updateAskPanelForWidth()
            self.view.setNeedsLayout()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The editor now covers the browser: the scene-level title colour
        // (the window's interface style) goes on here, not as it slides in.
        // Not when it is going: a sheet that finishes dismissing after the
        // close has started (closing with Settings or Ask Cedric on its way
        // out) calls this late, and theming the window again then would
        // uncover the browser in the theme's style. A dismissal that was
        // cancelled is no longer under way here, so the theme comes back.
        themesWindow = !isLeaving
        applyBarStyle()
        EditorBarStyle.renderNavigationBarIfRequested(navigationController?.navigationBar)
        updateEdited()
        colorizer.colorViewport()
        scheduleEditorHighlights(selectionChanged: false)
        if !saidLongLineWraps { sayLongLineWraps() }
        if let r = pendingRecovery {
            pendingRecovery = nil
            switch r {
            case .restore(let rec): restoreRecovered(rec)
            case .offer(let rec):
                offerRecovered(rec)
            case .offerText(let rec): RecoveryOffer.present(RecoveryOffer.notFoundAlert(for: rec) {}, self)
            }
        }
    }

    // MARK: Setup

    private func setUpTextView() {
        textView.delegate = self
        invisiblesOverlay.textView = textView
        textView.invisiblesOverlay = invisiblesOverlay
        textView.addSubview(invisiblesOverlay)
        disableAutomaticSubstitutions(textView)
        textView.isFindInteractionEnabled = true
        textView.regexFind = regexFind
        textView.findInteraction?.optionsMenuProvider = { [weak self] defaults in
            guard let self else { return UIMenu(children: defaults) }
            let toggle = UIAction(title: String(localized: "Regex"), state: self.regexFind.enabled ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.regexFind.setEnabled(!self.regexFind.enabled)
            }
            toggle.accessibilityIdentifier = "find.regex"
            toggle.accessibilityLabel = String(localized: "Regex")
            toggle.accessibilityHint = String(localized: "Search with regular expressions")
            return UIMenu(children: defaults + [toggle, UIMenu(options: .displayInline, children: self.markActions())])
        }
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = UIEdgeInsets(top: 10, left: editorTextInsetLeft, bottom: 80, right: 8)
        textView.accessibilityIdentifier = "editor.text"
        textView.allowsEditingTextAttributes = false
        textView.markdownKeysEnabled = { [weak self] in self?.markdownEditable ?? false }
        textView.completionKeysEnabled = { [weak self] in self?.wikiCompletion?.wantsKeys ?? false }
        textView.completionEscapeEnabled = { [weak self] in self?.wikiCompletion?.wantsEscape ?? false }
        textView.onCompletionKey = { [weak self] key in self?.wikiCompletion?.key(key) }
        textView.onMarkdownTab = { [weak self] in self?.handleMarkdownTab(forward: true) }
        textView.onBacktab = { [weak self] in self?.handleBacktab() }
        textView.linesEditable = { [weak self] in self?.lineEditable ?? false }
        textView.onMarkdownPaste = { [weak self] in self?.handleMarkdownPaste() ?? false }
        textView.onKeyboardCaretMove = { [weak self] in
            self?.scheduleWritingUpdate(center: true)
            self?.scheduleEditorHighlights(selectionChanged: false)
        }
        textView.onBackspace = { [weak self] in
            guard let self, let folding, textView.markedTextRange == nil, textView.selectedRange.length == 0 else { return false }
            let open = folding.state.foldsJoinedByDelete(at: textView.selectedRange.location, backward: true)
            folding.unfold(open)
            return !open.isEmpty
        }
        textView.onTypewriterScroll = { [weak self] in
            guard let self, self.writing.typewriter, self.writingLargeReason == nil else { return false }
            self.updateWriting(center: true)
            return true
        }
    }

    private func setUpStatusBar() {
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        statusLabel.textColor = .secondaryLabel
        statusLabel.accessibilityIdentifier = "editor.status"
        wordsButton.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        wordsButton.titleLabel?.lineBreakMode = .byTruncatingTail
        wordsButton.clipsToBounds = true
        wordsButton.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        wordsButton.setContentHuggingPriority(.init(249), for: .horizontal)
        wordsButton.accessibilityIdentifier = "status.words"
        wordsButton.isHidden = true
        wordsButton.addAction(UIAction { [weak self] _ in self?.showStatistics() }, for: .primaryActionTriggered)
        for b in [languageButton, formatButton] {
            b.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
            b.showsMenuAsPrimaryAction = true
            b.setContentCompressionResistancePriority(.init(999), for: .horizontal)
        }
        statusLabel.setContentCompressionResistancePriority(.init(999), for: .horizontal)
        languageButton.accessibilityIdentifier = "editor.language"
        formatButton.accessibilityIdentifier = "editor.format"
        hideKeyboardButton.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hideKeyboardButton.accessibilityLabel = String(localized: "Hide Keyboard")
        hideKeyboardButton.accessibilityIdentifier = "editor.hideKeyboard"
        hideKeyboardButton.isHidden = true
        hideKeyboardButton.addAction(UIAction { [weak self] _ in self?.hideKeyboard() }, for: .primaryActionTriggered)
        NSLayoutConstraint.activate([
            hideKeyboardButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            hideKeyboardButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
        ])
        let spacer = UIView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = statusRow
        for v in [languageButton, formatButton, spacer, wordsButton, statusLabel, hideKeyboardButton] { row.addArrangedSubview(v) }
        row.spacing = 10
        row.setCustomSpacing(0, after: spacer)
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(row)
        statusBar.backgroundColor = .secondarySystemBackground
        // Horizontal margins clear the corner curve; safe-area side insets
        // continue to apply in landscape.
        statusBar.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24)
        // iPadOS 26 draws the window's resize handle over the bottom trailing corner, about 30 points wide.
        if #available(iOS 26.0, *), traitCollection.userInterfaceIdiom == .pad { statusBar.directionalLayoutMargins.trailing = 44 }
        statusBar.insetsLayoutMarginsFromSafeArea = true
        var guide: UILayoutGuide = statusBar.layoutMarginsGuide
        if #available(iOS 26.0, *) { guide = statusBar.layoutGuide(for: .margins(cornerAdaptation: .horizontal)) }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            row.heightAnchor.constraint(equalToConstant: 20),
            // Centred in the full coloured band so a 34 pt bar does not leave
            // the labels sitting low; a 24 pt bar (keyboard or a small inset) is unchanged.
            row.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])
    }

    private func setUpLayout() {
        split.axis = .horizontal
        split.distribution = .fill
        split.spacing = 1
        split.addArrangedSubview(textView)
        for v in [split, statusBar] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        // Not an arranged subview, and not inside the text view: the numbers
        // stay on screen while the text scrolls.
        split.addSubview(lineNumberGutter)
        lineNumberGutter.onTapLine = { [weak self] line in self?.toggleBookmark(line: line - 1) }
        lineNumberGutter.onTapFold = { [weak self] line in self?.toggleFold(line: line - 1) ?? false }
        // Frame-based, placed in viewDidLayoutSubviews: the owl and his bubble.
        view.addSubview(owlSprite)
        view.addSubview(hintBar)
        hintBar.isHidden = true
        hintBar.onClose = { [weak self] in
            self?.bubbleOpen = false
            self?.owl.dismissCurrent()
            self?.showHint()
        }
        hintBar.onNext = { [weak self] in self?.owl.showNext() }
        hintBar.onFix = { [weak self] in self?.applyFix() }
        owl.isComposing = { [weak self] in self?.textView.markedTextRange != nil }
        hintBar.onIgnore = { [weak self] in self?.ignoreStylePhrase() }
        setUpOwlSprite()
        setUpDivider()
        setUpSaveErrorBanner()
        setUpFocusGestures()
        let g = view.safeAreaLayoutGuide
        splitTrailing = split.trailingAnchor.constraint(equalTo: g.trailingAnchor)
        splitBottom = split.bottomAnchor.constraint(equalTo: statusBar.topAnchor)
        splitBottomFocus = split.bottomAnchor.constraint(equalTo: g.bottomAnchor)
        // The text pane's width when the preview is beside it (the seam on
        // the fold of an unfolded iPhone Duo): set in updateSplit().
        textWidth = textView.widthAnchor.constraint(equalToConstant: 100)
        textWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: g.topAnchor),
            // Inside the safe area: clear of a vertical bar at the side, the
            // camera and the rounded corners in landscape.
            split.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            splitTrailing,
            splitBottom,
            statusBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // The bar rests at the screen edge, filling the home-indicator zone;
        // a docked keyboard lifts its shorter strip onto the keyboard.
        statusBarBottomPin = statusBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        statusBarHeightPin = statusBar.heightAnchor.constraint(equalToConstant: 24)
        NSLayoutConstraint.activate([statusBarBottomPin, statusBarHeightPin])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateStatusBarPin()
        updateStatusRowSpacing()
        updateWordsVisibility()
        updateSplit()
        updateAskPanelWidth()
        layoutOwl()
        layoutDivider()
        layoutGutter()
        spellStep?.position()
        updateUnwrappedContentSize()
        updateWritingInset()
        if writingLayoutSize != textView.bounds.size {
            writingLayoutSize = textView.bounds.size
            scheduleWritingUpdate()
            scheduleEditorHighlights(selectionChanged: false)
        }
        wikiCompletion?.layout()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self else { return }
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    /// The window's safe area excludes the keyboard and its accessory.
    private func homeInsetForStatusBar() -> CGFloat {
        view.window?.safeAreaInsets.bottom ?? 0
    }

    /// Where the status line's bottom goes for a keyboard frame (the guide's,
    /// or a notification's end frame; both include the Context Bar, the
    /// text view's inputAccessoryView). A software keyboard is handled by
    /// EditorPanes. With a hardware keyboard the "keyboard" is only the bar
    /// (44 pt over the home inset), which EditorPanes ignores as too short to
    /// be a keyboard; while the bar is attached and the frame covers the
    /// bottom edge, the status line sits on the frame's top instead, so it
    /// is never under the bar. The frame comes first: the bar view's own
    /// position lags behind an animation's end frame.
    func statusBottom(keyboard: CGRect, homeInset: CGFloat) -> CGFloat {
        let height = view.bounds.height
        let bottom = EditorPanes.statusBarBottom(viewHeight: height, keyboardTop: keyboard.minY,
                                                  keyboardBottom: keyboard.maxY, homeInset: homeInset)
        guard bottom == height, textView.isFirstResponder, let bar = contextBar else { return bottom }
        if keyboard.height > 0, keyboard.maxY >= height - 1, keyboard.minY < height - homeInset - 1 {
            return max(keyboard.minY, 0)
        }
        // A frame that stops at the home inset (the bar not counted yet):
        // the bar's own frame, once it is on screen at the bottom.
        guard bar.window != nil, keyboard.intersects(view.bounds),
              keyboard.maxY >= height - homeInset - 1 else { return bottom }
        let frame = bar.convert(bar.bounds, to: view)
        guard frame.height > 0, frame.intersects(view.bounds),
              frame.maxY >= view.bounds.maxY - homeInset - 1 else { return bottom }
        return min(bottom, frame.minY)
    }

    /// The keyboard guide in this view's coordinates, or nil before the
    /// window exists.
    private func keyboardFrameInView() -> CGRect {
        view.keyboardLayoutGuide.layoutFrame
    }

    private func updateStatusBarPin() {
        guard !animatingStatusBar, let pin = statusBarBottomPin else { return }
        let g = keyboardFrameInView()
        let homeInset = homeInsetForStatusBar()
        let y = statusBottom(keyboard: g, homeInset: homeInset)
        statusBarHeightPin.constant = EditorPanes.statusBarHeight(homeInset: y < view.bounds.height ? 0 : homeInset)
        let constant = y - view.bounds.height
        guard abs(pin.constant - constant) > 0.5 else { return }
        pin.constant = constant
    }

    /// Show, hide, and interactive drag. The end frame is in screen
    /// coordinates; a duration of 0 is an interactive update, applied now
    /// so layout can keep following the guide.
    @objc private func keyboardFrameWillChange(_ note: Notification) {
        guard let raw = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
              let pin = statusBarBottomPin else { return }
        let frame = keyboardFrame(raw)
        let homeInset = homeInsetForStatusBar()
        let y = statusBottom(keyboard: frame, homeInset: homeInset)
        let barHeight = EditorPanes.statusBarHeight(homeInset: y < view.bounds.height ? 0 : homeInset)
        let constant = y - view.bounds.height
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
        let curve = note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
        guard duration > 0.01 else {
            if abs(pin.constant - constant) > 0.5 { pin.constant = constant }
            statusBarHeightPin.constant = barHeight
            wikiCompletion?.layout(keyboardFrame: frame)
            return
        }
        animatingStatusBar = true
        let options = UIView.AnimationOptions(rawValue: curve << 16).union(.beginFromCurrentState)
        UIView.animate(withDuration: duration, delay: 0, options: options, animations: {
            pin.constant = constant
            self.statusBarHeightPin.constant = barHeight
            self.view.layoutIfNeeded()
            self.wikiCompletion?.layout(keyboardFrame: frame)
        }, completion: { _ in
            self.animatingStatusBar = false
            self.updateStatusBarPin()
        })
    }

    private func keyboardFrame(_ screen: CGRect) -> CGRect {
        guard let window = view.window else { return screen }
        let inWindow = window.convert(screen, from: window.screen.coordinateSpace)
        return view.convert(inWindow, from: window)
    }

    // MARK: Fold (iPhone Duo)

    /// The fold, as the system's "division" reserved regions (iOS 27.1+),
    /// in the view's coordinates: also while the phone is flat open
    /// (.includeInactive), since the crease is still there. None elsewhere.
    func folds() -> [CGRect] {
        if #available(iOS 27.1, *) {
            return view.reservedRegions(kind: .division, options: .includeInactive).map(\.frame)
        }
        return []
    }

    var rightToLeft: Bool { view.effectiveUserInterfaceLayoutDirection == .rightToLeft }

    var sideBySide: Bool { previewOn && !focusOn && !textView.isHidden && preview?.view.isHidden == false }

    /// The seam's position now: the drag in progress, else the kept one.
    var effectiveSplit: SplitPosition { dragFraction.map { .fraction($0) } ?? splitPosition }

    /// Text and preview side by side: the seam where it was put (a drag
    /// snaps to 1/3, 1/2, 2/3 or the fold), by default on the fold when
    /// there is one (an unfolded iPhone Duo), else in the middle.
    private func updateSplit() {
        guard sideBySide else {
            if textWidth.isActive { textWidth.isActive = false }
            return
        }
        let s = PreviewSplit.panes(effectiveSplit, content: split.frame, folds: folds(), spacing: 1, rightToLeft: rightToLeft)
        if split.spacing != s.gap { split.spacing = s.gap }
        if textWidth.constant != s.leading { textWidth.constant = s.leading }
        if !textWidth.isActive { textWidth.isActive = true }
    }

    private func setUpNavigation() {
        navigationItem.title = document.displayName
        navigationItem.style = .editor
        navigationItem.backAction = UIAction { [weak self] _ in self?.closeDocument() }
        navigationItem.documentProperties = UIDocumentProperties(url: document.fileURL)
        navigationItem.largeTitleDisplayMode = .never
        updateBarButtons()
    }

    func updateBarButtons() {
        let find = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak self] _ in
            self?.textView.findInteraction?.presentFindNavigator(showingReplace: false)
        })
        find.accessibilityIdentifier = "editor.find"
        find.title = String(localized: "Find")
        // Collapsed into the ••• menu (a narrow bar), Find would be a row of
        // its own there; the menu's Find submenu has it already.
        find.menuRepresentation = Self.notInOverflowMenu
        // Cedric himself is the owl in the editor's corner (OwlSprite), not
        // a small bar icon; Ask Cedric is also in the overflow menu.
        var items = [find]
        updateUndoItems()
        if SavePolicy.showsSaveButton(saveAutomatically: AppSettings.saveAutomatically) { items.insert(saveItem, at: 0) }
        if hasEditorPreview {
            let p = UIBarButtonItem(image: UIImage(systemName: previewOn ? "eye.fill" : "eye"), primaryAction: UIAction { [weak self] _ in
                self?.togglePreview()
            })
            p.title = String(localized: "Preview")
            p.accessibilityIdentifier = "editor.preview"
            // Long-press (or a secondary click): the full-screen and
            // new-window ways in, which a tap on the eye doesn't reach.
            p.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.previewMenuItems() ?? [])
            }])
            // Collapsed into the ••• menu (a narrow bar), the eye would add
            // its own Preview submenu there; the menu has one already.
            p.menuRepresentation = Self.notInOverflowMenu
            items.append(p)
            let f = UIBarButtonItem(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"), primaryAction: UIAction { [weak self] _ in
                self?.toggleFocusPreview()
            })
            f.title = String(localized: "Focus Preview")
            f.accessibilityLabel = String(localized: "Focus Preview")
            f.accessibilityIdentifier = "editor.focusPreview"
            // Not again in the ••• menu: Focus Preview is in its Preview submenu.
            f.menuRepresentation = Self.notInOverflowMenu
            items.append(f)
        }
        if focusOn {
            // Only the way back (and the overflow menu).
            let done = UIBarButtonItem(title: String(localized: "Edit"), image: nil, primaryAction: UIAction { [weak self] _ in
                self?.exitFocusPreview()
            })
            done.style = .done
            done.accessibilityHint = String(localized: "Leaves Focus Preview and shows the text.")
            done.accessibilityIdentifier = "editor.focusDone"
            if #available(iOS 27.0, *) { done.visibilityPriority = .high }
            navigationItem.pinnedTrailingGroup = nil
            navigationItem.rightBarButtonItems = [done]
            updateEdited()
            navigationItem.additionalOverflowItems = UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.focusMenuItems() ?? [])
            }
            return
        }
        // Which stay when the bar runs out of room (an iPhone's, a vertical
        // iPhone Duo's): Edit / Done, Find and Save. Undo and Redo give way
        // first (to the ••• menu): with them equal, a 402-pt iPhone kept
        // the two (disabled in read mode) and hid Edit, so a file opened
        // read-only showed no way to edit it. Collapsed, the two are one
        // row of the menu (historyMenuRow, Undo's), with Edit / Done in it
        // too: Redo never goes before Undo, nor Edit before both, so the
        // row is there whenever one of them has gone. Before iOS 27 there
        // are no priorities: UIKit may collapse any of them in any order,
        // so each keeps its own entry (updateHistoryMenuRow), and Edit / Done
        // is pinned instead (pinsEdit).
        if Self.barPrioritiesInForce, #available(iOS 27.0, *) {
            items.forEach { $0.visibilityPriority = .standard }
            undoItem.visibilityPriority = .standard
            redoItem.visibilityPriority = UIBarButtonItemVisibilityPriority(rawValue: UIBarButtonItemVisibilityPriority.standard.rawValue + 1)
            for i in [find, saveItem] { i.visibilityPriority = .high }
            // Edit / Done above all: the way out of read mode (iPhone's default).
            editItem.visibilityPriority = UIBarButtonItemVisibilityPriority(rawValue: UIBarButtonItemVisibilityPriority.high.rawValue + 1)
        }
        // Undo and Redo first (leading), then Save, Find, Preview, and
        // Edit / Done at the trailing end.
        let edit = configuredEditItem()
        if Self.pinsHistory {
            // An iPad: Undo, Redo and Edit / Done pinned at the trailing
            // edge, never collapsed into the ••• menu, which stays seven
            // rows (no history row there, Codex b18 re-check 2).
            navigationItem.pinnedTrailingGroup = historyGroup(edit)
        } else {
            // An iPhone and a file with a preview: the eye and Edit / Done
            // pinned, so UIKit shortens a long name in the title instead of
            // moving the eye to the ••• menu, whatever the priorities
            // ("README.md" was long enough). Without a preview, before iOS
            // 27 (no priorities): Edit / Done pinned alone. Among the others
            // iOS 26 put it last in the ••• menu, and a file opened
            // read-only showed no way to edit it.
            let eye = WindowSupport.isPhone ? items.firstIndex { $0.accessibilityIdentifier == "editor.preview" }.map { items.remove(at: $0) } : nil
            let pinned = [eye, eye != nil || Self.pinsEdit ? edit : nil].compactMap { $0 }
            navigationItem.pinnedTrailingGroup = pinned.isEmpty ? nil : UIBarButtonItemGroup(barButtonItems: pinned, representativeItem: nil)
            items.insert(contentsOf: [undoItem, redoItem], at: 0)
            if let edit, !pinned.contains(edit) { items.append(edit) }
        }
        navigationItem.rightBarButtonItems = items.reversed()
        updateEdited()
        // The rest in the system's own overflow menu (the ellipsis is
        // reserved for it), not an app-made "More" menu.
        navigationItem.additionalOverflowItems = UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.moreMenuItems() ?? [])
        }
    }

    /// Tests only: nil follows the runtime (barPrioritiesInForce).
    static var barPrioritiesOverrideForTests: Bool?

    func refreshPreviewAction() -> UIAction? {
        guard document.language.language == .markdown else { return nil }
        let action = UIAction(title: String(localized: "Refresh Preview"), image: UIImage(systemName: "arrow.clockwise"),
                              attributes: canRefreshPreview ? [] : .disabled) { [weak self] _ in
            self?.refreshPreviewMenu()
        }
        action.accessibilityIdentifier = "editor.menu.refreshPreview"
        return action
    }

    private var canChangePreviewTrust: Bool {
        document.language.language == .markdown && previewOn && preview?.isHome == true
    }

    func previewTrustActions() -> [UIAction] {
        guard document.language.language == .markdown, previewOn, let preview else { return [] }
        let attributes: UIMenuElement.Attributes = canChangePreviewTrust ? [] : .disabled
        let javaScript = UIAction(title: String(localized: "Allow JavaScript in Preview"), image: UIImage(systemName: "curlybraces"),
                                  attributes: attributes, state: preview.allowJavaScript ? .on : .off) { [weak self] _ in
            self?.togglePreviewJavaScript()
        }
        javaScript.subtitle = String(localized: "Off by default. Only for pages you trust. With Network on, scripts can send what the page shows elsewhere. Turns off when the file reloads from disk.")
        javaScript.accessibilityIdentifier = "editor.menu.allowJavaScript"
        let network = UIAction(title: String(localized: "Allow Network in Preview"), image: UIImage(systemName: "network"),
                               attributes: attributes, state: preview.allowNetwork ? .on : .off) { [weak self] _ in
            self?.togglePreviewNetwork()
        }
        network.subtitle = String(localized: "Off by default. Only for pages you trust. With JavaScript on, scripts can send what the page shows elsewhere. Turns off when the file reloads from disk.")
        network.accessibilityIdentifier = "editor.menu.allowNetwork"
        return [javaScript, network]
    }

    @objc func togglePreviewJavaScript() {
        guard canChangePreviewTrust else { return }
        preview?.allowJavaScript.toggle()
    }

    @objc func togglePreviewNetwork() {
        guard canChangePreviewTrust else { return }
        preview?.allowNetwork.toggle()
    }

    // MARK: Text

    private func loadText() {
        // The text is replaced: Fix Typos…'s offsets no longer match it.
        spellStep?.close()
        clearEditorHighlights()
        loading = true
        let sel = textView.selectedRange
        folding?.reset()
        textView.text = document.text
        invisiblesOverlay.textChanged()
        let font = AppSettings.font(for: document.language.language, traits: traitCollection)
        textView.font = font
        textView.textColor = UIColor(hex: palette.foreground)
        textView.typingAttributes = [.font: font, .foregroundColor: UIColor(hex: palette.foreground)]
        lineIndex = LineIndex(textView.textStorage.string as NSString)
        writingLargeReason = LargeDocument.reason(for: lineIndex)
        // Before anything lays the new text out at the old width.
        if !updateLongLineWrap() { updateUnwrappedContentSize() }
        clearFocusRendering()
        updateWritingInset()
        applyProseChecking()
        markdownFenceIndex.invalidateAll()
        refreshEncodingNotice()
        // Read again from disk: the new content needs its own preview trust.
        preview?.resetTrust()
        cachedIndentation = nil
        lineIndentation = nil
        let hadBookmarks = !bookmarks.isEmpty
        bookmarks = Bookmarks()
        applyTabStops()
        autoClosers = []
        if NSMaxRange(sel) <= (textView.text as NSString).length { textView.selectedRange = sel }
        loading = false
        // The text was replaced from disk: the old undo steps' ranges no
        // longer match it.
        textView.undoManager?.removeAllActions()
        colorizer.setLanguage(document.language.language)
        generation += 1
        regexFind.invalidate()
        dailyTimer?.invalidate()
        countDailyWords(baseline: true)
        scheduleWordCount()
        scheduleStatisticsUpdate()
        updateStatus()
        updateBarButtons()
        scheduleOwl()
        refreshPreview()
        askModel?.documentReplaced()
        scheduleMarkRecount()
        scheduleEditorHighlights()
        if hadBookmarks { bookmarksChanged() }
    }

    @objc private func storageEdited() {
        let textStorage = textView.textStorage
        let edited = textStorage.editedRange, delta = textStorage.changeInLength
        guard textStorage.editedMask.contains(.editedCharacters), !loading else { return }
        invisiblesOverlay.textChanged()
        clearEditorHighlights()
        editCount += 1
        // Marks follow the text: the stale paint is gone; find them again
        // in view after the pause, and recount.
        if hasMarks {
            scheduleMarkRecount()
            scheduleEditorHighlights(selectionChanged: false)
        }
        let oldRange = NSRange(location: edited.location, length: edited.length - delta)
        shiftAutoClosers(oldRange: oldRange, newLength: edited.length)
        if edited.length == 2, delta == 2, textView.undoManager?.isRedoing == true { redidQuotePair(at: edited.location) }
        folding?.textEdited(oldRange: oldRange, newLength: edited.length, storage: textStorage)
        spellStep?.textEdited(oldRange, newLength: edited.length)
        if !isApplyingTextEdits, !replacingVersion { noteSystemEdit(oldRange, newLength: edited.length) }
        askedEdit = nil
        let oldLines = lineIndex.lineCount
        // Bookmarks follow their lines, measured against the old text
        // (applyTextEdits then puts structured edits' own set in place).
        var bookmarkEdit: (first: Int, removed: Int, wholeLines: Bool)?
        if !bookmarks.isEmpty {
            let a = lineIndex.line(containing: oldRange.location), b = lineIndex.line(containing: NSMaxRange(oldRange))
            bookmarkEdit = (a, b - a, lineIndex.starts[a] == oldRange.location && lineIndex.starts[b] == NSMaxRange(oldRange))
        }
        let first = lineIndex.replace(oldRange, newLength: edited.length, in: textStorage.string as NSString)
        if let e = bookmarkEdit {
            bookmarks.adjust(firstLine: e.first, removed: e.removed, inserted: lineIndex.lineCount - oldLines + e.removed,
                             wholeLines: e.wholeLines)
            lineNumberGutter.bookmarked = Set(bookmarks.lines.map { $0 + 1 })
        }
        if writingLargeReason == nil,
           let reason = LargeDocument.reason(afterEditOf: lineIndex.lines(from: first, throughEditIn: edited), in: lineIndex) {
            writingLargeReason = reason
            clearFocusRendering()
            updateWritingInset()
            applyProseChecking()
            if !writing.isOff { showWritingPaused(reason) }
            // Large mode turns folding off, as on the Mac (after the edit).
            DispatchQueue.main.async { [weak self] in self?.foldingContextChanged() }
        }
        if !longLineWraps, LargeDocument.needsChunks(afterEditOf: lineIndex.lines(from: first, throughEditIn: edited), in: lineIndex) {
            // After the edit: TextKit can't take another width in the middle of it.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.updateLongLineWrap(), self.writing.isOff else { return }
                self.sayLongLineWraps()
            }
        }
        markdownFenceIndex.invalidate(fromLine: first)
        colorizer?.textDidChange(firstLine: first, lastLine: lineIndex.line(containing: NSMaxRange(edited)),
                                 lineDelta: lineIndex.lineCount - oldLines)
    }

    /// The text view changed its text itself: a mixed file's line breaks follow, from what the storage reports.
    /// Input methods and the system's Undo and Redo don't all come through shouldChangeTextIn. Before `lineIndex`
    /// is changed: it still says where the old text's breaks were.
    private func noteSystemEdit(_ old: NSRange, newLength: Int) {
        guard document.followsLineBreaks else { return }
        let first = lineIndex.line(containing: old.location), last = lineIndex.line(containing: NSMaxRange(old))
        let newlines = first < last ? (first + 1...last).map { lineIndex.starts[$0] - 1 - old.location } : []
        let undo = textView.undoManager
        document.noteSystemEdit(old, newLength: newLength, oldNewlines: newlines, asked: askedEdit,
                                in: textView.textStorage.string as NSString,
                                origin: undo?.isUndoing == true ? .undo : undo?.isRedoing == true ? .redo : .edit)
    }

    func textViewDidChange(_ textView: UITextView) {
        scheduleWritingUpdate()
        scheduleEditorHighlights(selectionChanged: false)
        generation += 1
        regexFind.invalidate()
        dailyTimer?.invalidate()
        let timer = Timer(timeInterval: dailyIdleInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.commitDailyWords() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dailyTimer = timer
        scheduleWordCount()
        scheduleStatisticsUpdate()
        updateDocumentChangeCount()
        recoveryWriter.textChanged()
        updateUndoItems()
        updateStatus()
        scheduleOwl()
        askModel?.documentEdited()
        askModel?.scheduleScopeRefresh()
        wikiTextChanged()
        // Also hides numbers shown only for bookmarks once the last one goes.
        // Not on this turn: the text may have just been replaced through the
        // storage, and finding the visible range mid-edit can make TextKit 2
        // spin forever.
        if showLineNumbers || !lineNumberGutter.isHidden { scheduleGutterLayout() } else { layoutTextInsets() }
        updateUnwrappedContentSize()
        if previewOn || DetachedPreviews.hasPreviews(forPath: document.recoveryPath) {
            previewTimer?.invalidate()
            let delay = document.language.language == .csv && LargeDocument.reason(for: lineIndex) != nil ? 0.8 : 0.3
            previewTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPreview() }
            }
        }
        if textView.isFirstResponder { revealRange(textView.selectedRange) }
    }

    /// Lays out the gutter on the next main-queue turn, once for any number
    /// of edits in this one.
    private func scheduleGutterLayout() {
        guard !gutterLayoutScheduled else { return }
        gutterLayoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.gutterLayoutScheduled = false
                self.scheduledGutterLayoutCount += 1
                self.layoutGutter()
            }
        }
    }

    /// An edit applied through applyTextEdit is noted for the mixed line endings there and returns false. One the
    /// system is let make is noted when the storage reports it (noteSystemEdit), with its exact range from here.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        let allowed = systemAppliesTextChange(textView, range: range, replacement: replacement)
        if allowed, textView === self.textView, range.location != NSNotFound,
           NSMaxRange(range) <= textView.textStorage.length {
            askedEdit = (range, (replacement as NSString).length)
        }
        return allowed
    }

    /// True: the system makes the edit as typed. False: it was applied
    /// here (applyTextEdit) or isn't made.
    private func systemAppliesTextChange(_ textView: UITextView, range: NSRange, replacement: String) -> Bool {
        guard textView === self.textView, textView.isEditable, editGate.isEditable,
              textView.markedTextRange == nil else { return true }
        let text = textView.textStorage.string as NSString
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0,
              NSMaxRange(range) <= text.length else { return true }
        let language = document.language.language

        // Tab on several lines indents them (astra-310: it replaced them).
        if replacement == "\t", !self.textView.isPasting, spansLines(range, in: text) {
            indentLines(nil)
            return false
        }
        if replacement == "\t", !self.textView.isPasting {
            let resolved = resolvedLineIndentation(text)
            if resolved.tabTypesSpaces {
                let start = lineIndex.starts[lineIndex.line(containing: range.location)]
                let count = resolved.indentation.spacesToNextStop(in: text, lineStart: start, offset: range.location)
                let spaces = String(repeating: " ", count: count)
                return !applyTextEdit(TextEdit(range: range, replacement: spaces,
                                               selection: NSRange(location: range.location + spaces.utf16.count, length: 0)),
                                      actionName: String(localized: "Typing"))
            }
        }

        if replacement == "\n", !self.textView.isPasting {
            let singleLineSelection = range.length == 0
                || text.rangeOfCharacter(from: .newlines, options: [], range: range).location == NSNotFound
            if singleLineSelection {
                if language == .yaml,
                   let edit = MarkdownLists.newline(in: text, selection: range, language: .yaml,
                                                    tabWidth: currentLineIndentation(text).width,
                                                    useTabs: currentLineIndentation(text).usesTabs) {
                    return !applyTextEdit(edit, actionName: String(localized: "Typing"))
                }
                if language == .markdown, !isInMarkdownFence(at: range.location, in: text) {
                    if let edit = MarkdownTable.newline(in: text, selection: range) {
                        return !applyTextEdit(edit, actionName: String(localized: "Add Table Row"))
                    }
                    let indentation = markdownIndentation(for: text)
                    if let edit = MarkdownLists.newline(in: text, selection: range, language: .markdown,
                                                        tabWidth: indentation.width, useTabs: indentation.usesTabs) {
                        return !applyTextEdit(edit, actionName: String(localized: "Typing"))
                    }
                }
            }
            let line = lineIndex.line(containing: range.location)
            let edit = AutoEdit.newlineEdit(in: text, lineStart: lineIndex.starts[line], selection: range,
                                            language: language, unit: currentLineIndentation(text).unit)
            // Plain newline (no indent to keep): let the system insert it, as the Mac
            // falls back to insertNewline, so it stays in the current typing undo group.
            if edit.replacement == "\n", edit.selection == NSRange(location: range.location + 1, length: 0) {
                return true
            }
            return !applyTextEdit(edit, actionName: String(localized: "Typing"))
        }

        // Backspace only: UITextView reports the deleted character (caret-1, 1).
        // Forward delete is (caret, 1) and must not pair-delete, as on the Mac.
        if replacement.isEmpty, !self.textView.isPasting, range.length == 1, textView.selectedRange.length == 0,
           NSMaxRange(range) == textView.selectedRange.location,
           AppSettings.autoCloseBrackets, AutoEdit.pairs(in: language),
           AutoEdit.deletesPair(before: range.location < text.length ? text.character(at: range.location) : nil,
                                after: NSMaxRange(range) < text.length ? text.character(at: NSMaxRange(range)) : nil,
                                language: language) {
            let edit = TextEdit(range: NSRange(location: range.location, length: 2), replacement: "",
                                selection: NSRange(location: range.location, length: 0))
            return !applyTextEdit(edit, actionName: String(localized: "Typing"))
        }

        guard !self.textView.isPasting, replacement.utf16.count == 1, let raw = replacement.utf16.first else {
            return true
        }
        if replacement == ":", language == .python,
           let edit = pythonClauseEdit(in: text, selection: range) {
            return !applyTextEdit(edit, actionName: String(localized: "Typing"))
        }

        if AppSettings.autoCloseBrackets, AutoEdit.pairs(in: language) {
            switch AutoEdit.typing(raw, before: range.location > 0 ? text.character(at: range.location - 1) : nil,
                                   after: NSMaxRange(range) < text.length ? text.character(at: NSMaxRange(range)) : nil,
                                   hasSelection: range.length > 0, language: language,
                                   afterIsAutoClosed: autoClosers.contains(NSMaxRange(range))) {
            case .skip?:
                autoClosers.removeAll { $0 == range.location }
                textView.selectedRange = NSRange(location: range.location + 1, length: 0)
                return false
            case .pair(let pair)?:
                let edit = TextEdit(range: range, replacement: pair,
                                    selection: NSRange(location: range.location + 1, length: 0))
                guard applyTextEdit(edit, actionName: String(localized: "Typing")) else { return true }
                autoClosers.append(range.location + 1)
                if autoClosers.count > 16 { autoClosers.removeFirst(autoClosers.count - 16) }
                return false
            case .wrap(let open, let close)?:
                let inner = text.substring(with: range)
                let edit = TextEdit(range: range, replacement: open + inner + close,
                                    selection: NSRange(location: range.location + 1, length: range.length))
                return !applyTextEdit(edit, actionName: String(localized: "Typing"))
            case nil:
                break
            }
        }
        // Straight quotes are inserted exactly so UITextView cannot rewrite
        // them into typographic forms. (Its substitutions are off: a curly
        // quote or a long dash was typed on purpose and stays.)
        if replacement == "\"" || replacement == "'" {
            let edit = TextEdit(range: range, replacement: replacement,
                                selection: NSRange(location: range.location + 1, length: 0))
            return !applyTextEdit(edit, actionName: String(localized: "Typing"))
        }
        return true
    }

    func handleMarkdownTab(forward: Bool) {
        guard markdownEditable else { return }
        let text = textView.textStorage.string as NSString
        let selection = textView.selectedRange
        guard selection.location != NSNotFound, selection.location >= 0, selection.length >= 0,
              NSMaxRange(selection) <= text.length else {
            return
        }
        let singleLine = !spansLines(selection, in: text)
        if singleLine, !isInMarkdownFence(at: selection.location, in: text) {
            if let edit = MarkdownTable.tab(in: text, selection: selection, forward: forward),
               applyTextEdit(edit, actionName: String(localized: "Format Table")) { return }
            let indentation = markdownIndentation(for: text)
            if let edit = MarkdownLists.shiftItem(in: text, selection: selection, right: forward,
                                                  useTabs: indentation.usesTabs, tabWidth: indentation.width),
               applyTextEdit(edit, actionName: forward ? String(localized: "Indent") : String(localized: "Outdent")) { return }
        }
        if !forward { outdentLines(nil) } else if singleLine { textView.insertText("\t") } else { indentLines(nil) }
    }

    /// ⇧Tab: a table cell or list item back in Markdown, else the lines out
    /// a step, as on the Mac.
    func handleBacktab() {
        if markdownEditable { handleMarkdownTab(forward: false) } else { outdentLines(nil) }
    }

    private func spansLines(_ range: NSRange, in text: NSString) -> Bool {
        range.length > 0 && text.rangeOfCharacter(from: .newlines, options: [], range: range).location != NSNotFound
    }

    func handleMarkdownPaste() -> Bool {
        guard markdownEditable else { return false }
        let text = textView.textStorage.string as NSString
        let selection = textView.selectedRange
        guard selection.length > 0, !isInMarkdownFence(at: selection.location, in: text) else { return false }
        let pasteboard = markdownPasteboardReader()
        let pasted: String?
        if !pasteboard.urls.isEmpty {
            guard pasteboard.urls.count == 1 else { return false }
            let urls = pasteboard.urls
            pasted = urls[0].absoluteString
        } else if let string = pasteboard.string, MarkdownFormat.isURL(string) {
            pasted = string
        } else {
            return false
        }
        guard let pasted else { return false }
        return markdownLinkPaste(pasted)
    }

    func detectedIndentation(for text: NSString) -> Indentation? {
        if let cachedIndentation, cachedIndentation.generation == generation {
            return cachedIndentation.value
        }
        let value = Indentation.detect(text)
        cachedIndentation = (generation, value)
        return value
    }

    private func markdownIndentation(for text: NSString) -> Indentation {
        currentLineIndentation(text)
    }

    private func shiftAutoClosers(oldRange: NSRange, newLength: Int) {
        guard !autoClosers.isEmpty else { return }
        let end = NSMaxRange(oldRange)
        let delta = newLength - oldRange.length
        autoClosers = autoClosers.compactMap { offset in
            if offset >= end { return offset + delta }
            return offset < oldRange.location ? offset : nil
        }
    }

    /// Redo put a pair of quotes back: typing the closing one steps over it again.
    private func redidQuotePair(at location: Int) {
        let text = textView.textStorage.string as NSString
        let open = text.character(at: location)
        guard open == text.character(at: location + 1), [0x22, 0x27, 0x60].contains(open), AutoEdit.pairs(in: document.language.language) else { return }
        autoClosers.append(location + 1)
    }

    private func pythonClauseEdit(in text: NSString, selection: NSRange) -> TextEdit? {
        guard selection.length == 0 else { return nil }
        let line = lineIndex.line(containing: selection.location)
        let start = lineIndex.starts[line]
        guard selection.location - start <= 512 else { return nil }
        let head = text.substring(with: NSRange(location: start, length: selection.location - start))
        var above: [String] = []
        var position = start
        while position > 0, above.count < 300 {
            let previous = lineIndex.line(containing: position - 1)
            let lineRange = lineIndex.contentRange(ofLine: previous)
            above.append(lineRange.length > 4096 ? "x" : text.substring(with: lineRange).trimmingCharacters(in: .newlines))
            position = lineRange.location
        }
        let width = currentLineIndentation(text).width
        guard let indent = LanguageIndent.pythonClauseIndent(head: head, above: above, tabWidth: width) else { return nil }
        let body = head.drop { $0 == " " || $0 == "\t" }
        let replacement = indent + body + ":"
        return TextEdit(range: NSRange(location: start, length: selection.location - start), replacement: replacement,
                        selection: NSRange(location: start + (replacement as NSString).length, length: 0))
    }

    /// A URL pasted over a selection in Markdown becomes [selection](url),
    /// one undo step (MarkdownPaste.linkPaste); false: paste as usual.
    func markdownLinkPaste(_ pasted: String) -> Bool {
        guard markdownEditable else { return false }
        let text = textView.textStorage.string as NSString
        let selection = textView.selectedRange
        guard selection.length > 0, !isInMarkdownFence(at: selection.location, in: text),
              let edit = MarkdownPaste.linkPaste(in: text, selection: selection, pasted: pasted) else { return false }
        return applyTextEdit(edit, actionName: String(localized: "Paste"))
    }

    private func updateDocumentChangeCount() {
        let storage = textView.textStorage
        let matches = document.cleanCheckAllowed && DiskState.matchesDisk(textUTF16Length: storage.length, text: { storage.string },
                                            format: currentFormat,
                                            hasBOM: DiskState.includeBOM(encoding: document.encoding, onDisk: document.onDisk),
                                            lineBreaks: document.lineBreaksToCompare,
                                            onDisk: document.onDisk, onDiskUTF16Length: document.onDiskUTF16Length)
        if matches {
            document.textMatchesDisk()
            if document.hasUnsavedChanges { document.updateChangeCount(.cleared) }
            // Undone back to the file: the copy of the undone edit would be
            // offered as unsaved work after a crash.
            recoveryWriter?.clear()
        } else {
            document.updateChangeCount(.done)
        }
    }

    private func disableAutomaticSubstitutions(_ textView: UITextView) {
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.inlinePredictionType = .no
        // Math results typed after "=" are automatic completion too (iOS 18).
        if #available(iOS 18.0, *) { textView.mathExpressionCompletionType = .no }
        applyProseChecking()
    }

    /// Whether the system may check spelling and grammar here: writing only
    /// (Markdown and plain text, not data files such as CSV or PEM), never
    /// code, and not while large-document mode pauses the extras (as on the Mac).
    var proseCheckingApplies: Bool {
        let language = document.language.language
        return writingLargeReason == nil && SpellScope.isProse(language)
            && SpellScope.checks(language: language, fileName: document.fileURL.lastPathComponent)
    }

    /// Spelling and grammar underlines from the system's checker, by the
    /// settings and `proseCheckingApplies`. Autocorrect and the smart
    /// substitutions stay off. UITextView marks the whole document: in
    /// Markdown that includes fenced code and markup (the Mac skips those).
    /// With "Check spelling while typing" off the system checks nothing at
    /// all, grammar included, as the Mac turns off all of AppKit's
    /// automatic text checking with it (0.5.4).
    func applyProseChecking() {
        let spelling = systemSpelling
        var changed = textView.spellCheckingType != spelling
        textView.spellCheckingType = spelling
        if #available(iOS 27.0, *) {
            let grammar = systemGrammar ? UITextGrammarCheckingType.yes : .no
            changed = changed || textView.grammarCheckingType != grammar
            textView.grammarCheckingType = grammar
        }
        if changed, textView.isFirstResponder { textView.reloadInputViews() }
    }

    /// The system's spelling underlines by the settings: on only for prose
    /// with "Check spelling while typing" on.
    var systemSpelling: UITextSpellCheckingType {
        proseCheckingApplies && AppSettings.checkSpellingWhileTyping ? .yes : .no
    }

    /// The system's grammar marks (iOS 27): prose only, both settings on.
    /// Spelling off takes grammar with it, as on the Mac.
    var systemGrammar: Bool {
        systemSpelling == .yes && AppSettings.checkGrammarInProse
    }

    /// After Ignore All or Learn Word (the Mac's recheckMarks): the system's
    /// underlines are checked again, so a learned word loses its mark.
    /// Nothing to do where the system doesn't check (code, data, large mode,
    /// the setting off); checking is never left off where it should be on.
    func refreshSpellingMarks() {
        let wanted = systemSpelling
        let toggled = wanted == .yes && textView.spellCheckingType == .yes
        if toggled {
            textView.spellCheckingType = .no
            textView.spellCheckingType = .yes
        }
        spellingMarkRefreshes.append(toggled)
    }

    @objc func toggleCheckSpelling() { AppSettings.checkSpellingWhileTyping.toggle() }
    @objc func toggleCheckGrammar() { AppSettings.checkGrammarInProse.toggle() }

    func textViewDidBeginEditing(_ textView: UITextView) {
        disableAutomaticSubstitutions(textView)
        hideKeyboardButton.isHidden = false
        contextBar?.refreshStates()
    }
    func textViewDidEndEditing(_ textView: UITextView) {
        hideKeyboardButton.isHidden = true
        wikiCompletion?.hide()
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard textView === self.textView else { return UIMenu(children: suggestedActions) }
        var actions: [UIMenuElement] = []
        if let open = wikiLinkMenuAction(for: range) { actions.append(open) }
        if document.language.language == .markdown {
            let html = UIAction(title: String(localized: "Copy as HTML")) { [weak self] _ in
                self?.copyMarkdown(rich: false, selection: range)
            }
            html.accessibilityIdentifier = "editor.copyHTML"
            let rich = UIAction(title: String(localized: "Copy as Rich Text")) { [weak self] _ in
                self?.copyMarkdown(rich: true, selection: range)
            }
            rich.accessibilityIdentifier = "editor.copyRichText"
            actions.append(contentsOf: [html, rich])
        }
        if canInlineAssist(.explain, selection: range) {
            let explain = UIAction(title: String(localized: "Explain Selection"), image: UIImage(systemName: "questionmark.bubble")) { [weak self] _ in
                self?.inlineAssist(.explain, selection: range)
            }
            explain.accessibilityIdentifier = "ask.explainSelection"
            actions.append(explain)
        }
        if canInlineAssist(.rewrite, selection: range) {
            let rewrite = UIAction(title: String(localized: "Rewrite Selection"), image: UIImage(systemName: "pencil.line")) { [weak self] _ in
                self?.inlineAssist(.rewrite, selection: range)
            }
            rewrite.accessibilityIdentifier = "ask.rewriteSelection"
            actions.append(rewrite)
        }
        let states = textToolStates(selection: range)
        if states.explain {
            let action = UIAction(title: String(localized: "Explain Regex")) { [weak self] _ in
                guard let self, self.textView.selectedRange == range else { return }
                self.explainRegex()
            }
            action.accessibilityIdentifier = "tools.explainRegex"
            actions.append(action)
        }
        if states.decode {
            let action = UIAction(title: String(localized: "Decode Selection")) { [weak self] _ in
                guard let self, self.textView.selectedRange == range else { return }
                self.decodeSelection()
            }
            action.accessibilityIdentifier = "tools.decode"
            actions.append(action)
        }
        if canFindTodos {
            let action = UIAction(title: String(localized: "Find TODOs")) { [weak self] _ in self?.findTodos() }
            action.accessibilityIdentifier = "tools.findTodos"
            actions.append(action)
        }
        var menus = suggestedActions
        menus.append(lineEditMenu())
        if !actions.isEmpty {
            menus.append(UIMenu(title: String(localized: "Cedric"), options: .displayInline, children: actions))
        }
        return UIMenu(children: menus)
    }

    /// The hide-keyboard button, Esc and ⌘. on a hardware keyboard (and
    /// still the interactive drag down).
    @objc func hideKeyboard() {
        textView.resignFirstResponder()
        hideKeyboardButton.isHidden = true
    }

    override var keyCommands: [UIKeyCommand]? {
        if focusOn {
            // Esc leaves Focus Preview (nothing else wants it there).
            let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(exitFocusPreview))
            esc.wantsPriorityOverSystemBehavior = true
            return [esc]
        }
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(hideKeyboard))
        let dot = UIKeyCommand(title: String(localized: "Hide Keyboard"), action: #selector(hideKeyboard), input: ".", modifierFlags: .command)
        let quickly = UIKeyCommand(title: String(localized: "Open Quickly…"), action: #selector(openQuickly), input: "o", modifierFlags: [.command, .alternate])
        // Esc stays with find and other system uses when they want it.
        esc.wantsPriorityOverSystemBehavior = false
        return [esc, dot, quickly]
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        folding?.selectionChanged(byKey: self.textView.keyNavigating)
        scheduleWritingUpdate(center: false)
        scheduleEditorHighlights()
        contextBar?.refreshInlineSelectionStates()
        scheduleStatisticsUpdate()
        updateStatus()
        fadeOwlNearCaret()
        askModel?.scheduleScopeRefresh()
        wikiCompletion?.selectionChanged()
        // Find's Next moves the selection with the find bar up. That is the
        // "click next" jump: show the line number it landed on.
        guard textView.findInteraction?.isFindNavigatorVisible == true else { return }
        scheduleWritingUpdate(center: true)
        let line = lineIndex.line(containing: min(textView.selectedRange.location, lineIndex.length)) + 1
        jumpShowsLineNumbers = true
        markedLine = line
        layoutGutter()
        // Find's field has focus during Next/Previous. Skip this while the
        // person is dragging a selection or typing in the document.
        if !wrapsLines, !textView.isFirstResponder { revealRange(textView.selectedRange) }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        colorizer?.scheduleViewport()
        if scrollView === textView {
            invisiblesOverlay.refresh()
            wikiCompletion?.layout()
            if writing.focus { scheduleWritingUpdate(center: false) }
            scheduleEditorHighlights(selectionChanged: false)
        }
        fadeOwlNearCaret()
        if scrollView === textView {
            let offsetY = scrollView.contentOffset.y
            let movedVertically = lastTextScrollOffsetY.map { $0 != offsetY } ?? false
            lastTextScrollOffsetY = offsetY
            if movedVertically, askModel?.scope == .visible {
                askModel?.scheduleScopeRefresh()
            }
        }
        if scrollView === textView, showLineNumbers {
            // An edit's own scroll waits a turn; the user's drag does not.
            if isApplyingTextEdits { scheduleGutterLayout() } else { layoutGutter() }
        }
        // A detached preview window follows the text's place, roughly.
        if scrollView === textView, !textView.isHidden, DetachedPreviews.hasPreviews(forPath: document.recoveryPath) {
            DetachedPreviews.scroll(path: document.recoveryPath, fraction: textScrollFraction)
        }
    }

    func updateStatus() {
        let sel = textView.selectedRange
        let line = lineIndex.line(containing: min(sel.location, lineIndex.length))
        let col = sel.location - lineIndex.starts[line] + 1
        var s = String(localized: "Ln \(line + 1), Col \(col)")
        if sel.length > 0 { s += " · " + String(localized: "\(sel.length) selected") }
        if let marks = markCount { s += " · " + String(localized: "\(marks) marked") }
        statusLabel.text = s
        languageButton.setTitle(document.language.displayTitle, for: .normal)
        languageButton.menu = languageMenu()
        // A file that mixes line endings keeps each line's own: say so.
        let ending = document.mixedLineEndings ? String(localized: "\(document.lineEnding.displayName) (mixed)") : document.lineEnding.displayName
        // Until it is picked or kept: "Latin-1 (guessed)", as on the Mac.
        let encoding = document.encodingGuessed
            ? String(localized: "\(document.encoding.shortName) (guessed)") : document.encoding.displayName
        formatButton.setTitle("\(encoding) · \(ending)", for: .normal)
        formatButton.menu = formatMenu()
    }

    private func scheduleWordCount() {
        wordsTimer?.invalidate()
        guard textView.textStorage.length <= TextStats.maxCounted else {
            wordCount = nil
            wordsButton.isHidden = true
            return
        }

        wordsTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let text = Self.immutableCopy(self.textView.textStorage) as String
                let generation = self.generation
                Task { @MainActor [weak self] in
                    let count = await Task.detached(priority: .utility) {
                        let ns = text as NSString
                        return TextStats.count(ns, range: NSRange(location: 0, length: ns.length))
                    }.value
                    guard let self else { return }
                    guard self.generation == generation else {
                        self.scheduleWordCount()
                        return
                    }
                    self.wordCount = count?.words
                    self.wordCountGeneration = count == nil ? nil : generation
                    if let words = count?.words {
                        self.wordsButton.setTitle(localizedWordCount(words), for: .normal)
                    }
                    self.wordsButton.isHidden = count == nil
                    self.view.setNeedsLayout()
                }
            }
        }
    }

    func commitDailyWords() {
        dailyTimer?.invalidate()
        dailyTimer = nil
        countDailyWords(baseline: false)
    }

    func dailyWordsSaved() {
        commitDailyWords()
    }

    private func countDailyWords(baseline: Bool, dropAfter: Bool = false) {
        let key = dailyKey
        let storage = textView.textStorage
        if baseline {
            dailyBaselineArm &+= 1
            dailyBaselinePending = false
            dailyDropAfterBaseline = false
            dailyPendingWords = []
        }
        guard storage.length <= dailyWordCountLimit else {
            dailyBaselineArm &+= 1
            dailyBaselinePending = false
            dailyDropAfterBaseline = false
            dailyPendingWords = []
            wordCount = nil
            wordCountGeneration = nil
            dailyWords.drop(key)
            return
        }
        if wordCountGeneration == generation, let cached = wordCount {
            record(words: cached, baseline: baseline, dropAfter: dropAfter)
            return
        }
        if baseline && storage.length > Self.dailyImmediateLimit {
            // A long text is counted off the main thread, from a copy.
            dailyWords.drop(key)
            dailyBaselinePending = true
            let text = Self.immutableCopy(storage)
            let arm = dailyBaselineArm
            let counter = dailyWords
            dailyQueue.async { [self] in
                let words = TextStats.count(text, range: NSRange(location: 0, length: text.length))?.words
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.dailyBaselineArm == arm, counter === self.dailyWords else { return }
                        self.dailyBaselinePending = false
                        if let words { counter.rebaseOriginal(key: key, original: words) }
                        else { counter.drop(key) }
                        for words in self.dailyPendingWords.dropFirst() { counter.note(key: key, words: words) }
                        self.dailyPendingWords = []
                        if self.dailyDropAfterBaseline { counter.drop(key); self.dailyDropAfterBaseline = false }
                    }
                }
            }
            return
        }
        let words = TextStats.count(storage.string as NSString, range: NSRange(location: 0, length: storage.length))?.words
        record(words: words, baseline: baseline, dropAfter: dropAfter)
    }

    private func record(words: Int?, baseline: Bool, dropAfter: Bool) {
        if baseline { dailyWords.rebaseline(key: dailyKey, words: words) }
        else if dailyBaselinePending {
            if let words {
                if dailyPendingWords.isEmpty { dailyWords.note(key: dailyKey, words: words) }
                dailyPendingWords.append(words)
            } else {
                dailyWords.drop(dailyKey)
                dailyPendingWords = []
            }
        } else { dailyWords.note(key: dailyKey, words: words) }
        if dropAfter {
            if dailyBaselinePending { dailyDropAfterBaseline = true }
            else { dailyWords.drop(dailyKey) }
        }
    }

    func stopDailyWordTracking() {
        dailyTimer?.invalidate()
        dailyTimer = nil
        countDailyWords(baseline: false, dropAfter: true)
    }

    deinit {
        dailyTimer?.invalidate()
    }

    /// The narrowest iPad window (320 points, SceneDelegate's minimum) leaves too little room beside the window's handle
    /// for the language, the encoding and the caret's line: the space around them gives way first.
    private func updateStatusRowSpacing() {
        guard statusBar.directionalLayoutMargins.trailing > 24 else { return }
        let narrow = view.bounds.width < 360
        guard statusRow.spacing != (narrow ? 6 : 10) else { return }
        statusRow.spacing = narrow ? 6 : 10
        statusBar.directionalLayoutMargins.leading = narrow ? 16 : 24
    }

    private func updateWordsVisibility() {
        let fits = wordCount != nil && wordsButton.bounds.width > 1
        wordsButton.alpha = fits ? 1 : 0
        wordsButton.accessibilityElementsHidden = !fits
        wordsButton.isUserInteractionEnabled = fits
    }

    func textToolStates(selection: NSRange) -> (explain: Bool, decode: Bool) {
        if let cache = toolStatesCache, cache.generation == generation, cache.selection == selection {
            return (cache.explain, cache.decode)
        }
        let states: (explain: Bool, decode: Bool)
        if let text = selectedTextForTools(selection) {
            states = (RegexExplain.looksLikeRegex(text), Decode.decode(text) != nil)
        } else {
            states = (false, false)
        }
        toolStatesCache = (generation, selection, states.explain, states.decode)
        return states
    }

    private func selectedTextForTools(_ range: NSRange) -> String? {
        let length = textView.textStorage.length
        guard range.location != NSNotFound, range.location >= 0, range.length > 0, range.length <= 64 * 1024,
              range.location <= length, range.length <= length - range.location else { return nil }
        return (textView.textStorage.string as NSString).substring(with: range)
    }

    var canFindTodos: Bool { (1...4_000_000).contains(textView.textStorage.length) }

    @objc func explainRegex() {
        guard let text = selectedTextForTools(textView.selectedRange), RegexExplain.looksLikeRegex(text) else { return }
        presentTool(ToolResultViewController(title: String(localized: "Regex, explained"), body: RegexExplain.explain(text).text), bySelection: true)
    }

    @objc func decodeSelection() {
        guard let text = selectedTextForTools(textView.selectedRange), let result = Decode.decode(text) else { return }
        presentTool(ToolResultViewController(title: result.title, body: result.body), bySelection: true)
    }

    @objc func findTodos() {
        guard canFindTodos else { return }
        let text = textView.textStorage.string
        let language = document.language.language.rawValue
        let generation = generation
        Task { @MainActor [weak self] in
            let items = await Task.detached(priority: .userInitiated) { Todos.find(text, language: language) }.value
            guard let self, self.generation == generation else { return }
            self.presentTool(TodoListViewController(items: items) { [weak self] line in
                self?.revealLine(line)
            }, waitForPresentation: true, isValid: { [weak self] in
                self?.generation == generation
            })
        }
    }

    @objc func checkPrivateInfo() {
        guard textView.textStorage.length > 0 else { return }
        presentTool(PrivateInfoViewController(editor: self))
    }

    @objc func showStatistics() {
        commitDailyWords()
        let vc = StatisticsViewController(text: textView.textStorage.string, selection: textView.selectedRange,
                                          filePath: document.fileURL.path, documentLines: lineIndex.lineCount,
                                          dailyWords: dailyWords)
        presentTool(vc, anchor: wordsButton.isHidden || wordsButton.alpha == 0 ? nil : wordsButton)
    }

    private func scheduleStatisticsUpdate() {
        guard statisticsSheet != nil else { return }
        statisticsTimer?.invalidate()
        statisticsTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let statistics = self.statisticsSheet else { return }
                statistics.update(text: self.textView.textStorage.string, selection: self.textView.selectedRange,
                                  documentLines: self.lineIndex.lineCount)
            }
        }
    }

    private func presentTool(_ content: UIViewController, bySelection: Bool = false, anchor: UIView? = nil,
                             waitForPresentation: Bool = false, isValid: @escaping () -> Bool = { true }) {
        let nav = UINavigationController(rootViewController: content)
        nav.preferredContentSize = CGSize(width: 440, height: 420)
        if traitCollection.userInterfaceIdiom == .pad && traitCollection.horizontalSizeClass == .regular {
            nav.modalPresentationStyle = .popover
            if let popover = nav.popoverPresentationController {
                let source = anchor ?? textView
                popover.sourceView = source
                if bySelection, let range = textView.selectedTextRange {
                    let rect = textView.firstRect(for: range).intersection(textView.bounds)
                    popover.sourceRect = rect.isNull || rect.isEmpty ? textView.bounds : rect
                } else {
                    popover.sourceRect = source.bounds
                }
            }
        } else {
            nav.modalPresentationStyle = .pageSheet
            nav.sheetPresentationController?.detents = content is ToolResultViewController ? [.medium()] : [.medium(), .large()]
        }
        Task { @MainActor [weak self] in
            // Waiting behind another sheet (Settings, Ask Cedric) gives up
            // after about 5 s, so a late list doesn't pop up much later.
            var waits = 0
            while let self, isValid(), waits < 50,
                  self.viewIfLoaded?.window != nil || self.presentedViewController?.viewIfLoaded?.window != nil {
                if let presented = self.presentedViewController {
                    if presented.isBeingPresented || presented.isBeingDismissed {
                        try? await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    if let previous = presented as? UINavigationController,
                       previous.viewControllers.first is ToolResultViewController ||
                       previous.viewControllers.first is TodoListViewController ||
                       previous.viewControllers.first is PrivateInfoViewController ||
                       previous.viewControllers.first is StatisticsViewController {
                        await withCheckedContinuation { continuation in
                            presented.dismiss(animated: true) { continuation.resume() }
                        }
                        continue
                    }
                    guard waitForPresentation else { return }
                    waits += 1
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                if let statistics = content as? StatisticsViewController {
                    statistics.update(text: self.textView.textStorage.string, selection: self.textView.selectedRange,
                                      documentLines: self.lineIndex.lineCount)
                    self.statisticsSheet = statistics
                }
                self.present(nav, animated: true)
                return
            }
        }
    }

    func setLanguage(_ l: Language) {
        let oldHasPreview = hasEditorPreview
        let newHasPreview = l.hasPreview
        if l != document.language.language, previewOn, !(oldHasPreview && newHasPreview) {
            if focusOn { exitFocusPreview() }
            if previewOn { togglePreview() }
        }
        let changed = l != document.language.language
        if changed { foldingContextChanged() }
        document.language.choose(l)
        colorizer.setLanguage(l)
        if changed { spellStep?.languageChanged() }
        applySettings()
        updateStatus()
        updateBarButtons()
        updatePreviewHeader()
        if previewOn, hasEditorPreview {
            // Markdown <-> CSV/TSV <-> calendar or contacts keeps the preview open and swaps the renderer.
            refreshPreview()
            layoutPreview()
        }
        updateContextBar()
        scheduleOwl()
        // An edit card was checked as the old language.
        askModel?.documentEdited()
    }

    /// Asks first (it rewrites the whole file when saved); Undo puts it back.
    func setEncoding(_ e: TextEncoding) {
        guard e != document.encoding, editGate.isEditable else { return }
        guard TextCodec.canEncode(textView.text, as: e) else {
            toast(String(localized: "Some characters can’t be saved as \(e.displayName)."))
            return
        }
        let change = FormatChange(from: currentFormat, to: .init(encoding: e, lineEnding: document.lineEnding,
                                                                 mixedLineEndings: document.mixedLineEndings))
        confirmFormatChange(change, title: String(localized: "Save \(document.displayName) as \(e.displayName)?"),
                            message: String(localized: "When it is saved, the whole file is rewritten in \(e.displayName). You can undo this with Undo."))
    }

    func setLineEnding(_ le: LineEnding) {
        guard le != document.lineEnding || document.mixedLineEndings, editGate.isEditable else { return }
        let change = FormatChange(from: currentFormat, to: .init(encoding: document.encoding, lineEnding: le))
        let message = document.mixedLineEndings
            ? String(localized: "This file mixes line endings. When it is saved, every line ends with \(le.displayName). You can undo this with Undo.")
            : String(localized: "When it is saved, every line ending in the file is rewritten as \(le.displayName). You can undo this with Undo.")
        confirmFormatChange(change, title: String(localized: "Use \(le.displayName) line endings?"), message: message)
    }

    var currentFormat: FormatChange.Format {
        .init(encoding: document.encoding, lineEnding: document.lineEnding, mixedLineEndings: document.mixedLineEndings)
    }

    /// The one-time prompt for automatic checks that were on under the old
    /// notice (same wording as Settings, plus how to turn them on again).
    /// Confirm records the notice and lets the check go; Not now leaves them
    /// off for good (this notice version).
    private func presentReconsent() {
        guard view.window != nil, presentedViewController == nil,
              let server = AIStore.load().consentServerName ?? LocalAISettings.load().consentServerName else {
            owl.reconsentAnswered()
            return
        }
        let a = UIAlertController(
            title: LocalAISettings.consentTitle(server: server),
            message: LocalAISettings.consentMessage(server: server) + "\n\n"
                + LocalAISettings.reconsentNote(settingsPath: "Settings › Cedric AI"),
            preferredStyle: .alert)
        // Ignore input for the first second (a key pressed on a hardware
        // keyboard as it appears must not answer it).
        let gate = ReconsentSheetGate()
        let notNow = UIAlertAction(title: String(localized: "Not now"), style: .cancel) { [weak self] _ in
            _ = gate.respond(.notNow, in: .standard)
            self?.owl.reconsentAnswered()
        }
        let confirm = UIAlertAction(title: String(localized: "Confirm"), style: .default) { [weak self] _ in
            let outcome = gate.respond(.confirm, in: .standard)
            self?.owl.reconsentAnswered()
            if outcome == .confirmed { self?.scheduleOwl() }
        }
        a.addAction(notNow)
        a.addAction(confirm)
        notNow.isEnabled = false
        confirm.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + ReconsentSheetGate.inputDelay) {
            notNow.isEnabled = true
            confirm.isEnabled = true
        }
        present(a, animated: true)
    }

    private func confirmFormatChange(_ change: FormatChange, title: String, message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        a.addAction(UIAlertAction(title: String(localized: "Change"), style: .default) { [weak self] _ in
            self?.applyFormat(change, actionName: String(localized: "Change Encoding or Line Endings"))
        })
        present(a, animated: true)
    }

    /// Sets the encoding and line ending as one undoable step.
    /// An encoding that was picked is no guess any more; Undo brings the guess back.
    func applyFormat(_ change: FormatChange, actionName: String, guess: (guessed: Bool, kept: Bool)? = nil) {
        let before = (guessed: document.encodingGuessed, kept: encodingNoticeKept)
        let after = guess ?? (change.to.encoding == change.from.encoding ? before : (guessed: false, kept: true))
        document.encodingGuessed = after.guessed
        encodingNoticeKept = after.kept
        document.encoding = change.to.encoding
        document.lineEnding = change.to.lineEnding
        document.mixedLineEndings = change.to.mixedLineEndings
        updateDocumentChangeCount()
        if let um = textView.undoManager {
            um.registerUndo(withTarget: self) { $0.applyFormat(change.undo, actionName: actionName, guess: before) }
            um.setActionName(actionName)
        }
        refreshEncodingNotice()
        updateStatus()
        updateUndoItems()
    }

    // MARK: Settings and theme

    @objc private func settingsChanged() {
        let lineNumbers = AppSettings.lineNumbers
        if lastLineNumbersSetting && !lineNumbers {
            jumpShowsLineNumbers = false
            markedLine = nil
        }
        lastLineNumbersSetting = lineNumbers
        applySettings()
        UIMenuSystem.main.setNeedsRebuild()
        updateBarButtons()
        scheduleOwl()
        showHint()
    }

    private func applySettings() {
        let dark = traitCollection.userInterfaceStyle == .dark
        palette = AppSettings.theme.palette(systemIsDark: dark)
        invisiblesOverlay.color = UIColor(hex: palette.invisibles)
        invisiblesOverlay.isHidden = !AppSettings.showInvisibles
        updateContextBar()
        contextBar?.applyPalette(palette)
        applyBarStyle()
        let bg = UIColor(hex: palette.background)
        textView.backgroundColor = bg
        view.backgroundColor = bg
        textView.tintColor = UIColor(hex: palette.caret)
        textView.keyboardAppearance = palette.isDark ? .dark : .light
        statusBar.backgroundColor = UIColor(hex: palette.statusBar)
        statusLabel.textColor = UIColor(hex: palette.gutterForeground)
        owlSprite.onDark = palette.isDark
        let font = AppSettings.font(for: document.language.language, traits: traitCollection)
        if textView.font != font {
            textView.font = font
            textView.typingAttributes[.font] = font
        }
        textView.typingAttributes[.foregroundColor] = UIColor(hex: palette.foreground)
        applyTabStops()
        applyWrap()
        applyProseChecking()
        invisiblesOverlay.refresh()
        colorizer?.setPalette(palette)
        scheduleWritingUpdate()
        scheduleEditorHighlights()
        refreshPreview()
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        switch command.action {
        case #selector(togglePreviewJavaScript): command.state = preview?.allowJavaScript == true ? .on : .off
        case #selector(togglePreviewNetwork): command.state = preview?.allowNetwork == true ? .on : .off
        case #selector(toggleTypewriter): command.state = writing.typewriter ? .on : .off
        case #selector(toggleWritingFocus): command.state = writing.focus ? .on : .off
        case #selector(toggleInvisibles): command.state = AppSettings.showInvisibles ? .on : .off
        case #selector(toggleCheckSpelling): command.state = AppSettings.checkSpellingWhileTyping ? .on : .off
        case #selector(toggleCheckGrammar): command.state = AppSettings.checkGrammarInProse ? .on : .off
        case #selector(focusParagraph): command.state = AppSettings.focusUnit == .paragraph ? .on : .off
        case #selector(focusSentence): command.state = AppSettings.focusUnit == .sentence ? .on : .off
        case #selector(indentUsingSpaces(_:)), #selector(indentUsingTabs(_:)), #selector(tabWidthMenu(_:)):
            validateIndentationCommand(command)
        case #selector(toggleBookmarkMenu(_:)): command.title = bookmarkLineTitle
        default: break
        }
    }

    func editorVisibleRange() -> NSRange? {
        guard let layout = textView.textLayoutManager, let manager = layout.textContentManager else { return nil }
        if let visible = SyntaxColorizer.visibleRange(textView), visible.length > 0 { return visible }
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let start = manager.offset(from: layout.documentRange.location, to: viewport.location)
        let length = manager.offset(from: viewport.location, to: viewport.endLocation)
        return NSRange(location: start, length: length)
    }

    @objc private func highlightContrastChanged() {
        highlightKey = nil
        focusCache = nil
        scheduleWritingUpdate(center: false)
        scheduleEditorHighlights(selectionChanged: false)
    }

    func clearEditorHighlights() {
        if let layout = textView.textLayoutManager {
            for paint in highlightPainted {
                layout.removeRenderingAttribute(.backgroundColor, for: paint.textRange)
            }
        }
        highlightPainted = []
        highlightKey = nil
        highlightBracketKey = nil
        highlightBrackets = []
        highlightOccurrenceRanges = []
        highlightMarkRanges = []
    }

    private func scheduleEditorHighlights(selectionChanged: Bool = true) {
        highlightTimer?.invalidate()
        if selectionChanged { refreshEditorHighlights(includeOccurrences: false) }
        let timer = Timer(timeInterval: 0.12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshEditorHighlights() }
        }
        RunLoop.main.add(timer, forMode: .common)
        highlightTimer = timer
    }

    /// Mark counts are kept up to date while typing only up to this size
    /// (UTF-16 units, the Mac's `markRecountLimit`); a bigger document is
    /// counted when Mark All runs.
    static let markRecountLimit = 2_000_000

    /// The window the theme overrode, so dismissing the editor can put the
    /// document browser back on the phone's appearance. `view.window` is
    /// already nil by the time the editor has disappeared.
    private weak var themedWindow: UIWindow?

    /// Whether the theme may set the window's (and its scene's) interface
    /// style: only while the editor covers the document browser, from the
    /// end of the open animation to the start of the close. That style
    /// reaches the browser too. Set as the editor started sliding in, a
    /// dark theme turned the browser dark under it while the phone was
    /// light (a light theme turned it light in dark mode); put back only
    /// once the close animation had ended, the browser came back dark and
    /// then snapped to light. The editor and its bar keep the theme
    /// throughout from the navigation controller's own style.
    private(set) var themesWindow = false

    /// Set once the editor has asked to be taken away (`dismissEditor`):
    /// it never covers the browser again.
    var dismissRequested = false

    /// The editor is on its way out: closed, asked to be dismissed, or in a
    /// dismissal (its own or its navigation controller's). The window stays
    /// on the phone's appearance from here on.
    private var isLeaving: Bool {
        closing || dismissRequested || isBeingDismissed || navigationController?.isBeingDismissed == true
    }

    /// Title and bar tint follow the theme. A fixed theme also sets this
    /// window's interface style while the editor covers the browser;
    /// System leaves it unspecified so it tracks the phone, and never
    /// replaces the accent tint. See `EditorBarStyle`.
    func applyBarStyle() {
        let style = EditorBarStyle.interfaceStyle(theme: AppSettings.theme, isDark: palette.isDark)
        let window = themesWindow ? view.window : nil
        if let window { themedWindow = window }
        EditorBarStyle.apply(navigationController: navigationController,
                             item: navigationItem,
                             window: window,
                             foreground: UIColor(hex: palette.foreground),
                             interfaceStyle: style)
    }

    /// The browser is about to show again: its window and scene go back to
    /// the phone's appearance now, before the close animation uncovers it,
    /// and nothing during the animation (a document state change, a trait
    /// change) sets them again.
    func handWindowBackToPhone() {
        themesWindow = false
        EditorBarStyle.restore(window: themedWindow)
        themedWindow = nil
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        applyBarStyle()
        view.setNeedsLayout()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if owlInRail { setOwlFrame(owlFrame, inRail: false) }
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            handWindowBackToPhone()
        }
    }

    override func willMove(toParent parent: UIViewController?) {
        if parent == nil {
            if owlInRail { setOwlFrame(owlFrame, inRail: false) }
            // Leaving for good: Fix Typos… goes with the editor.
            spellStep?.close(restoringFocus: false)
        }
        super.willMove(toParent: parent)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        wikiCompletion?.hide()
        highlightTimer?.invalidate()
        highlightTimer = nil
        clearEditorHighlights()
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            // Dismissed, not just covered (Settings over it keeps the card).
            spellStep?.close(restoringFocus: false)
            // Already done as the close began; again in case a dismissal
            // skipped viewWillDisappear.
            handWindowBackToPhone()
        }
    }

    private func applyWrap() {
        preserveTextViewportDuringLayout {
            applyWrapWithoutMovingTextViewport()
        }
        view.setNeedsLayout()
    }

    private func applyWrapWithoutMovingTextViewport() {
        let c = textView.textContainer
        if wrapsLines {
            if !c.widthTracksTextView {
                c.size = CGSize(width: max(0, textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right),
                                height: CGFloat.greatestFiniteMagnitude)
                textView.setContentOffset(CGPoint(x: -textView.adjustedContentInset.left, y: textView.contentOffset.y), animated: false)
            }
            c.widthTracksTextView = true
            textView.showsHorizontalScrollIndicator = false
            textView.alwaysBounceHorizontal = false
            textView.minimumContentWidth = 0
            unwrappedLayoutFont = nil
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        } else {
            // One layout measures the whole of a long line, so only what
            // changes it (wrap turned off, another font or width) lays out,
            // and at the final width rather than an endless one first.
            let relayout = c.widthTracksTextView || unwrappedLayoutFont != textView.font
            c.widthTracksTextView = false
            unwrappedLayoutFont = textView.font
            textView.showsHorizontalScrollIndicator = true
            textView.alwaysBounceHorizontal = true
            layoutTextInsets()
            let passes = unwrappedLayoutPasses
            updateUnwrappedContentSize()
            if relayout, textView.bounds.width > 0, unwrappedLayoutPasses == passes { layoutUnwrappedViewport() }
        }
        if showLineNumbers { layoutGutter() } else { layoutTextInsets() }
        updateUnwrappedContentSize()
    }

    /// Looks at the whole text again; true if the lines of this document now wrap, or stop wrapping, because of it.
    @discardableResult
    func updateLongLineWrap() -> Bool {
        let wraps = LargeDocument.needsChunks(lineIndex)
        guard wraps != longLineWraps else { return false }
        longLineWraps = wraps
        saidLongLineWraps = false
        guard !AppSettings.wrap else { return false }
        applyWrap()
        return true
    }

    /// Why the lines wrap although Wrap Lines is off.
    private func sayLongLineWraps() {
        guard longLineWraps, !AppSettings.wrap else { return }
        saidLongLineWraps = true
        toast(String(localized: "A line here is over 20,000 characters, so lines wrap to keep typing fast."))
    }

    private func layoutUnwrappedViewport() {
        unwrappedLayoutPasses += 1
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    /// TextKit 2 keeps a UITextView's contentSize.width at the viewport even
    /// when unwrapped fragments are much wider. Grow the scroller from the
    /// laid-out text and from a font estimate of the longest line.
    private func updateUnwrappedContentSize() {
        // Before the view has a size there is nothing to fit, and UITextView
        // sets the container's width again when it gets one.
        guard !wrapsLines, textView.bounds.width > 0 else { return }
        preserveTextViewportDuringLayout {
            updateUnwrappedContentSizeWithoutViewportChange()
        }
    }

    private func updateUnwrappedContentSizeWithoutViewportChange() {
        let insets = textView.textContainerInset
        var width = textView.bounds.width
        if let used = textView.textLayoutManager?.usageBoundsForTextContainer, used.width.isFinite {
            width = max(width, ceil(used.maxX + insets.left + insets.right))
        }
        let font = textView.font ?? AppSettings.font(for: document.language.language, traits: traitCollection)
        let zeroWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        let alphabetWidth = ("abcdefghijklmnopqrstuvwxyz" as NSString).size(withAttributes: [.font: font]).width
        let fixedPitch = font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
        let charWidth = max(CGFloat(ProseFont.characterWidth(
            fixedPitch: fixedPitch,
            zeroWidth: Double(zeroWidth),
            lowercaseAlphabetWidth: Double(alphabetWidth)
        )), 1)
        // longestLine includes the newline; a little slack covers tabs.
        width = max(width, ceil(CGFloat(max(0, lineIndex.longestLine)) * charWidth + insets.left + insets.right + 8))
        // A new width measures the whole line again, which a long one makes
        // slow, so there it grows and shrinks in steps, not with each key.
        if lineIndex.longestLine > 5_000 {
            let step = ceil(1_000 * charWidth)
            let current = textView.textContainer.size.width + insets.left + insets.right
            width = current >= width && current <= width + 2 * step ? current : ceil(width / step) * step
        }
        textView.minimumContentWidth = width
        // UITextView/TextKit 2 replaces an infinite container width with the
        // viewport width, which wraps the line again. Pin a finite width.
        let containerWidth = max(textView.bounds.width - insets.left - insets.right, width - insets.left - insets.right)
        let c = textView.textContainer
        if abs(c.size.width - containerWidth) > 1 {
            c.size = CGSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
            layoutUnwrappedViewport()
        }
        if textView.contentSize.width + 0.5 < width {
            textView.contentSize = CGSize(width: width, height: textView.contentSize.height)
        }
    }

    private func preserveTextViewportDuringLayout(_ update: () -> Void) {
        let offsetY = textView.contentOffset.y
        update()
        let inset = textView.adjustedContentInset
        let minY = -inset.top
        let maxY = max(minY, textView.contentSize.height + inset.bottom - textView.bounds.height)
        let y = min(max(offsetY, minY), maxY)
        guard abs(textView.contentOffset.y - y) > 0.5 else { return }
        textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: y), animated: false)
    }

    // MARK: Owl

    func scheduleOwl() {
        // A large document (the toast says the owl is paused for speed): no automatic rules or AI, as on the Mac
        // (OwlHub.owlIdleForSpeed). Check with Cedric still works.
        if writingLargeReason != nil { owl.pauseForLargeDocument(); return }
        owl.schedule { [weak self] in self?.owlSnapshot() ?? EditorOwl.Snapshot(text: "", visible: NSRange(), selection: NSRange(),
                                                                                   fileName: nil, language: .plain, generation: 0,
                                                                                   facts: OwlDocumentFacts()) }
    }

    func owlSnapshot() -> EditorOwl.Snapshot {
        let text = (textView.textStorage.string as NSString).copy() as! NSString
        return EditorOwl.Snapshot(text: text, visible: SyntaxColorizer.visibleRange(textView) ?? NSRange(location: 0, length: text.length),
                                  selection: textView.selectedRange, fileName: document.displayName,
                                  language: document.language.language, generation: generation,
                                  facts: OwlDocumentFacts(isWholeDocument: text.length <= OwlContextWindow.byteCap,
                                                          unsavedSince: document.firstUnsavedEdit, lineEnding: document.lineEnding,
                                                          mixedLineEndings: document.mixedLineEndings,
                                                          languageIsManual: document.language.isManual,
                                                          styleTips: AppSettings.owlStyleTips,
                                                          styleCheck: AppSettings.styleCheckSettings),
                                  autoReviewCapped: autoReviewCapped)
    }

    /// The document's size when it is over the auto-review cap (100 KB or
    /// 2,000 lines, as on the Mac), else nil. Cheap for most documents: the
    /// UTF-8 count is only made when the UTF-16 length can't settle it.
    /// The exact UTF-8 count is made only here, for the confirmation
    /// dialog; scheduling uses `autoReviewCapped`.
    var autoReviewCapSize: AutoReviewCap.Size? {
        let ns = textView.textStorage.string as NSString
        let lines = autoReviewLines(ns)
        let utf8 = { ns.lengthOfBytes(using: String.Encoding.utf8.rawValue) }
        guard AutoReviewCap.reason(utf16Length: ns.length, lines: lines, utf8Bytes: utf8) != nil else { return nil }
        return AutoReviewCap.Size(utf8Bytes: utf8(), lines: lines)
    }

    /// Over the auto-review cap, by the cheap verdict (UTF-16 length and
    /// lines; UTF-8 counted only when those can't settle it): what the
    /// quiet review path schedules by, after every edit pause.
    var autoReviewCapped: Bool {
        let ns = textView.textStorage.string as NSString
        return AutoReviewCap.reason(utf16Length: ns.length, lines: autoReviewLines(ns),
                                    utf8Bytes: { ns.lengthOfBytes(using: String.Encoding.utf8.rawValue) }) != nil
    }

    private func autoReviewLines(_ ns: NSString) -> Int {
        lineIndex.length == ns.length ? AutoReviewCap.lineCount(lineIndex) : AutoReviewCap.lineCount(ns)
    }

    /// Asking about a capped file was confirmed once (Ask Cedric or Check
    /// with Cedric): not asked again for this document.
    private(set) var autoReviewAskConfirmed = false

    /// The hints he may show: the offline ones only with the setting on;
    /// ones asked for (Check with Cedric) always.
    private var shownHints: [EditorOwl.Shown] {
        owl.hints.filter { AppSettings.owlHints || $0.hint.source != "rules" }
    }

    /// The hints changed: his badge and pose; the bubble if it is open
    /// (rules hints wait for a tap; a check you asked for opens it).
    private func showHint() {
        // A check you asked for opens his bubble, once per hint.
        if let v = owl.visible, v.hint.source != "rules", v.hint.id != autoOpenedHint {
            autoOpenedHint = v.hint.id
            // Nobody asked for an automatic check's: over an open Ask Cedric it waits behind his badge, as on
            // the Mac (astra-767).
            if !(owl.aiTaskIsAutomatic && askIsOpen) { bubbleOpen = true }
        }
        updateOwlBadge()
        guard bubbleOpen, let shown = owl.visible, AppSettings.owlHints || shown.hint.source != "rules" else {
            bubbleOpen = false
            announcedHint = nil
            updateOwlBadge()
            guard !hintBar.isHidden else { return }
            UIView.animate(withDuration: 0.2) { self.hintBar.alpha = 0 } completion: { _ in
                if !self.bubbleOpen { self.hintBar.isHidden = true }
            }
            return
        }
        var fixTitle: String?
        var ignoreTitle: String?
        if shown.hint.replacement != nil, shown.hint.range != nil { fixTitle = String(localized: "Fix it") }
        if StyleCheck.isStyleHint(shown.hint.id) {
            ignoreTitle = String(localized: "Ignore")
            if shown.hint.replacement == nil { fixTitle = String(localized: "Show Me") }
        }
        if let l = RulesHintProvider.guessedLanguage(shown.hint) { fixTitle = String(localized: "Use \(l.displayName)") }
        if shown.hint.id == RulesHintProvider.saveCopyID { fixTitle = String(localized: "Save") }
        hintBar.show(shown.hint, fixTitle: fixTitle, ignoreTitle: ignoreTitle, more: shownHints.count > 1)
        owl.markShown(shown)
        if hintBar.isHidden {
            hintBar.alpha = 0
            hintBar.isHidden = false
        }
        view.setNeedsLayout()
        view.layoutIfNeeded()
        UIView.animate(withDuration: 0.2) { self.hintBar.alpha = 1 }
        // VoiceOver hears it, once, as on the Mac: the bubble takes no focus (astra-865).
        if announcedHint != shown.hint.id {
            announcedHint = shown.hint.id
            announceAccessibility(shown.hint.spoken)
        }
    }

    /// Tap on the owl with a hint waiting: his bubble shows it.
    func openHint() {
        guard owl.visible != nil, !focusOn else { return }
        bubbleOpen = true
        showHint()
    }

    func closeHint() {
        bubbleOpen = false
        showHint()
    }

    // MARK: The owl in the corner

    private var owlInRail = false

    /// Owl coordinates everywhere else in this controller are in `view`.
    private var owlFrame: CGRect {
        owlSprite.superview?.convert(owlSprite.frame, to: view) ?? owlSprite.frame
    }

    func setOwlFrame(_ frame: CGRect, inRail: Bool) {
        let parent = inRail ? (navigationController?.view ?? view!) : view!
        if owlSprite.superview !== parent {
            let old = owlFrame
            parent.addSubview(owlSprite)
            owlSprite.frame = view.convert(old, to: parent)
        }
        if inRail { parent.bringSubviewToFront(owlSprite) }
        owlInRail = inRail
        owlSprite.frame = view.convert(frame, to: parent)
    }

    var owlPlacement: OwlPlacement {
        get {
            guard let d = AppSettings.defaults.data(forKey: AppSettings.Key.owlPlacement),
                  let p = try? JSONDecoder().decode(OwlPlacement.self, from: d) else { return .default }
            return p
        }
        set { AppSettings.defaults.set(try? JSONEncoder().encode(newValue), forKey: AppSettings.Key.owlPlacement) }
    }

    private func setUpOwlSprite() {
        owlSprite.onTap = { [weak self] in
            guard let self else { return }
            if self.bubbleOpen { self.closeHint() }
            else if self.owl.visible != nil, !self.shownHints.isEmpty { self.openHint() }
            else { self.askCedric() }
        }
        owlSprite.onDoubleTap = { [weak self] in self?.moveOwl(to: .default) }
        owlSprite.onDragBegan = { [weak self] in self?.closeHint() }
        owlSprite.dragArea = { [weak self] in
            guard let self, let parent = self.owlSprite.superview else { return .zero }
            return self.view.convert(self.owlArea(), to: parent)
        }
        owlSprite.onDragEnded = { [weak self] frame in
            guard let self, let parent = self.owlSprite.superview else { return }
            let inView = parent.convert(frame, to: self.view)
            self.moveOwl(to: OwlPlacement.snapped(frameYDown: inView, in: self.owlArea()), fromDrag: true)
        }
        owlSprite.menuProvider = { [weak self] in self?.owlMenu() ?? UIMenu(children: []) }
        owlSprite.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "Ask Cedric")) { [weak self] _ in self?.askCedric(); return true },
            UIAccessibilityCustomAction(name: String(localized: "Reset Position")) { [weak self] _ in self?.moveOwl(to: .default); return true },
        ]
    }

    /// His long-press menu (the Mac's popover).
    private func owlMenu() -> UIMenu {
        let ask = UIAction(title: String(localized: "Ask Cedric"), image: UIImage(systemName: "bubble.left.and.text.bubble.right")) { [weak self] _ in
            self?.askCedric()
        }
        let check = UIAction(title: String(localized: "Check with Cedric"), image: UIImage(systemName: "sparkles")) { [weak self] _ in
            self?.checkWithCedric()
        }
        let hints = UIAction(title: String(localized: "Offline Hints"), image: UIImage(systemName: "lightbulb"),
                             state: AppSettings.owlHints ? .on : .off) { _ in AppSettings.owlHints.toggle() }
        let reset = UIAction(title: String(localized: "Reset Position"), image: UIImage(systemName: "arrow.down.right.square")) { [weak self] _ in
            self?.moveOwl(to: .default)
        }
        let top: [UIMenuElement] = [ask, check] + (checkScriptAction().map { [$0] } ?? [])
        let recent: [UIMenuElement] = recentHintsMenu().map { [$0] } ?? []
        return UIMenu(children: top + recent + [UIMenu(options: .displayInline, children: [hints, reset])])
    }

    /// Recent Hints: the last hints his bubble showed, to see again (the
    /// Mac's popover list, 0.5.3). Nil when there are none.
    func recentHintsMenu() -> UIMenu? {
        guard !owl.recent.isEmpty else { return nil }
        let items = owl.recent.map { entry in
            UIAction(title: entry.hint.title) { [weak self] _ in self?.showRecentHint(entry) }
        }
        let m = UIMenu(title: String(localized: "Recent Hints"), image: UIImage(systemName: "clock"), children: items)
        m.accessibilityIdentifier = "owl.recentHints"
        return m
    }

    func showRecentHint(_ entry: OwlCoordinator.Shown) {
        let text = (textView.textStorage.string as NSString).copy() as! NSString
        let stale = owl.showAgain(entry, text: text, generation: generation)
        bubbleOpen = true
        showHint()
        if stale { toast(String(localized: "The text this hint was about has changed.")) }
    }

    /// "Check Script for Risks…", only for a script (the overflow menu and the owl's).
    func checkScriptAction() -> UIAction? {
        guard canCheckScript else { return nil }
        let action = UIAction(title: String(localized: "Check Script for Risks…"), image: UIImage(systemName: "exclamationmark.shield")) { [weak self] _ in
            self?.checkScriptForRisks()
        }
        action.accessibilityIdentifier = "editor.checkScript"
        return action
    }

    /// Where he may sit: the text pane (inside the safe area, above the
    /// status line, which rides on the keyboard), a little in from its edges.
    func owlArea() -> CGRect {
        var area = view.safeAreaLayoutGuide.layoutFrame
        area.size.height = max(0, statusBar.frame.minY - area.minY)
        if !textView.isHidden { area = area.intersection(textView.frame.offsetBy(dx: split.frame.minX, dy: split.frame.minY)) }
        // Never over Ask Cedric's panel (he sat on its Send button).
        area = EditorPanes.owlArea(textPane: area, chat: askPanel?.view.frame)
        // Before the first real layout the area can be empty: insetting an
        // empty rect gives CGRect.null (infinite origin), and a frame from
        // that crashes CALayer (seen on the iPhone Duo simulator).
        guard !area.isNull, !area.isInfinite, area.width > 8, area.height > 8 else { return .zero }
        return area.insetBy(dx: 4, dy: 4)
    }

    /// Only the default placement follows the rail; a dragged position stays
    /// in the pane. UIKit exposes the rail's safe inset, not its controls.
    private func railOwlFrame() -> CGRect? {
        guard !traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
              let nav = navigationController, nav.topViewController === self,
              let window = view.window, !nav.isNavigationBarHidden else { return nil }
        let bar = nav.navigationBar
        let screen = window.convert(window.bounds, to: view)
        let safe = window.convert(window.bounds.inset(by: window.safeAreaInsets), to: view)
        let barFrame = bar.convert(bar.bounds, to: view)
        let statusTop = statusBar.convert(statusBar.bounds, to: view).minY
        let statusBarShown = window.windowScene?.statusBarManager?.isStatusBarHidden != true
        let size = CGSize(width: OwlSprite.size, height: OwlSprite.size)
        return OwlPlacement.RailOwlSlot.frame(screen: screen, safe: safe, navigationBar: barFrame,
                                              statusTop: statusTop, statusBarShown: statusBarShown, size: size)
    }

    private func layoutOwl() {
        // The panes' own frames first: the split lays out its panes after
        // this view, so a panel just opened still had the old text width
        // and he stayed where he was, on the panel.
        split.layoutIfNeeded()
        let railSlot = owlPlacement == .default
            && !AppSettings.defaults.bool(forKey: AppSettings.Key.owlManualPlacement)
            ? railOwlFrame() : nil
        if !owlSprite.isDragging, let railSlot {
            setOwlFrame(railSlot, inRail: true)
        } else if !owlSprite.isDragging, owlInRail {
            setOwlFrame(owlFrame, inRail: false)
        }
        let area = owlArea()
        guard area.width >= OwlSprite.size, area.height >= OwlSprite.size else {
            if askPanel != nil { owlSprite.isHidden = true }
            keepGridClearOfOwl()
            return
        }
        let size = CGSize(width: OwlSprite.size, height: OwlSprite.size)
        if !owlSprite.isDragging, railSlot == nil {
            let f = owlPlacement.frameYDown(in: area, size: size)
            setOwlFrame(OwlPlacement.avoidingFolds(f, folds: folds(), in: area), inRail: false)
        }
        applyOwlHidden()
        keepGridClearOfOwl()
        layoutBubble(area: area)
        fadeOwlNearCaret()
    }

    /// Room under a CSV grid's last rows, so they scroll clear of him when he sits over its lower half.
    private func keepGridClearOfOwl() {
        guard let grid = preview?.csv, let gridView = grid.viewIfLoaded, gridView.isDescendant(of: view) else { return }
        let area = gridView.convert(gridView.bounds, to: view)
        let covers = previewOn && !owlSprite.isHidden && owlFrame.intersects(area) && owlFrame.midY > area.midY
        grid.bottomClearance = covers ? area.maxY - owlFrame.minY : 0
    }

    private func layoutBubble(area: CGRect) {
        guard bubbleOpen, !hintBar.isHidden else { return }
        // On his side of the fold.
        let o = owlFrame
        let fold = FoldLayout.crossingFolds(folds(), content: area).first
        let lane = FoldLayout.lane(in: area, folds: folds(), trailing: fold.map { o.midX > $0.midX } ?? true)
        guard lane.width > 60, lane.height > 40 else { return }
        let size = hintBar.fit(width: lane.width - 8, maxHeight: lane.height * 0.45)
        let b = OwlPlacement.bubbleYDown(owl: o, size: size, in: lane, avoid: hintedRect())
        hintBar.tailOnTop = b.tailOnTop
        hintBar.tailAtLeft = b.tailAtLeft
        hintBar.frame = b.frame
    }

    /// The lines the shown hint is about, across the view (nil if none or off screen).
    private func hintedRect() -> CGRect? {
        guard let v = owl.visible, let r = v.hint.range,
              let start = textView.position(from: textView.beginningOfDocument, offset: r.location + v.offset),
              let end = textView.position(from: start, offset: r.length),
              let range = textView.textRange(from: start, to: end) else { return nil }
        let rect = textView.firstRect(for: range)
        guard !rect.isNull, !rect.isInfinite else { return nil }
        let inView = textView.convert(rect, to: view)
        return CGRect(x: view.bounds.minX, y: inView.minY, width: view.bounds.width, height: max(inView.height, 12))
    }

    /// Saves where he goes and slides him there (0.16 s, as on the Mac).
    func moveOwl(to place: OwlPlacement, fromDrag: Bool = false) {
        owlPlacement = place
        AppSettings.defaults.set(fromDrag, forKey: AppSettings.Key.owlManualPlacement)
        let area = owlArea()
        guard area.width >= OwlSprite.size, area.height >= OwlSprite.size else { return }
        let slot = place == .default && !fromDrag ? railOwlFrame() : nil
        let f = slot ?? OwlPlacement.avoidingFolds(place.frameYDown(in: area, size: owlSprite.bounds.size), folds: folds(), in: area)
        let old = owlFrame
        setOwlFrame(old, inRail: slot != nil)
        if UIAccessibility.isReduceMotionEnabled {
            setOwlFrame(f, inRail: slot != nil)
        } else {
            UIView.animate(withDuration: 0.16) { self.setOwlFrame(f, inRail: slot != nil) }
        }
        keepGridClearOfOwl()
        layoutBubble(area: area)
        fadeOwlNearCaret()
    }

    /// He fades while the caret is near him (so he never sits on what you type).
    private func fadeOwlNearCaret() {
        if owlInRail { owlSprite.setFaded(false); return }
        guard !textView.isHidden, let sel = textView.selectedTextRange else { owlSprite.setFaded(false); return }
        let caret = textView.convert(SyntaxColorizer.longLineCaret(at: sel.end, in: textView) ?? textView.caretRect(for: sel.end), to: view)
        owlSprite.setFaded(caret.insetBy(dx: -28, dy: -18).intersects(owlFrame))
    }

    private var owlBadgeHidden = false

    /// Hidden by his badge state, in Focus Preview, or if he'd touch the chat.
    private func applyOwlHidden() {
        let hide = owlBadgeHidden || EditorPanes.owlHidden(layout: paneLayout, owlFrame: owlFrame, chat: askPanel?.view.frame)
        if owlSprite.isHidden != hide { owlSprite.isHidden = hide }
    }

    func updateOwlBadge() {
        let count = shownHints.count
        let large = LargeDocument.reason(for: lineIndex) != nil
        let state = OwlBadge.make(hints: count, previous: lastHintCount, bubbleOpen: bubbleOpen,
                                  hintsOn: AppSettings.owlHints || count > 0, largeDocument: large,
                                  reduceMotion: UIAccessibility.isReduceMotionEnabled)
        lastHintCount = count
        owlBadgeHidden = state.hidden
        applyOwlHidden()
        owlSprite.apply(state)
        owlSprite.pose = count > 0 || bubbleOpen ? .talking : .idle
    }

    static let hintFixActionName = String(localized: "Cedric’s Fix")

    func applyFix() {
        guard let shown = owl.visible else { return }
        if let l = RulesHintProvider.guessedLanguage(shown.hint) {
            setLanguage(l)
            owl.dismissCurrent()
            return
        }
        if shown.hint.id == RulesHintProvider.saveCopyID {
            saveDocument()
            owl.dismissCurrent()
            return
        }
        if shown.hint.replacement == nil, StyleCheck.isStyleHint(shown.hint.id) {
            showHintRange(shown)
            return
        }
        guard editableOrSay() else { return }
        // Replacing text under a composition would break or drop it.
        guard textView.markedTextRange == nil else {
            toast(String(localized: "Finish the word you’re typing first."))
            return
        }
        guard let fix = owl.fix(in: textView.textStorage.string as NSString),
              fix.range.location >= 0, NSMaxRange(fix.range) <= textView.textStorage.length else {
            toast(String(localized: "The text changed since Cedric looked. Try again in a moment."))
            owl.dismissCurrent()
            return
        }
        // Through applyTextEdit (one undo step), not UITextInput's replace: that goes through
        // shouldChangeTextIn like typing, and a fix of one quote character was auto-wrapped (astra-776).
        let caret = textView.selectedRange
        let newLength = (fix.replacement as NSString).length
        let end = NSMaxRange(fix.range)
        let moved: Int = caret.location >= end ? caret.location + newLength - fix.range.length
            : (caret.location > fix.range.location ? fix.range.location + newLength : caret.location)
        applyFix(TextEdit(range: fix.range, replacement: fix.replacement,
                          selection: NSRange(location: moved, length: caret.location >= end || caret.location <= fix.range.location ? caret.length : 0)),
                 actionName: Self.hintFixActionName)
        bubbleOpen = false
        owl.dismissCurrent()
    }

    /// Selects the phrase Style Check pointed at (a cliché has no fix).
    private func showHintRange(_ shown: EditorOwl.Shown) {
        guard let abs = EditorOwl.range(of: shown, in: textView.textStorage.string as NSString) else {
            toast(String(localized: "The text changed since Cedric looked. Try again in a moment."))
            owl.dismissCurrent()
            return
        }
        textView.selectedRange = abs
        jumpShowsLineNumbers = true
        layoutGutter()
        revealRange(abs)
    }

    /// "Ignore this word": the phrase joins Style Check's exceptions.
    private func ignoreStylePhrase() {
        guard let id = owl.visible?.hint.id, let phrase = StyleCheck.phrase(fromHintID: id) else { return }
        if !AppSettings.styleCheckExceptions.contains(phrase) {
            AppSettings.styleCheckExceptions.append(phrase)
        }
        bubbleOpen = false
        owl.dismissCurrent()
    }

    @objc func checkWithCedric() {
        // Over the auto-review cap: asked for, so it runs once confirmed.
        if !autoReviewAskConfirmed, let size = autoReviewCapSize {
            let text = AutoReviewCap.confirmation(fileName: document.displayName, size: size)
            let alert = UIAlertController(title: text.title, message: text.message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String(localized: "Check with Cedric"), style: .default) { [weak self] _ in
                self?.autoReviewAskConfirmed = true
                self?.checkWithCedric()
            })
            alert.preferredAction = alert.actions.first
            present(alert, animated: true)
            return
        }
        owl.askAI { [weak self] in self?.owlSnapshot() }
    }

    // MARK: Ask Cedric

    /// Check Script for Risks…: shell, PowerShell, batch, .reg, Python, Ruby.
    var canCheckScript: Bool { ScriptSafety.isScript(document.language.language) }

    /// Opens Ask Cedric and starts the check: the offline scan (the script
    /// is never run, nothing is sent for it), then the model's review when
    /// an engine is ready.
    @objc func checkScriptForRisks() {
        guard canCheckScript else { return }
        if askPanel == nil && askSheet == nil { askCedric() }
        askModel?.checkScriptSafety()
    }

    private static let inlineToolGate = OwlToolGate.bundled()

    func inlineAssistStates(selection: NSRange) -> (explain: Bool, rewrite: Bool) {
        let length = textView.textStorage.length
        let hasSelection = selection.location != NSNotFound && selection.length > 0
            && selection.location <= length && selection.length <= length - selection.location
        guard hasSelection else { return (false, false) }
        let large = LargeDocument.reason(for: lineIndex) != nil
        let settings = AskCedricModel.chatSettings()
        let enabled = !large && askModel?.running != true
        let allowsTools = settings.flatMap { OwlChatEngines.configuredScoreKey(settings: $0) }
            .map { Self.inlineToolGate.allowsTools($0) } ?? false
        let readOnly = OwlEditAccess.readOnly(editable: editGate.isEditable, following: false, largeDocument: large, extrasPaused: false)
        return (OwlInlineAssist.canExplain(askEnabled: enabled, engineReady: settings != nil, hasSelection: hasSelection),
                OwlInlineAssist.canRewrite(askEnabled: enabled && !readOnly, engineReady: settings != nil,
                                           hasSelection: hasSelection, allowsTools: allowsTools))
    }

    func canInlineAssist(_ action: OwlQuickAction, selection: NSRange) -> Bool {
        let states = inlineAssistStates(selection: selection)
        return action == .rewrite ? states.rewrite : states.explain
    }

    @objc func explainSelection() { inlineAssist(.explain, selection: textView.selectedRange) }
    @objc func rewriteSelection() { inlineAssist(.rewrite, selection: textView.selectedRange) }

    private func inlineAssist(_ action: OwlQuickAction, selection: NSRange) {
        guard selection == textView.selectedRange, canInlineAssist(action, selection: selection) else { return }
        if askPanel == nil && askSheet == nil { askCedric() }
        let title = action == .explain ? String(localized: "Explain Selection") : String(localized: "Rewrite Selection")
        askModel?.ask(title, action: action, inlineSelection: selection)
    }

    /// Opens Ask Cedric, or does nothing when it is already open (panel,
    /// or a sheet not on its way out): a second ⇧⌘A, ••• › Ask Cedric or
    /// owl tap kept nothing of the first. It replaced `askModel` and
    /// `askSheet` (on iPhone the new sheet was then refused, leaving the
    /// shown sheet's conversation unreachable from the editor).
    @objc func askCedric() {
        // Ask is about the text: Focus Preview ends.
        if focusOn { exitFocusPreview() }
        if askIsOpen { return }
        // A conversation whose sheet went away without Done must not keep running unseen.
        askModel?.stop()
        let model = AskCedricModel(fileName: document.displayName, language: document.language.language)
        model.apply = { [weak self] proposal in self?.apply(proposal) ?? .refused }
        model.documentNow = { [weak self] in self?.currentDocument() ?? AskCedricModel.DocumentNow(text: "", generation: 0, readOnly: true, large: false, lines: LineIndex()) }
        model.makeSnapshot = { [weak self] in self?.askSnapshot() ?? OwlDocumentSnapshot(text: "", generation: 0) }
        model.refreshScope()
        model.askIsVisible = { [weak self] in self?.askPanel != nil || self?.askSheet != nil }
        // On top of Ask Cedric (sheet or panel), which stays open.
        model.openSettings = { [weak self] in self?.showSettings() }
        model.autoReviewCapped = { [weak self] in
            guard let self, !self.autoReviewAskConfirmed else { return nil }
            return self.autoReviewCapSize
        }
        model.onCapConfirmed = { [weak self] in self?.autoReviewAskConfirmed = true }
        model.routeSpelling = { [weak self] in self?.routeSpellingRequest(selectionOnly: $0) ?? .notChecked }
        #if DEBUG
        GateAI.pinIfAsked(model)
        #endif
        askModel = model
        // An iPad at regular width docks Cedric beside the text. A phone
        // always gets the sheet, including landscape, where the width is
        // regular but a side panel is too narrow to read. An iPad panel can
        // still be popped out into that sheet.
        closeHint()
        if askUsesPanel {
            openAskPanel(model)
            return
        }
        presentAskSheet(model)
    }

    /// "Fix the typos" in Ask Cedric opens Fix Typos (offline), as on the
    /// Mac. The step-through works on the text: a sheet over it goes first.
    private func routeSpellingRequest(selectionOnly: Bool) -> AskCedricModel.SpellingRoute {
        guard spellingChecksThisDocument else { return .notChecked }
        if let sheet = askSheet, !sheet.isBeingDismissed {
            sheet.dismiss(animated: true) { [weak self] in self?.startFixTypos(selectionOnly: selectionOnly) }
        } else {
            startFixTypos(selectionOnly: selectionOnly)
        }
        return .opened
    }

    /// Ask Cedric is up: the panel, or a sheet not on its way out.
    var askIsOpen: Bool {
        askPanel != nil || (askSheet.map { !$0.isBeingDismissed } ?? false)
    }

    /// The device this is; tests stand in for an iPad.
    var askDevice = UIDevice.current.userInterfaceIdiom

    /// Side panel only on an iPad that has room. A phone, and an iPad in a
    /// narrow split, use the sheet.
    private var askUsesPanel: Bool {
        askDevice == .pad && traitCollection.horizontalSizeClass == .regular
    }

    /// The sheet and the side panel share the jump-to-line hook.
    private func askRoot(_ model: AskCedricModel) -> AskCedricView {
        var root = AskCedricView(model: model)
        root.onJumpToLine = { [weak self] line in self?.revealLine(line) }
        root.onLineChanged = { [weak self] line in
            guard let self else { return }
            if let sheet = self.askSheet?.sheetPresentationController, sheet.selectedDetentIdentifier == .large {
                sheet.animateChanges { sheet.selectedDetentIdentifier = .medium }
            }
            self.toast(String(localized: "Line \(line) has changed since Cedric read it."))
        }
        return root
    }

    private func presentAskSheet(_ model: AskCedricModel) {
        let host = AskSheetHost(rootView: askRoot(model))
        // The format bar (the text view's input accessory) would stay up
        // over the sheet while the text keeps the keyboard: it goes while
        // the sheet is up, and comes back however the sheet goes (Done,
        // swipe down, docked into the panel, closed with the document).
        host.onGone = { [weak self, weak host] in
            guard let self else { return }
            if self.askSheet == nil || self.askSheet === host { self.askSheet = nil }
            self.contextBarHiddenForAsk = false
            self.updateContextBar()
        }
        contextBarHiddenForAsk = true
        updateContextBar()
        // Default sizing uses the SwiftUI ideal size. A ScrollView's ideal
        // size is its whole transcript, so the sheet clipped long answers
        // instead of scrolling them.
        host.sizingOptions = []
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.selectedDetentIdentifier = .medium
            // Medium leaves the editor visible and undimmed behind the sheet.
            sheet.largestUndimmedDetentIdentifier = .medium
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            // Compact height (iPhone landscape): stay attached to the bottom
            // edge. The default there is a floating card.
            sheet.prefersEdgeAttachedInCompactHeight = true
            sheet.delegate = self
        }
        askSheet = host
        present(host, animated: true)
    }

    private func openAskPanel(_ model: AskCedricModel) {
        // Drop a previous panel without stopping: `askModel` is already the
        // conversation we're about to show.
        detachAskPanel()
        var root = askRoot(model)
        root.onDone = { [weak self] in self?.closeAskPanel() }
        root.onPopOut = { [weak self] in self?.popOutAskPanel() }
        let host = UIHostingController(rootView: root)
        host.sizingOptions = []
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.accessibilityIdentifier = "ask.panel"
        view.insertSubview(host.view, belowSubview: owlSprite)
        let g = view.safeAreaLayoutGuide
        let width = host.view.widthAnchor.constraint(equalToConstant: 360)
        splitTrailing.isActive = false
        splitTrailing = split.trailingAnchor.constraint(equalTo: host.view.leadingAnchor, constant: -1)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: g.topAnchor),
            host.view.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            width, splitTrailing,
        ])
        host.didMove(toParent: self)
        askPanel = host
        askPanelWidth = width
        updateAskPanelWidth()
        // The panel takes the preview's place (never three columns).
        layoutPreview()
        view.setNeedsLayout()
    }

    func closeAskPanel() {
        askModel?.stop()
        detachAskPanel()
    }

    /// The iPad side panel becomes the sheet, same conversation still running.
    private func popOutAskPanel() {
        guard let model = askModel else { return }
        detachAskPanel()
        presentAskSheet(model)
    }

    /// Takes the side panel out of the editor. Does not stop the conversation.
    private func detachAskPanel() {
        guard let host = askPanel else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        askPanel = nil
        askPanelWidth = nil
        splitTrailing.isActive = false
        splitTrailing = split.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        splitTrailing.isActive = true
        // The preview comes back.
        layoutPreview()
        view.setNeedsLayout()
    }

    /// The panel takes the trailing side of the fold when there is one,
    /// else 40% of the width (at least 340 pt).
    private func updateAskPanelWidth() {
        guard let w = askPanelWidth else { return }
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let lane = FoldLayout.lane(in: safe, folds: folds(), trailing: true, rightToLeft: rightToLeft, gap: 0)
        let width = lane.width < safe.width ? lane.width : max(340, safe.width * 0.4)
        let clamped = min(width, max(0, safe.width - 280))
        if w.constant != clamped { w.constant = clamped }
    }

    /// The width changed under something in front of Ask Cedric; looked at again when that has gone.
    private var askWidthWaiting = false
    /// Whether something is in front of Ask Cedric; tests stand in for a sheet that closes (their bundle has no scene).
    var askCovered: (() -> Bool)?

    /// An iPad losing regular width (Split View) turns the panel into the
    /// sheet, same conversation; gaining it docks the sheet again. A phone
    /// stays a sheet in landscape, where the width class is regular. With
    /// Settings or an alert in front it waits: the sheet would come up over
    /// Settings, UIKit would refuse it over an alert, and docking the sheet
    /// would close what is on it.
    private func updateAskPanelForWidth() {
        let current: EditorPanes.Ask = askPanel != nil ? .panel : askSheet != nil ? .sheet : .none
        let want: EditorPanes.Ask = askUsesPanel ? .panel : .sheet
        guard current != .none, current != want, let model = askModel else { return }
        let under: UIViewController? = current == .sheet ? askSheet : navigationController ?? self
        if askCovered?() ?? (under?.presentedViewController != nil) {
            guard !askWidthWaiting else { return }
            askWidthWaiting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.askWidthWaiting = false
                self?.updateAskPanelForWidth()
            }
            return
        }
        if want == .panel {
            guard let sheet = askSheet else { return }
            askSheet = nil
            sheet.dismiss(animated: false) { [weak self] in self?.openAskPanel(model) }
            return
        }
        detachAskPanel()
        presentAskSheet(model)
    }

    /// The document as it is now, for an edit card's Apply.
    private func currentDocument() -> AskCedricModel.DocumentNow {
        let large = LargeDocument.reason(for: lineIndex) != nil
        let readOnly = OwlEditAccess.readOnly(editable: editGate.isEditable, following: false,
                                              largeDocument: large, extrasPaused: false)
        return AskCedricModel.DocumentNow(text: textView.text as NSString, generation: generation,
                                          readOnly: readOnly, large: large, lines: lineIndex,
                                          language: document.language.language.rawValue,
                                          fileName: document.fileURL.lastPathComponent)
    }

    /// Frozen for one question, including the facts check_document reads.
    private func askSnapshot() -> OwlDocumentSnapshot {
        let s = owlSnapshot()
        return OwlDocumentSnapshot(text: s.text as String, generation: s.generation, selection: s.selection,
                                   visible: s.visible, fileName: s.fileName, language: s.language.rawValue, facts: s.facts)
    }

    /// Applies an Ask Cedric edit where it matches the live document, as one undo step.
    /// `.stale`: the text no longer matches. `.refused`: it matches, but this
    /// text view could not turn the range into a position.
    private func apply(_ p: OwlEditProposal) -> AskCedricModel.ApplyResult {
        guard textView.markedTextRange == nil else { return .refused }
        let now = currentDocument()
        guard case .ready(let range) = p.state(text: now.text, generation: now.generation, readOnly: now.readOnly) else { return .stale }
        // Through applyTextEdit (one undo step), not UITextInput's replace, which goes through
        // shouldChangeTextIn like typing: a one-character quote replacement was auto-wrapped (astra-776).
        let placed = NSRange(location: range.location, length: (p.insertion as NSString).length)
        guard applyFix(TextEdit(range: range, replacement: p.insertion, selection: placed),
                       actionName: String(localized: "Cedric’s Edit")) else { return .refused }
        revealRange(placed)
        return .applied
    }

    override var prefersStatusBarHidden: Bool { focusOn }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var prefersHomeIndicatorAutoHidden: Bool { focusOn }

    /// A short note for the preview's text size (one at a time).
    weak var zoomLabel: UILabel?

    /// Opens a note a preview link names: this document closes the usual
    /// way (saved, or asked about), then the browser opens the note.
    /// `expecting`: the file the note was checked to be (`checkedNote`); it
    /// opens only if it is still that file when it is read.
    var afterClose: (() -> Void)?

    // MARK: Commands

    @objc func copyAsHTML() {
        copyMarkdown(rich: false, selection: textView.selectedRange)
    }

    @objc func copyAsRichText() {
        copyMarkdown(rich: true, selection: textView.selectedRange)
    }

    func copyMarkdown(rich: Bool, selection: NSRange, done: (@MainActor () -> Void)? = nil) {
        guard document.language.language == .markdown else { done?(); return }
        let text = textView.textStorage.string as NSString
        guard selection.location != NSNotFound, selection.location <= text.length,
              selection.length <= text.length - selection.location else { done?(); return }
        let markdown = selection.length > 0 ? text.substring(with: selection) : text as String
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            findError(String(localized: "Nothing to copy."))
            done?()
            return
        }
        // The HTML importer runs on the main thread: a very long text would freeze the editor.
        if rich && (markdown as NSString).length > Self.richTextCopyLimit {
            findError(String(localized: "That’s too much to copy as rich text. Select less."))
            done?()
            return
        }
        let pasteboard = copyPasteboard
        let write = PasteboardWrite(changeCount: pasteboard.changeCount)
        let folder = document.fileURL.deletingLastPathComponent()
        let current: () -> Bool = { [weak self] in
            guard let self else { return false }
            return write.allowsWrite(changeCount: pasteboard.changeCount,
                                     documentIsActive: !self.closing && self.view.window != nil &&
                                     (self.navigationController == nil || self.navigationController?.topViewController === self))
        }
        if !rich {
            MarkdownExportIOS.renderFragment(markdown: markdown, folder: folder) { html in
                defer { done?() }
                guard current() else { return }
                // The HTML source as text, as on the Mac. Copy as Rich Text puts the markup itself.
                pasteboard.write([UTType.utf8PlainText.identifier: html])
            }
            return
        }
        MarkdownExportIOS.renderRichCopy(markdown: markdown, folder: folder) { [weak self] html, pasted in
            defer { done?() }
            guard let self, current() else { return }
            do {
                let attributed = try NSAttributedString(data: Data(html.utf8),
                    options: [.documentType: NSAttributedString.DocumentType.html,
                              .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
                let rtf = try attributed.data(from: NSRange(location: 0, length: attributed.length),
                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                guard current() else { return }
                pasteboard.write([UTType.html.identifier: Data(pasted.utf8),
                                  UTType.rtf.identifier: rtf,
                                  UTType.utf8PlainText.identifier: attributed.string])
            } catch {
                self.showCopyError(error)
            }
        }
    }

    static let richTextCopyLimit = 300_000

    private func showCopyError(_ error: Error) {
        let alert = UIAlertController(title: String(localized: "Couldn’t copy"),
                                      message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(alert, animated: true)
    }

    @objc func printDocument() {
        if document.language.language == .markdown {
            let folder = document.fileURL.deletingLastPathComponent()
            MarkdownExportIOS.renderPage(
                markdown: textView.text,
                title: MarkdownExport.baseName(displayName: document.displayName),
                folder: folder,
                remote: false
            ) { [weak self] html, openedRoot, vaultRoot in
                guard let self else { return }
                MarkdownExportIOS.makePDF(html: html, folder: folder, openedRoot: openedRoot, vaultRoot: vaultRoot) { [weak self] result in
                    switch result {
                    case .success(let data): self?.presentPrint(item: data)
                    case .failure(let error): self?.showExportError(error)
                    }
                }
            }
        } else {
            let formatter = UISimpleTextPrintFormatter(text: textView.text)
            formatter.font = textView.font ?? AppSettings.font(for: document.language.language, traits: traitCollection)
            presentPrint(formatter: formatter)
        }
    }

    @objc func exportHTMLDocument() {
        guard document.language.language == .markdown else { return }
        MarkdownExportIOS.renderPage(
            markdown: textView.text,
            title: MarkdownExport.baseName(displayName: document.displayName),
            folder: document.fileURL.deletingLastPathComponent(),
            embedImages: true
        ) { [weak self] html, _, _ in
            self?.shareExport(Data(html.utf8), ext: "html")
        }
    }

    @objc func exportPDFDocument() {
        guard document.language.language == .markdown else { return }
        MarkdownExportIOS.renderPage(
            markdown: textView.text,
            title: MarkdownExport.baseName(displayName: document.displayName),
            folder: document.fileURL.deletingLastPathComponent(),
            remote: false
        ) { [weak self] html, openedRoot, vaultRoot in
            guard let self else { return }
            MarkdownExportIOS.makePDF(html: html, folder: self.document.fileURL.deletingLastPathComponent(),
                                       openedRoot: openedRoot, vaultRoot: vaultRoot) { [weak self] result in
                switch result {
                case .success(let data): self?.shareExport(data, ext: "pdf")
                case .failure(let error): self?.showExportError(error)
                }
            }
        }
    }

    private func presentPrint(formatter: UIPrintFormatter? = nil, item: Any? = nil) {
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = document.displayName
        controller.printInfo = info
        controller.printFormatter = formatter
        controller.printingItem = item
        if UIDevice.current.userInterfaceIdiom == .pad {
            let rect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            guard controller.present(from: rect, in: view, animated: true) else {
                showExportError(CocoaError(.fileWriteUnknown))
                return
            }
        } else if !controller.present(animated: true) {
            showExportError(CocoaError(.fileWriteUnknown))
        }
    }

    private func shareExport(_ data: Data, ext: String) {
        let manager = FileManager.default
        guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            showExportError(CocoaError(.fileNoSuchFile))
            return
        }
        let directory = caches.appendingPathComponent("MarkdownExport-\(UUID().uuidString)", isDirectory: true)
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(MarkdownExport.fileName(displayName: document.displayName, ext: ext))
            try data.write(to: url, options: .atomic)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activity.completionWithItemsHandler = { _, _, _, _ in try? manager.removeItem(at: directory) }
            if let popover = activity.popoverPresentationController {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
            present(activity, animated: true)
        } catch {
            try? manager.removeItem(at: directory)
            showExportError(error)
        }
    }

    /// What the last Share… handed the share sheet (a copy of the
    /// document's file); the snapshot tests read it.
    private(set) var sharedCopyItems: [URL] = []

    /// How Share… puts its sheet up: presents it (tests stand in for a
    /// presentation UIKit refuses).
    var presentShareSheet: (_ presenter: UIViewController, _ sheet: UIViewController) -> Void = { presenter, sheet in
        presenter.present(sheet, animated: true)
    }

    /// Share… from the ••• menu. The menu's action runs while the menu is
    /// still on screen, closing; a sheet presented then can be refused
    /// (b18 review). So the sheet waits for the menu to be gone and the
    /// editor free (checked every 50 ms, two seconds at most), then goes
    /// up as Share… does: its own checks decide, and leave no copy. Still
    /// busy after two seconds: Share… does nothing (logged), no copy is
    /// written and nothing presented (Codex b18 re-check 2: it used to run
    /// anyway, into the transition it was waiting out).
    func shareFromMenu() {
        afterMenuCloses { [weak self] in self?.shareDocumentCopy() }
    }

    /// Whether a menu or a presentation is still in the way of Share…'s
    /// sheet; tests stand in for a menu that never finishes closing.
    var shareWaitBusy: (() -> Bool)?
    /// Times Share… from the menu gave up, the menu still busy; tests read it.
    private(set) var sharesSkippedBusy = 0
    private static let shareLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Owlink", category: "Share")

    private func afterMenuCloses(tries: Int = 40, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            let presenter = sheetPresenter()
            let busy = shareWaitBusy?() ?? (menuShowing() || presenter.transitionCoordinator != nil
                || presenter.isBeingPresented || presenter.isBeingDismissed)
            if !busy {
                work()
            } else if tries > 0 {
                afterMenuCloses(tries: tries - 1, work)
            } else {
                sharesSkippedBusy += 1
                Self.shareLog.error("Share… skipped: the menu or a presentation was still busy after 2 s; no copy written, nothing presented")
            }
        }
    }

    /// A menu (the ••• menu, a submenu) is up, or on its way out, in the
    /// editor's window scene. UIKit hands out no menu state: its
    /// container view is looked for by name.
    private func menuShowing() -> Bool {
        let windows = view.window?.windowScene?.windows ?? [view.window].compactMap { $0 }
        func shows(_ v: UIView) -> Bool {
            if v.isHidden || v.alpha < 0.01 { return false }
            if NSStringFromClass(type(of: v)).contains("ContextMenuContainer") { return true }
            return v.subviews.contains(where: shows)
        }
        return windows.contains { !$0.isHidden && shows($0) }
    }

    /// Share…: a copy of the document as it is now (unsaved edits too), as
    /// a file named like the document, in the share sheet (as Notes' Send a
    /// Copy), in a popover from the ••• button on an iPad. Byte for byte
    /// what Save would write (encoding, BOM, each line's ending); for a
    /// binary file opened read-only as text, the file's own bytes
    /// (`TextDocument.shareBytes`). The copy
    /// is removed when the sheet is done, and when the sheet goes without
    /// saying so (UIKit refused it, or it was dismissed without its
    /// handler): its handler holds the copy (ShareCopy), so the copy goes
    /// with the sheet. None is made when the sheet can't be shown now.
    @objc func shareDocumentCopy() {
        // UIKit refuses a sheet while another is up or going, or off
        // screen.
        let presenter = sheetPresenter()
        guard view.window != nil, presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
              !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
        let manager = FileManager.default
        guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            showExportError(CocoaError(.fileNoSuchFile))
            return
        }
        let directory = caches.appendingPathComponent("\(ShareCopy.prefix)\(UUID().uuidString)", isDirectory: true)
        // A binary file opened as text shares the file's own bytes, read
        // through a coordinated read that waits for another app's coordinated
        // write: off the main thread, with a limit and a Cancel, never
        // unbounded (astra-566). Every other document is serialized in memory.
        if document.openBinaryAnyway {
            let doc = document
            let coordinator = NSFileCoordinator(filePresenter: doc)
            nonisolated(unsafe) let unsafeDoc = doc
            let alert = UIAlertController(title: String(localized: "Preparing to share…"),
                                          message: String(localized: "Reading the file."), preferredStyle: .alert)
            // The alert comes up only if the read is still going after a moment,
            // so a quick read shows no flash; `done` stops a late alert.
            nonisolated(unsafe) var done = false
            var read: BoundedRead<Data>!
            read = BoundedRead<Data>(timeout: Self.shareReadTimeout, onGiveUp: { coordinator.cancel() },
                                     work: { unsafeDoc.bytesForReopen(coordinator: coordinator) },
                                     completion: { [weak self] outcome in
                MainActor.assumeIsolated {
                    done = true
                    guard let self else { return }
                    let finish = {
                        switch outcome {
                        case .value(let data): self.presentShare(data: data, directory: directory, presenter: presenter)
                        case .failed: self.showExportError(CocoaError(.fileReadUnknown))
                        case .timedOut: self.showExportError(ShareBusyError())
                        case .cancelled: break
                        }
                    }
                    func leaveAlert() {
                        if alert.isBeingPresented { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { leaveAlert() } }
                        else if alert.presentingViewController != nil { alert.dismiss(animated: false, completion: finish) }
                        else { finish() }
                    }
                    leaveAlert()
                }
            })
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak read] _ in read?.cancel() })
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak presenter] in
                if !done { presenter?.present(alert, animated: true) }
            }
            read.start()
            return
        }
        do {
            guard let data = try document.shareBytes(textView.text ?? "") else {
                throw CocoaError(.fileReadUnknown)
            }
            presentShare(data: data, directory: directory, presenter: presenter)
        } catch {
            showExportError(error)
        }
    }

    /// How long Share waits for a file another app is writing.
    static let shareReadTimeout: TimeInterval = 10

    private struct ShareBusyError: LocalizedError {
        var errorDescription: String? {
            String(localized: "The file is busy in another app, so nothing was shared. Try again when that app is done with it.")
        }
    }

    private func presentShare(data: Data, directory: URL, presenter: UIViewController) {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let copy = ShareCopy(directory: directory)
            let url = directory.appendingPathComponent(document.displayName)
            try data.write(to: url, options: .atomic)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activity.completionWithItemsHandler = { _, _, _, _ in copy.remove() }
            activity.view.accessibilityIdentifier = "editor.shareSheet"
            if let popover = activity.popoverPresentationController {
                if let more = navigationItem.overflowPresentationSource {
                    popover.sourceItem = more
                } else {
                    popover.sourceView = view
                    popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                    popover.permittedArrowDirections = []
                }
            }
            sharedCopyItems = [url]
            presentShareSheet(presenter, activity)
        } catch {
            try? manager.removeItem(at: directory)
            showExportError(error)
        }
    }

    private func showExportError(_ error: Error) {
        let alert = UIAlertController(title: String(localized: "Couldn’t export"),
                                      message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(alert, animated: true)
    }

    // ⌘+, ⌘− and ⌘0 size the preview's text in Focus Preview, the editor's otherwise.
    @objc func biggerFont() { if focusOn { preview?.bigger() } else { AppSettings.fontSize += 1 } }
    @objc func smallerFont() { if focusOn { preview?.smaller() } else { AppSettings.fontSize -= 1 } }
    @objc func actualSizeFont() { if focusOn { preview?.actualSize() } else { AppSettings.resetFontSize() } }
    @objc func toggleWrap() {
        AppSettings.wrap.toggle()
        sayLongLineWraps()
    }
    @objc func toggleInvisibles() { AppSettings.showInvisibles.toggle() }

    /// The document menu's switch for this file. Lines must wrap.
    @objc func toggleReadableWidth() {
        guard wrapsLines else { return }
        readableWidthChoice = !readableWidthOn
        view.setNeedsLayout()
    }

    /// Settings, from the ••• menu, ⌘, (the iPad menu bar), and Ask
    /// Cedric's own button: on top of whatever this editor shows (the Ask
    /// Cedric sheet stays open under it, its conversation kept, and reads
    /// its engine again when Settings closes). Already showing: nothing.
    @objc func showSettings() {
        MenuBar.log.notice("Settings… (editor) at \(MenuBar.stamp())")
        let presenter = sheetPresenter()
        guard !(presenter is SettingsHost) else { return }
        let host = SettingsHost(rootView: SettingsView())
        host.modalPresentationStyle = .formSheet
        host.onGone = { [weak self] in
            guard let model = self?.askModel, model.unavailable != nil else { return }
            Task { await model.prepare() }
        }
        presenter.present(host, animated: true)
    }

    /// Everything the editor presents (Go to Line, alerts, Statistics, the
    /// share sheet…) goes on the topmost controller it shows (see
    /// `sheetPresenter`): with Ask Cedric's sheet up, on top of it. The
    /// editor's own `present` went to its navigation controller, which
    /// was already presenting Ask Cedric, so UIKit refused it: ⌘L over Ask
    /// Cedric showed nothing. What may present while another modal is up
    /// is `EditorCommandRouting.allows`.
    override func present(_ controller: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        let top = sheetPresenter()
        if top === (navigationController ?? self) {
            super.present(controller, animated: flag, completion: completion)
        } else {
            top.present(controller, animated: flag, completion: completion)
        }
    }

    /// Where a sheet the editor opens goes: on the topmost controller this
    /// editor's window presents that isn't on its way out (the editor's
    /// navigation controller when nothing is up). Never a controller that
    /// is being dismissed, nor one whose view has left the window.
    func sheetPresenter() -> UIViewController {
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController, !next.isBeingDismissed, next.viewIfLoaded?.window != nil,
              !(next is UIAlertController) {
            top = next
        }
        return top
    }

    /// Headings of the open Markdown file, and files under a folder this
    /// app can list (the document's folder, or a folder the preview was
    /// granted). The sheet closes before a file is opened.
    @objc func openQuickly() { present(quickOpenSheet(), animated: true) }

    func quickOpenSheet() -> UIViewController {
        let headings = document.language.language == .markdown ? MarkdownOutline.headings(in: textView.text) : []
        // Weak: the sheet holds these closures.
        weak var shown: UIViewController?
        let rootView = QuickOpenView(headings: headings, findRoot: { [weak self] in await self?.quickOpenRoot() }, onHeading: { [weak self] heading in
            shown?.dismiss(animated: true) { self?.revealLine(heading.line + 1) }
        }, onFile: { [weak self] url, root in
            shown?.dismiss(animated: true) {
                // A symlink out of the folder is listed nowhere, and is
                // refused again here: the resolved path has to stay under root.
                guard let self, QuickOpen.containedFile(url, under: root) != nil else { return }
                self.openLinked(url)
            }
        })
        let host = UIHostingController(rootView: rootView)
        shown = host
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return host
    }

    /// The document's own folder when a file in it can actually be opened,
    /// else the nearest folder the preview was granted (its security scope
    /// started once). A listing on its own is not access: Files often lists
    /// a parent the app was not granted, and those siblings then fail to open.
    /// Looked at off the main thread, with the sheet already up: a Files provider that doesn't answer can take any
    /// time (astra-422).
    func quickOpenRoot() async -> URL? {
        let folder = document.fileURL.deletingLastPathComponent()
        let granted = PreviewFolderGrants.shared.root(for: folder)
        let file = document.fileURL, probe = canReadFolder
        let readable = await Task.detached(priority: .userInitiated) { probe(folder, file) }.value
        return QuickOpen.folderRoot(documentFolder: folder, readable: readable, granted: granted)
    }

    /// The Go to Line field's VoiceOver name (the Mac's, less ":column",
    /// which iOS doesn't take).
    static var goToLineAccessibilityLabel: String { String(localized: "Line number") }

    @objc func goToLine() {
        let alert = GoToLineAlertController(title: String(localized: "Go to Line"), message: nil, preferredStyle: .alert)
        alert.addTextField {
            $0.keyboardType = .numberPad
            $0.placeholder = String(localized: "1–\(self.lineIndex.lineCount)")
            $0.accessibilityLabel = Self.goToLineAccessibilityLabel
            $0.backgroundColor = .systemBackground
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Go"), style: .default) { [weak self, weak alert] _ in
            guard let self, let n = GoToLine.parse(alert?.textFields?.first?.text ?? "")?.line else { return }
            self.revealLine(n)
            // Go to Line puts the caret there. A citation jump does not: it
            // only moves the selection, so a read-only document stays read-only.
            if self.textView.isEditable { self.textView.becomeFirstResponder() }
        })
        present(alert, animated: true)
    }

    /// Moves the caret to a 1-based line and turns line numbers on for this
    /// tab. Does not change the text and does not start editing.
    func revealLine(_ line: Int) {
        guard line >= 1, lineIndex.lineCount > 0 else { return }
        if focusOn { exitFocusPreview() }
        if textView.isHidden {
            previewOn = false
            layoutPreview()
        }
        jumpShowsLineNumbers = true
        let index = min(line, lineIndex.lineCount) - 1
        markedLine = index + 1
        let r = NSRange(location: lineIndex.starts[index], length: 0)
        textView.selectedRange = r
        layoutGutter()
        revealRange(r)
        scheduleWritingUpdate(center: true)
        if let sheet = askSheet?.sheetPresentationController, sheet.selectedDetentIdentifier == .large {
            sheet.animateChanges { sheet.selectedDetentIdentifier = .medium }
        }
        layoutGutter()
    }

    /// Reveal a selection, including its column when unwrapped. TextKit 2's
    /// UITextView often leaves the caret off-screen after the system
    /// helpers; fall back to an explicit offset when that happens.
    func revealRange(_ range: NSRange) {
        guard range.location != NSNotFound, range.location <= textView.textStorage.length,
              let position = textView.position(from: textView.beginningOfDocument, offset: range.location) else {
            textView.scrollRangeToVisible(range)
            return
        }
        layoutTextInsets()
        updateUnwrappedContentSize()
        textView.scrollRangeToVisible(range)
        var rect = textView.caretRect(for: position)
        if rect.isNull || rect.isInfinite { return }
        let gutter: CGFloat = (!wrapsLines && showLineNumbers) ? lineNumberGutter.bounds.width : 0
        if gutter > 0 {
            rect.size.width += gutter
            rect.origin.x -= gutter
        }
        textView.scrollRectToVisible(rect, animated: false)
        let inset = textView.adjustedContentInset
        var visible = textView.bounds.inset(by: inset)
        if gutter > 0 {
            visible.origin.x += gutter
            visible.size.width = max(0, visible.size.width - gutter)
        }
        let target = CGPoint(x: rect.midX, y: rect.midY)
        if visible.insetBy(dx: -2, dy: -2).contains(target) { return }
        let minX = -inset.left, minY = -inset.top
        let maxX = max(minX, textView.contentSize.width + inset.right - textView.bounds.width)
        let maxY = max(minY, textView.contentSize.height + inset.bottom - textView.bounds.height)
        let x = wrapsLines ? min(max(textView.contentOffset.x, minX), maxX) : min(max(rect.minX - gutter - 8, minX), maxX)
        let y = min(max(rect.midY - textView.bounds.height / 3, minY), maxY)
        textView.setContentOffset(CGPoint(x: x, y: y), animated: false)
    }

    /// Horizontal insets for the text. Off, the gutter consumes the left
    /// inset as before. On, the column is centred; the gutter sits in the
    /// left margin when that margin is wide enough, otherwise it consumes
    /// width and the column centres in what remains.
    private func textInsets(gutterWidth: CGFloat) -> (left: CGFloat, right: CGFloat, gutterX: CGFloat) {
        let plain = (left: editorTextInsetLeft + gutterWidth, right: CGFloat(8), gutterX: CGFloat(0))
        guard readableWidthOn, wrapsLines, textView.bounds.width > 1 else { return plain }
        let font = textView.font ?? AppSettings.font(for: document.language.language, traits: traitCollection)
        let zeroWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        let alphabetWidth = ("abcdefghijklmnopqrstuvwxyz" as NSString).size(withAttributes: [.font: font]).width
        let fixedPitch = font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
        let charWidth = CGFloat(ProseFont.characterWidth(
            fixedPitch: fixedPitch,
            zeroWidth: Double(zeroWidth),
            lowercaseAlphabetWidth: Double(alphabetWidth)
        ))
        let padding = textView.textContainer.lineFragmentPadding
        let column = ReadableWidth.columnWidth(columns: AppSettings.readableColumns,
                                               charWidth: Double(max(charWidth, 1)), padding: Double(padding))
        let full = Double(textView.bounds.width)
        let insetFull = ReadableWidth.inset(viewWidth: full, column: column)
        if gutterWidth == 0 || ReadableWidth.overlaidGutterMinX(textMinX: insetFull, gutterWidth: Double(gutterWidth), sidebarWidth: 0) != nil {
            return (CGFloat(insetFull), CGFloat(insetFull), CGFloat(insetFull) - gutterWidth)
        }
        let content = max(0, full - Double(gutterWidth))
        let inset = ReadableWidth.inset(viewWidth: content, column: column)
        return (gutterWidth + CGFloat(inset), CGFloat(inset), 0)
    }

    /// Gutter line positions looked up through UITextKit (position(from:)
    /// + caretRect(for:)) by layoutGutter, for tests (astra-209).
    private(set) var gutterCaretLookups = 0
    /// Text layout fragments layoutGutter walked, for tests (astra-209).
    private(set) var gutterFragmentsWalked = 0

    /// Where each visible line's number goes, from TextKit 2's layout
    /// fragments in the viewport: only the lines on screen are laid out,
    /// whatever the document's size. Asking UITextKit for the caret at a
    /// line's start made TextKit 2 lay the text out from the document start
    /// for every visible line, which held the main thread for tens of
    /// seconds on a big file (astra-209). nil when TextKit 2 isn't there
    /// (the caller falls back to the old lookups).
    private func viewportGutterRows(index: LineIndex, foldState: FoldState) -> [LineNumberGutter.Row]? {
        guard let layout = textView.textLayoutManager, let manager = layout.textContentManager else { return nil }
        let viewport = layout.textViewportLayoutController
        guard let viewportRange = viewport.viewportRange else { return nil }
        let docStart = manager.documentRange.location
        let insetTop = textView.textContainerInset.top
        let boundsTop = textView.bounds.minY
        let height = textView.bounds.height
        let viewportStart = manager.offset(from: docStart, to: viewportRange.location)
        // A little before the viewport, so a line whose start is just above
        // the top (the old code kept it when its middle was on screen) is seen.
        let from = manager.location(viewportRange.location, offsetBy: -min(viewportStart, 4096)) ?? docStart
        // A little past it, for a line starting just below the bottom whose middle is on screen.
        let stopAfter = min(index.length, manager.offset(from: docStart, to: viewportRange.endLocation) + 4096)
        var rows: [LineNumberGutter.Row] = []
        layout.enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { fragment in
            self.gutterFragmentsWalked += 1
            let r = fragment.rangeInElement
            let fragStart = manager.offset(from: docStart, to: r.location)
            let fragEnd = manager.offset(from: docStart, to: r.endLocation)
            let originY = fragment.layoutFragmentFrame.minY
            for lineFragment in fragment.textLineFragments {
                let at = fragStart + lineFragment.characterRange.location
                // Only where a line starts: a wrapped line's number sits on its first row.
                guard at <= index.length, index.starts[index.line(containing: at)] == at else { continue }
                let y = originY + lineFragment.typographicBounds.midY + insetTop - boundsTop
                guard y >= 0, y <= height else { continue }
                let i = index.line(containing: at)
                // Folded lines aren't laid out: no numbers.
                if !foldState.isEmpty, foldState.hiddenRange(containing: index.starts[i]) != nil { continue }
                rows.append(LineNumberGutter.Row(line: i + 1, midY: y))
            }
            return fragEnd < stopAfter
        }
        return rows
    }

    /// The old way: UITextKit lookups per visible line (kept as the
    /// fallback when there is no TextKit 2 layout manager).
    private func caretGutterRows(index: LineIndex, foldState: FoldState, visible vr: NSRange) -> [LineNumberGutter.Row] {
        let first = index.line(containing: vr.location)
        let last = index.line(containing: min(index.length, NSMaxRange(vr)))
        var rows: [LineNumberGutter.Row] = []
        rows.reserveCapacity(last - first + 1)
        var i = first
        while i <= last {
            defer { i += 1 }
            if !foldState.isEmpty, let h = foldState.hiddenRange(containing: index.starts[i]) {
                let end = NSMaxRange(h), next = index.line(containing: end)
                guard index.starts[next] == end, next > i else { break }
                i = next - 1
                continue
            }
            gutterCaretLookups += 1
            guard let pos = textView.position(from: textView.beginningOfDocument, offset: index.starts[i]) else { continue }
            let y = textView.caretRect(for: pos).midY - textView.bounds.minY
            guard y >= 0, y <= textView.bounds.height else { continue }
            rows.append(LineNumberGutter.Row(line: i + 1, midY: y))
        }
        return rows
    }

    /// Places the gutter over the text's left inset and fills it with the
    /// visible line numbers. Hidden while the text itself is hidden.
    /// Readable Width, when this file has it on and lines wrap, centres a
    /// column and draws the gutter in that margin when it fits.
    func layoutGutter() {
        let font = UIFont.monospacedSystemFont(ofSize: max(10, (textView.font?.pointSize ?? 13) * 0.85), weight: .regular)
        let (width, insets) = layoutTextInsets()
        folding?.layoutPills(index: lineIndex, font: .systemFont(ofSize: max(9, font.pointSize - 1)),
                             foreground: UIColor(hex: palette.gutterForeground), background: UIColor(hex: palette.gutterBackground))
        guard showLineNumbers else {
            lineNumberGutter.isHidden = true
            return
        }
        lineNumberGutter.isHidden = textView.isHidden || textView.superview == nil
        guard !lineNumberGutter.isHidden else { return }
        let frame = textView.convert(textView.bounds, to: split)
        let next = CGRect(x: frame.minX + insets.gutterX, y: frame.minY, width: width, height: frame.height)
        if lineNumberGutter.frame != next { lineNumberGutter.frame = next }
        lineNumberGutter.font = font
        lineNumberGutter.numberColor = UIColor(hex: palette.gutterForeground)
        lineNumberGutter.backgroundColor = UIColor(hex: palette.gutterBackground)
        lineNumberGutter.highlightColor = UIColor(hex: palette.foreground)
        lineNumberGutter.bandColor = UIColor(hex: palette.currentLine)
        lineNumberGutter.highlight = markedLine
        lineNumberGutter.bookmarked = Set(bookmarks.lines.map { $0 + 1 })
        lineNumberGutter.bookmarkColor = UIColor(hex: palette.caret)
        lineNumberGutter.foldColumn = foldColumnWidth
        lineNumberGutter.foldColor = UIColor(hex: palette.gutterForeground)
        lineNumberGutter.foldedColor = UIColor(hex: palette.foreground)
        guard let vr = SyntaxColorizer.visibleRange(textView), lineIndex.length == textView.textStorage.length else {
            lineNumberGutter.rows = []
            lineNumberGutter.foldMarks = [:]
            lineNumberGutter.setNeedsDisplay()
            return
        }
        let foldState = folding?.state ?? FoldState()
        let rows = viewportGutterRows(index: lineIndex, foldState: foldState)
            ?? caretGutterRows(index: lineIndex, foldState: foldState, visible: vr)
        lineNumberGutter.rows = rows
        // The visible line before the first number (a fold's own line for a folded one).
        lineNumberGutter.lineAbove = rows.first.flatMap { row in
            row.line > 1 ? foldState.visibleLine(row.line - 2, lineIndex) + 1 : nil
        }
        lineNumberGutter.foldMarks = foldColumnWidth > 0
            ? Dictionary(uniqueKeysWithValues: foldMarks(lines: rows.map { $0.line - 1 }).map { ($0.key + 1, $0.value) }) : [:]
        lineNumberGutter.setNeedsDisplay()
    }

    /// The gutter's fold column: only for a language that folds.
    private var foldColumnWidth: CGFloat { foldingAvailable ? LineNumberGutter.foldColumnWidth : 0 }

    /// The text's side insets for the gutter and Readable Width; set before
    /// anything reads textContainerInset (the unwrapped content width).
    @discardableResult
    private func layoutTextInsets() -> (CGFloat, (left: CGFloat, right: CGFloat, gutterX: CGFloat)) {
        let font = UIFont.monospacedSystemFont(ofSize: max(10, (textView.font?.pointSize ?? 13) * 0.85), weight: .regular)
        let width = showLineNumbers ? LineNumberGutter.width(lineCount: lineIndex.lineCount, font: font) + foldColumnWidth : 0
        let insets = textInsets(gutterWidth: width)
        var edge = textView.textContainerInset
        if abs(edge.left - insets.left) > 0.5 || abs(edge.right - insets.right) > 0.5 {
            edge.left = insets.left
            edge.right = insets.right
            preserveTextViewportDuringLayout {
                textView.textContainerInset = edge
            }
        }
        return (width, insets)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Help › Keyboard Shortcuts: always this window's to answer, over
        // a sheet too (it goes on top; `presentKeyboardShortcuts` leaves
        // an alert alone), so it never falls through to another window.
        if action == #selector(HelpCommands.showKeyboardShortcuts(_:)) { return true }
        // What a modal over the editor leaves available (one policy for the
        // text's own chain and for the navigation controller, browser and
        // scene, which route here).
        guard EditorCommandRouting.allows(action, over: EditorCommandRouting.modal(over: navigationController ?? self)) else {
            return false
        }
        if action == #selector(printDocument) { return true }
        if action == #selector(exportHTMLDocument) || action == #selector(exportPDFDocument) {
            return document.language.language == .markdown
        }
        if action == #selector(copyAsHTML) || action == #selector(copyAsRichText) {
            return document.language.language == .markdown && textView.window != nil
        }
        // ⌘B, ⌘], ⌘/… claim priority over the system's keys, so with the
        // Find field or Ask Cedric's field taking the typing they'd change
        // the document behind it: off until the text has the keyboard again.
        if Self.documentMutationActions.contains(action) && otherTextInputHasFocus { return false }
        // The preview alone is on screen (Focus Preview, or a phone's preview): they would change text nobody
        // can see (astra-133).
        if Self.documentMutationActions.contains(action) && textView.isHidden { return false }
        if Self.markdownActions.contains(action) { return markdownEditable }
        if action == #selector(commentSelection(_:)) { return lineEditable && document.language.language.commentSyntax != nil }
        if Self.lineActions.contains(action) { return lineEditable }
        if Self.indentationModeActions.contains(action) { return true }
        if Self.textTransformActions.contains(action) { return lineEditable }
        if action == #selector(explainRegex) { return textToolStates(selection: textView.selectedRange).explain }
        if action == #selector(decodeSelection) { return textToolStates(selection: textView.selectedRange).decode }
        if action == #selector(findTodos) { return canFindTodos }
        if action == #selector(checkPrivateInfo) { return textView.textStorage.length > 0 }
        if action == #selector(markAll) { return textView.window != nil }
        if action == #selector(clearMarks) { return hasMarks }
        if action == #selector(toggleBookmarkMenu(_:)) || action == #selector(bookmarkAllMatchesMenu(_:)) { return true }
        if action == #selector(nextBookmarkMenu(_:)) || action == #selector(previousBookmarkMenu(_:))
            || action == #selector(clearBookmarksMenu(_:)) || action == #selector(copyBookmarkedLinesMenu(_:)) {
            return !bookmarks.isEmpty
        }
        if action == #selector(deleteBookmarkedLinesMenu(_:)) { return canDeleteBookmarkedLines }
        if Self.foldingActions.contains(action) { return foldingMenuState.fold }
        if action == #selector(unfoldMenu(_:)) { return foldingMenuState.unfold }
        if action == #selector(unfoldAllMenu(_:)) { return foldingMenuState.unfoldAll }
        if action == #selector(showStatistics) { return true }
        if action == #selector(toggleCheckSpelling) || action == #selector(toggleCheckGrammar) { return true }
        if action == #selector(fixTypos) { return spellingChecksThisDocument && textView.window != nil }
        if action == #selector(checkScriptForRisks) { return canCheckScript }
        if action == #selector(explainSelection) || action == #selector(rewriteSelection) {
            return canInlineAssist(action == #selector(explainSelection) ? .explain : .rewrite, selection: textView.selectedRange)
        }
        if action == #selector(refreshPreviewMenu) { return canRefreshPreview }
        if action == #selector(togglePreviewJavaScript) || action == #selector(togglePreviewNetwork) {
            return canChangePreviewTrust
        }
        if action == #selector(togglePreview) || action == #selector(toggleFocusPreview) {
            return hasEditorPreview
        }
        if action == #selector(openPreviewInNewWindow) {
            return document.language.language == .markdown && DetachedPreviews.available
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Commands that change the document (its text, folds, bookmarks) or
    /// act on its selection: not while another text input has the keyboard.
    /// Settings, Close, Save, preview, Go to Line, zoom and Ask Cedric stay.
    static let documentMutationActions: Set<Selector> = markdownActions
        .union(lineActions)
        .union(indentationModeActions)
        .union(foldingActions)
        .union(textTransformActions)
        .union([#selector(commentSelection(_:)), #selector(unfoldMenu(_:)), #selector(unfoldAllMenu(_:)),
                #selector(toggleBookmarkMenu(_:)), #selector(clearBookmarksMenu(_:)),
                #selector(deleteBookmarkedLinesMenu(_:)), #selector(explainSelection),
                #selector(rewriteSelection), #selector(fixTypos)])

    /// A text field, or a text view other than the editor's, is first
    /// responder (the Find field, Ask Cedric's field): in the editor's
    /// window, its scene's other windows, or the window of what the editor
    /// shows over itself. A web view (the preview) doesn't count.
    var otherTextInputHasFocus: Bool {
        var windows: [UIWindow] = []
        if let w = view.window {
            windows.append(w)
            windows += w.windowScene?.windows ?? []
        }
        var presented = (navigationController ?? self).presentedViewController
        while let p = presented {
            if let w = p.viewIfLoaded?.window { windows.append(w) }
            presented = p.presentedViewController
        }
        var seen = Set<ObjectIdentifier>()
        return windows.contains { seen.insert(ObjectIdentifier($0)).inserted && hasOtherFocusedTextInput(in: $0) }
    }

    private func hasOtherFocusedTextInput(in view: UIView) -> Bool {
        if view === textView { return false }
        if view.isFirstResponder && (view is UITextField || view is UITextView) { return true }
        return view.subviews.contains { hasOtherFocusedTextInput(in: $0) }
    }

    // MARK: Toast

    func toast(_ text: String) {
        let label = PaddingLabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .label
        // tertiarySystemBackground is white in light mode, the same as the
        // editor, so the toast read as loose text over the code. Use a
        // contrasting fill and a hairline border so it stands out as a pill.
        label.backgroundColor = .secondarySystemBackground
        label.layer.borderWidth = 1
        label.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        label.layer.cornerRadius = 10
        label.layer.masksToBounds = true
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        label.accessibilityIdentifier = "editor.toast"
        view.addSubview(label)
        // Inside the safe area, and on one side of an iPhone Duo's fold.
        let lane = FoldLayout.lane(in: view.safeAreaLayoutGuide.layoutFrame, folds: folds(), trailing: true,
                                   rightToLeft: rightToLeft)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.leftAnchor, constant: lane.midX),
            label.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: max(120, lane.width - 40)),
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            UIView.animate(withDuration: 0.3) { label.alpha = 0 } completion: { _ in label.removeFromSuperview() }
        }
    }
}

extension EditorViewController: UISheetPresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === askSheet {
            // Swiped away: the same stop Done uses, so a running review stops sending.
            askModel?.stop()
            askSheet = nil
        }
    }
}

extension EditorViewController {
    /// The swipe down in Focus Preview only with the preview at its top
    /// (otherwise it is a scroll), and alongside the page's own gestures.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let swipe = g as? UISwipeGestureRecognizer, swipe.direction == .down else { return true }
        guard focusOn, let s = preview?.activeScrollView else { return false }
        return s.contentOffset.y <= -s.adjustedContentInset.top + 1
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        focusGestures.contains(g)
    }
}

final class PaddingLabel: UILabel {
    override func drawText(in rect: CGRect) { super.drawText(in: rect.insetBy(dx: 12, dy: 8)) }
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + 24, height: s.height + 16)
    }
}

/// TextKit 2's UITextView reports a viewport-wide contentSize when wrapping
/// is off. Keep the width we measured so later layout passes cannot shrink it.
final class EditorDocumentTextView: UITextView {
    weak var invisiblesOverlay: InvisiblesOverlay?
    /// Above this many UTF-16 units, UI automation (XCUITest snapshots) is
    /// not handed the text view's per-paragraph elements: building them
    /// walks every paragraph of the document on the main thread, which held
    /// it for a minute on a 48 MB file (astra-209). The text view itself
    /// stays in the snapshot. VoiceOver doesn't use this list.
    static let automationElementsLimit = 8_000_000
    override var automationElements: [Any]? {
        get { textStorage.length > Self.automationElementsLimit ? [] : super.automationElements }
        set { super.automationElements = newValue }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        invisiblesOverlay?.refresh()
    }
    /// Custom actions added to UIKit's own (the fold pills' Unfold actions).
    var extraAccessibilityActions: (() -> [UIAccessibilityCustomAction])?
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            let extra = extraAccessibilityActions?() ?? []
            guard !extra.isEmpty else { return super.accessibilityCustomActions }
            return (super.accessibilityCustomActions ?? []) + extra
        }
        set { super.accessibilityCustomActions = newValue }
    }
    weak var regexFind: RegexFind?
    override func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
        guard let regexFind else { return super.findInteraction(interaction, sessionFor: view) }
        let session = UITextSearchingFindSession(searchableObject: regexFind)
        regexFind.session = session
        return session
    }
    override func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
        regexFind?.endSession()
        super.findInteraction(interaction, didEnd: session)
    }
    var minimumContentWidth: CGFloat = 0
    var markdownKeysEnabled: (() -> Bool)?
    var onMarkdownTab: (() -> Void)?
    /// ⇧Tab is claimed where lines can be edited.
    var linesEditable: (() -> Bool)?
    var onBacktab: (() -> Void)?
    /// The `[[` list shows rows: ↑/↓, Return, Tab and Esc are its.
    var completionKeysEnabled: (() -> Bool)?
    var completionEscapeEnabled: (() -> Bool)?
    var onCompletionKey: ((WikiCompletionIOS.Key) -> Void)?
    var onMarkdownPaste: (() -> Bool)?
    var onKeyboardCaretMove: (() -> Void)?
    var onTypewriterScroll: (() -> Bool)?
    /// Backspace, before it deletes. True: it opened the closed fold that ends before the caret, and deletes nothing.
    var onBackspace: (() -> Bool)?
    private var keyboardEdit = false
    private(set) var isPasting = false
    /// An arrow (or Home, End, Page Up / Down) key is down: selection
    /// changes are key moves (folding skips hidden text rather than opening it).
    private(set) var keyNavigating = false
    private static let navigationKeys: Set<UIKeyboardHIDUsage> = [
        .keyboardLeftArrow, .keyboardRightArrow, .keyboardUpArrow, .keyboardDownArrow,
        .keyboardHome, .keyboardEnd, .keyboardPageUp, .keyboardPageDown,
    ]

    override var keyCommands: [UIKeyCommand]? {
        let completes = completionKeysEnabled?() == true
        let escapes = completes || completionEscapeEnabled?() == true
        let markdown = markdownKeysEnabled?() == true
        let backtab = markdown || linesEditable?() == true
        guard escapes || backtab else { return super.keyCommands }

        var keys: [UIKeyCommand]
        if completes {
            keys = [
                UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(completionUp)),
                UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(completionDown)),
                UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(completionEnter)),
                UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(completionTab)),
            ]
        } else {
            keys = markdown ? [UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(markdownTab))] : []
        }
        if escapes {
            keys.append(UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(completionDismiss)))
        }
        if backtab {
            keys.append(UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(backtab(_:))))
        }
        for key in keys { key.wantsPriorityOverSystemBehavior = true }
        return keys + (super.keyCommands ?? [])
    }

    @objc private func markdownTab() { onMarkdownTab?() }
    @objc private func backtab(_ sender: Any?) { onBacktab?() }
    @objc private func completionUp() { onCompletionKey?(.up) }
    @objc private func completionDown() { onCompletionKey?(.down) }
    @objc private func completionEnter() { onCompletionKey?(.enter) }
    @objc private func completionTab() { onCompletionKey?(.tab) }
    @objc private func completionDismiss() { onCompletionKey?(.dismiss) }

    override func paste(_ sender: Any?) {
        if onMarkdownPaste?() == true { onKeyboardCaretMove?(); return }
        isPasting = true
        defer { isPasting = false; onKeyboardCaretMove?() }
        super.paste(sender)
    }

    override func cut(_ sender: Any?) {
        super.cut(sender)
        onKeyboardCaretMove?()
    }

    override func replace(_ range: UITextRange, withText text: String) {
        super.replace(range, withText: text)
        onKeyboardCaretMove?()
    }

    /// An IME's composition is committed.
    override func unmarkText() {
        let hadMarked = markedTextRange != nil
        super.unmarkText()
        if hadMarked { onKeyboardCaretMove?() }
    }

    override func insertText(_ text: String) {
        keyboardEdit = true
        defer { keyboardEdit = false }
        super.insertText(text)
    }

    override func deleteBackward() {
        if onBackspace?() == true { return }
        keyboardEdit = true
        defer { keyboardEdit = false }
        super.deleteBackward()
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        if keyboardEdit, onTypewriterScroll?() == true { return }
        super.scrollRangeToVisible(range)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.key.map { Self.navigationKeys.contains($0.keyCode) } ?? false }) { keyNavigating = true }
        super.pressesBegan(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesCancelled(presses, with: event)
        keyNavigating = false
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesEnded(presses, with: event)
        keyNavigating = false
        if presses.contains(where: { press in
            guard let key = press.key else { return false }
            return [.keyboardLeftArrow, .keyboardRightArrow, .keyboardUpArrow, .keyboardDownArrow, .keyboardDeleteForward].contains(key.keyCode)
        }) { onKeyboardCaretMove?() }
    }

    override var contentSize: CGSize {
        get { super.contentSize }
        set {
            super.contentSize = CGSize(width: max(newValue.width, minimumContentWidth), height: newValue.height)
        }
    }
}

/// Share…'s copy of the document (a folder in Caches), held by the share
/// sheet's handler: removed when the sheet is done with it, and when the
/// sheet is let go without that (refused by UIKit, dismissed without its
/// handler): never left behind.
final class ShareCopy {
    let directory: URL
    init(directory: URL) { self.directory = directory }
    func remove() { try? FileManager.default.removeItem(at: directory) }
    deinit { remove() }

    static let prefix = "ShareCopy-"
    /// The copies an earlier run left: iOS ended the app while its share sheet was up. Asked at launch, before this
    /// run makes any.
    static func leftovers(in folder: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) -> [URL] {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.filter { $0.hasPrefix(prefix) && UUID(uuidString: String($0.dropFirst(prefix.count))) != nil }
            .map { folder.appendingPathComponent($0, isDirectory: true) }
    }
}
