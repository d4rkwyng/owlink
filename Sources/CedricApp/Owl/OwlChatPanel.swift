import AppKit
import CedricCore
import CedricAI

/// Ask Cedric: a small floating panel per window, opened from the owl's
/// popover or Cedric › Ask Cedric… (⌥⌘/). Created on first use, so it costs
/// nothing at launch. Questions go to the AI engine chosen in Cedric AI
/// Settings (local or LAN only); answers stream in; an edit comes back as
/// proposed diff cards (up to five per answer) with Apply / Skip, each
/// applied as one undo step only while its text is still in the document
/// exactly once (a quick action's block: while the document is unchanged
/// since asking). A large document, and a tab whose extras are paused,
/// is treated as read-only. History is per document, in memory only.
@MainActor
final class OwlChatStore {
    static let shared = OwlChatStore()
    private(set) var histories: [UUID: [OwlChatEntry]] = [:]
    private var cached: (settings: LocalAISettings, engine: any OwlChatEngine)?
    private var scoreKeyCache: (settings: LocalAISettings, key: String?)?
    /// The last engine's context budget, for the scopes offered before the
    /// engine is made; till then the smallest (Apple Intelligence's).
    private(set) var contextBudget = 5_000
    private(set) var engineTitle: String?
    private var engineTitleSettings: LocalAISettings?
    let gate = OwlToolGate.bundled()

    func history(_ id: UUID) -> [OwlChatEntry] { histories[id] ?? [] }
    func displayTitle(settings: LocalAISettings) -> String {
        if engineTitleSettings == settings, let engineTitle { return engineTitle }
        return OwlChatEngines.displayTitle(settings: settings)
    }
    /// Every question and answer is tagged with where it goes (`OwlChatDestination`), so a later request to another
    /// engine or server does not carry it. A question that follows one asked elsewhere gets a note first.
    func append(_ e: OwlChatEntry, to id: UUID) {
        histories[id] = OwlChatDestination.appending(e, to: histories[id] ?? [], current: AskCedricEngine.currentDestination())
    }
    /// The engine that answers is known only after the question was added: its destination is the one that counts.
    func retagLast(_ destination: String, in id: UUID) {
        guard let h = histories[id] else { return }
        histories[id] = OwlChatDestination.retagTrailing(h, to: destination)
    }
    /// What the question just added, and its answer, are about (`OwlChatSubject`).
    func markLast(about subject: OwlChatSubject, in id: UUID) {
        guard let h = histories[id] else { return }
        histories[id] = OwlChatDestination.markTrailing(h, about: subject)
    }
    func replaceLast(_ e: OwlChatEntry, in id: UUID) {
        guard var h = histories[id], !h.isEmpty else { return }
        var e = e
        if e.destination == nil { e.destination = h[h.count - 1].destination }
        if e.subject == nil { e.subject = h[h.count - 1].subject }
        h[h.count - 1] = e
        histories[id] = h
    }
    func insertBeforeLast(_ e: OwlChatEntry, in id: UUID) {
        guard var h = histories[id], !h.isEmpty else { append(e, to: id); return }
        h.insert(e, at: h.count - 1)
        histories[id] = h
    }
    /// The document's whole text was replaced: what was said so far is about the old one.
    func markReplaced(_ id: UUID) {
        guard var h = histories[id] else { return }
        for i in h.indices { h[i].subject = .replaced }
        histories[id] = h
    }
    func clear(_ id: UUID) { histories[id] = nil }
    func closed(_ id: UUID) { histories[id] = nil }

    /// The engine for the saved AI settings (the fake under CEDRIC_AI_FAKE).
    func engine() async -> (any OwlChatEngine)? {
        if let d = AskCedricEngine.fakeDelay {
            let piece = DevEnvironment.values["CEDRIC_OWL_CHAT_FAKE_DELAY"].flatMap(Double.init) ?? min(0.08, max(0.01, d / 10))
            let e = FakeChatEngine(delay: piece)
            contextBudget = e.contextBudget
            engineTitle = e.title
            engineTitleSettings = nil
            return e
        }
        guard let s = AskCedricEngine.settings() else { return nil }
        if let c = cached, c.settings == s, await OwlChatEngines.isCurrent(c.engine, settings: s) {
            contextBudget = c.engine.contextBudget
            engineTitle = c.engine.title
            engineTitleSettings = s
            return c.engine
        }
        guard let e = await OwlChatEngines.make(settings: s) else { return nil }
        cached = (s, e)
        contextBudget = e.contextBudget
        engineTitle = e.title
        engineTitleSettings = s
        return e
    }

    /// Tools for this engine's model: it scored ≥ 80% on the tool set
    /// (CEDRIC_OWL_TOOLS=0/1 overrides for one run).
    func useTools(_ engine: any OwlChatEngine) -> Bool {
        if let v = DevEnvironment.values["CEDRIC_OWL_TOOLS"] { return v == "1" }
        return gate.allowsTools(engine.scoreKey)
    }

    func invalidateScoreKey() { scoreKeyCache = nil }

    var previewUsesTools: Bool {
        if let v = DevEnvironment.values["CEDRIC_OWL_TOOLS"] { return v == "1" }
        if AskCedricEngine.fakeDelay != nil { return gate.allowsTools(FakeChatEngine(delay: 0).scoreKey) }
        guard let settings = AskCedricEngine.settings() else { return false }
        if let cached, cached.settings == settings { return gate.allowsTools(cached.engine.scoreKey) }
        if scoreKeyCache?.settings != settings {
            scoreKeyCache = (settings, OwlChatEngines.configuredScoreKey(settings: settings))
        }
        return scoreKeyCache?.key.map { gate.allowsTools($0) } ?? false
    }

    var inlineAllowsTools: Bool {
        if AskCedricEngine.fakeDelay != nil { return gate.allowsTools(FakeChatEngine(delay: 0).scoreKey) }
        guard let settings = AskCedricEngine.settings() else { return false }
        if let cached, cached.settings == settings { return gate.allowsTools(cached.engine.scoreKey) && useTools(cached.engine) }
        if scoreKeyCache?.settings != settings {
            scoreKeyCache = (settings, OwlChatEngines.configuredScoreKey(settings: settings))
        }
        guard let key = scoreKeyCache?.key, gate.allowsTools(key) else { return false }
        return DevEnvironment.values["CEDRIC_OWL_TOOLS"] != "0"
    }
}

/// Is a local engine ready for Ask Cedric (`OwlChatSetup`)? Never on the
/// launch path: asked when a menu, the owl or a grammar pass needs it, and
/// kept for 30 s (a model download or an AI settings change resets it).
/// Debug builds only (the checks): CEDRIC_ASK_ENGINE=0/1 overrides it
/// for one run, and the fake engine (a numeric CEDRIC_AI_FAKE) counts as
/// ready. A release build ignores both, so nothing in the environment
/// can turn AI on past the user's opt-in.
@MainActor
enum AskCedricEngine {
    private static var cache: (at: Date, settings: LocalAISettings?)?

    /// The fake engine's delay (CEDRIC_AI_FAKE=0.3); always nil in a release build.
    static var fakeDelay: Double? {
        #if DEBUG
        return DevEnvironment.values["CEDRIC_AI_FAKE"].flatMap(Double.init)
        #else
        return nil
        #endif
    }

    static func settings() -> LocalAISettings? {
        #if DEBUG
        let env = DevEnvironment.values
        if env["CEDRIC_ASK_ENGINE"] == "0" { return nil }
        if fakeDelay != nil || env["CEDRIC_ASK_ENGINE"] == "1" {
            var s = AIStore.load()
            s.enabled = true
            return s
        }
        #endif
        if let c = cache, Date().timeIntervalSince(c.at) < 30 { return c.settings }
        let built = BuiltInEngine()
        let s = OwlChatSetup.chatSettings(AIStore.load(), appleAvailable: AppleChatEngine.isAvailable,
                                          builtInInstalled: !built.installedModels.isEmpty)
        cache = (Date(), s)
        return s
    }

    static var isAvailable: Bool { settings() != nil }
    static var isOnline: Bool { fakeDelay == nil && settings()?.backend == .online }

    /// Where a question asked now goes (`OwlChatDestination`); nil when no engine is set up.
    static func currentDestination() -> String? {
        if fakeDelay != nil { return OwlChatDestination.device("fake") }
        return settings().map(OwlChatDestination.of)
    }

    /// Where Ask Cedric's text goes, for the wording that says so.
    static func privacy(autoChecks: Bool = false, autoGrammar: Bool) -> AIPrivacyWording {
        let engine: AIPrivacyWording.Engine
        if let s = settings() {
            engine = fakeDelay != nil || !s.backend.usesServer ? .local
                : s.backend == .online ? .online(company: s.online.company(at: s.baseURL)) : .server(host: s.baseURL.host)
        } else {
            engine = .none
        }
        return AIPrivacyWording(engine: engine, autoChecks: autoChecks, autoGrammar: autoGrammar)
    }

    static func invalidate() {
        cache = nil
        OwlChatStore.shared.invalidateScoreKey()
    }
}

@MainActor
final class OwlChatPanel: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private weak var tab: EditorWindowController?
    let panel: NSPanel
    let scopePopup = NSPopUpButton()
    let transcript: NSTextView = TranscriptView()
    let input = NSTextField()
    private(set) var sendButton: NSButton!
    private(set) var stopButton: NSButton!
    private(set) var actionButtons: [OwlQuickAction: NSButton] = [:]
    let footer = NSTextField(labelWithString: "")
    // The proposed edits: a card each, in a scroll view under the transcript.
    let cardsStack = NSStackView()
    let cardsScroll = NSScrollView()
    private var cardsHeight: NSLayoutConstraint!
    private(set) var cards: [OwlEditCard] = []

    /// The request in flight: a new one cancels it (`OwlAskLifecycle`).
    let lifecycle = OwlAskLifecycle()
    private(set) var running = false
    /// The tab's buffer replacements when the request began: proposals of an answer that arrives after another are dropped.
    private var askBufferReplacements = 0
    /// The tool phase (searching) while nothing has been written yet.
    private var waitingSearching = false
    private var chunkedReviewRunning = false
    private var footerBeforeReview: String?
    private var reviewProgress: String?
    private var reviewScopeLabel: String?
    /// What the last whole-document question read ("Whole document, read in
    /// 4 parts"), until the next question, a scope pick or an edit.
    private var readScopeLabel: String?
    private var readScopeGeneration = 0
    /// History entries whose section notes are open (collapsed by default).
    private(set) var expandedSections: Set<Int> = []
    static let sectionsLinkScheme = "cedric-sections"
    /// The first card's proposal (checks).
    var pending: OwlEditProposal? { cards.first?.proposal }
    var hasProposals: Bool { !cards.isEmpty }
    private var lastRequest: (question: String, action: OwlQuickAction?, inline: Bool, selection: NSRange?, selectionText: String?)?
    /// Streamed text not yet shown (flushed at ~30 Hz).
    private var pendingText = ""
    private var flushTimer: Timer?
    private var streamed = ""
    private var typingTimer: Timer?
    private var typingDots = "."
    private var typingIndicatorActive = false
    private var pendingInlineNote: String?
    private var scopes: [OwlChatScope] = []
    /// Requests asked (checks).
    private(set) var asks = 0
    private(set) var lastOutcome: OwlChatOutcome?
    /// The last request used tools (checks).
    private(set) var lastUsedTools = false
    var onFinish: ((OwlChatOutcome?) -> Void)?

    init(tab: EditorWindowController) {
        self.tab = tab
        let window = AskPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 460),
                              styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        panel = window
        panel.tabbingMode = .disallowed
        super.init()
        window.documentUndo = { [weak self] redo in self?.documentUndo(redo: redo) }
        window.onEscape = { [weak self] in self?.escape() }
        window.didUndoInDocument = { [weak self] in self?.latestChange = .document }
        build()
        askOffObserver = NotificationCenter.default.addObserver(forName: .cedricAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.askSettingChanged() }
        }
    }

    private var askOffObserver: NSObjectProtocol?

    var docID: UUID? { tab?.doc.id }

    // MARK: Undo

    /// The name of Apply's undo step.
    static let editActionName = String(localized: "Cedric’s Edit")
    /// What changed last: the document (Apply, or ⌘Z from here) or the question field.
    private var latestChange = OwlPanelUndo.Target.panel

    /// The document's window when ⌘Z (or ⇧⌘Z) in the panel is for Cedric's
    /// edit there; nil when it is for the panel's own text.
    private func documentUndo(redo: Bool) -> NSWindow? {
        guard let tab, let window = tab.window, let um = tab.textView.undoManager else { return nil }
        let action = redo ? (um.canRedo ? um.redoActionName : nil) : (um.canUndo ? um.undoActionName : nil)
        // The question field's editor has its own undo manager.
        let own = panel.firstResponder?.undoManager ?? panel.undoManager
        let target = OwlPanelUndo.target(documentAction: action, editAction: Self.editActionName,
                                         panelCan: (redo ? own?.canRedo : own?.canUndo) ?? false, latest: latestChange,
                                         composing: (panel.firstResponder as? NSTextView)?.hasMarkedText() ?? false)
        return target == .document ? window : nil
    }

    // MARK: Building

    private func small(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.controlSize = .small
        b.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        b.bezelStyle = .rounded
        return b
    }

    private func build() {
        panel.title = String(localized: "Ask Cedric")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = false
        // The cards come and go: Tab reaches their buttons only once they
        // are in the key view loop (astra-807).
        panel.autorecalculatesKeyViewLoop = true
        panel.minSize = NSSize(width: 340, height: 320)
        panel.delegate = self

        let about = NSTextField(labelWithString: String(localized: "Asking about:"))
        about.font = .systemFont(ofSize: 11)
        about.textColor = .secondaryLabelColor
        scopePopup.setAccessibilityLabel(String(localized: "Asking about"))
        scopePopup.controlSize = .small
        scopePopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        scopePopup.target = self
        scopePopup.action = #selector(scopeChanged(_:))
        // No owl in here: the editor's own owl, wherever he sits, reacts
        // to the conversation (OwlController.chatCue).
        let head = NSStackView(views: [about, scopePopup, NSView()])
        head.spacing = 6
        head.alignment = .centerY

        // Two rows: what it does (and the script check), then the rest.
        let firstRow = NSStackView()
        let secondRow = NSStackView()
        for row in [firstRow, secondRow] { row.spacing = 4 }
        for a in OwlQuickAction.allCases {
            let b = small(a.title(prose: false), #selector(quickAction(_:)))
            b.tag = OwlQuickAction.allCases.firstIndex(of: a)!
            actionButtons[a] = b
            ([.explain, .explainLine, .scriptSafety].contains(a) ? firstRow : secondRow).addArrangedSubview(b)
        }
        let actions = NSStackView(views: [firstRow, secondRow])
        actions.orientation = .vertical
        actions.alignment = .leading
        actions.spacing = 4

        transcript.isEditable = false
        transcript.isRichText = true
        transcript.font = .systemFont(ofSize: 12)
        transcript.textContainerInset = NSSize(width: 4, height: 6)
        transcript.drawsBackground = true
        transcript.backgroundColor = .textBackgroundColor
        transcript.isVerticallyResizable = true
        transcript.autoresizingMask = [.width]
        transcript.textContainer?.widthTracksTextView = true
        transcript.setAccessibilityLabel(String(localized: "Conversation"))
        // "Section notes" under a whole-document answer opens and closes.
        transcript.delegate = self
        (transcript as? TranscriptView)?.onReturn = { [weak self] in self?.toggleNotesAtCaret() ?? false }
        // The model's text never becomes a link on its own.
        transcript.isAutomaticLinkDetectionEnabled = false
        transcript.isAutomaticDataDetectionEnabled = false
        transcript.linkTextAttributes = [.foregroundColor: NSColor.secondaryLabelColor, .cursor: NSCursor.pointingHand]
        let tScroll = NSScrollView()
        tScroll.documentView = transcript
        tScroll.hasVerticalScroller = true
        tScroll.keepScrollersOutOfTabLoop()
        tScroll.borderType = .bezelBorder
        tScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        tScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        // Proposed edits.
        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = 6
        cardsStack.translatesAutoresizingMaskIntoConstraints = false
        let flipped = CardsDocumentView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(cardsStack)
        NSLayoutConstraint.activate([
            cardsStack.topAnchor.constraint(equalTo: flipped.topAnchor),
            cardsStack.leadingAnchor.constraint(equalTo: flipped.leadingAnchor),
            cardsStack.trailingAnchor.constraint(equalTo: flipped.trailingAnchor),
            cardsStack.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
        ])
        cardsScroll.documentView = flipped
        cardsScroll.hasVerticalScroller = true
        cardsScroll.keepScrollersOutOfTabLoop()
        cardsScroll.drawsBackground = false
        flipped.widthAnchor.constraint(equalTo: cardsScroll.contentView.widthAnchor).isActive = true
        cardsHeight = cardsScroll.heightAnchor.constraint(equalToConstant: 0)
        cardsHeight.isActive = true
        cardsScroll.setAccessibilityLabel(String(localized: "Proposed changes"))
        cardsScroll.isHidden = true

        input.placeholderString = String(localized: "Ask about this text…")
        input.setAccessibilityLabel(String(localized: "Question for Cedric"))
        input.font = .systemFont(ofSize: 12)
        input.target = self
        input.action = #selector(send(_:))
        input.delegate = self
        sendButton = small(String(localized: "Ask"), #selector(send(_:)))
        stopButton = small(String(localized: "Stop"), #selector(stop(_:)))
        stopButton.isHidden = true
        let inputRow = NSStackView(views: [input, sendButton, stopButton])
        inputRow.spacing = 6
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)

        footer.font = .systemFont(ofSize: 10)
        footer.textColor = .tertiaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let copy = small(String(localized: "Copy as Markdown"), #selector(copyMarkdown(_:)))
        let clear = small(String(localized: "Clear"), #selector(clearHistory(_:)))
        let foot = NSStackView(views: [footer, NSView(), clear, copy])
        foot.spacing = 6

        let stack = NSStackView(views: [head, actions, tScroll, cardsScroll, inputRow, foot])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 8, right: 10)
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        for v in [head, tScroll, cardsScroll, inputRow, foot, actions] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 10).isActive = true
            v.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -10).isActive = true
        }
        panel.contentView = stack
    }

    // MARK: Showing

    /// A floating panel of its own, not a child window of the tab (0.2.1):
    /// dragged as a child window it trailed the cursor by one mouse event
    /// all the way (measured in a macOS 26 VM with real CGEvent drags: 5 pt
    /// behind at every 16 ms step; as its own panel, 0), which a user saw as
    /// stutter. It hides with
    /// its tab (another tab selected, the window minimized or closed) and
    /// comes back with it; it no longer follows the window around.
    /// Where it opens: `place(in:)`.
    func show() {
        guard let tab, let w = tab.window else { return }
        follow(w)
        let opening = !panel.isVisible
        if opening { place(in: w) }
        refresh()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(input)
        if opening { tab.owl?.chatOpened(panel, engineReady: AskCedricEngine.isAvailable) }
    }

    /// The user moved the panel since it last opened by itself: from then
    /// on (this tab, this run of the app) it opens where they left it.
    private(set) var movedByUser = false
    /// Where it opened next to the owl (checks: nil when it didn't).
    private(set) var openedBesideOwl: NSRect?
    private var placedOrigin: NSPoint?
    private var placing = false

    /// Where it opens, every time it opens (`OwlChatPlacement`):
    /// 1. moved by the user this session: where they left it (if that is
    ///    still on a screen);
    /// 2. the owl on screen: beside him, wherever he sits, on the side
    ///    with room, inside the screen's visible frame;
    /// 3. no owl (Hide Cedric, or none in this tab): the window's
    ///    bottom-right corner, as before. The owl isn't shown for it.
    private func place(in w: NSWindow) {
        openedBesideOwl = nil
        if movedByUser, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { return }
        if let owl = tab?.owl?.screenFrame {
            let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: owl.midX, y: owl.midY)) } ?? w.screen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                setOrigin(OwlChatPlacement.panelOrigin(owl: owl, panel: panel.frame.size, screen: visible))
                openedBesideOwl = owl
                return
            }
        }
        position(in: w)
    }

    private func setOrigin(_ o: NSPoint) {
        placing = true
        panel.setFrameOrigin(o)
        placing = false
        placedOrigin = panel.frame.origin
    }

    func windowDidMove(_ notification: Notification) {
        guard !placing, panel.isVisible, let placedOrigin, panel.frame.origin != placedOrigin else { return }
        movedByUser = true
    }

    private weak var followed: NSWindow?
    private var followers: [NSObjectProtocol] = []
    /// Hidden because its tab's window isn't on screen, to come back with it.
    private var hiddenWithTab = false

    private func follow(_ w: NSWindow) {
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .fullScreenDisallowsTiling]
        guard followed !== w else { return }
        unfollow()
        followed = w
        let nc = NotificationCenter.default
        let update: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.tabWindowChanged() } }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeMainNotification] {
            followers.append(nc.addObserver(forName: name, object: w, queue: .main, using: update))
        }
        followers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
    }

    /// Still watching a tab window (the checks: false once closed).
    var followsTabWindow: Bool { followed != nil || !followers.isEmpty }

    private func unfollow() {
        followers.forEach { NotificationCenter.default.removeObserver($0) }
        followers = []
        followed = nil
    }

    /// Its tab went away (another tab selected, minimized) or came back.
    private func tabWindowChanged() {
        guard let w = followed else { return }
        let onScreen = w.isVisible && !w.isMiniaturized && (w.tabGroup?.selectedWindow ?? w) === w
        if !onScreen, panel.isVisible {
            hiddenWithTab = true
            panel.orderOut(nil)
        } else if onScreen, hiddenWithTab, NSApp.isActive {
            hiddenWithTab = false
            panel.orderFront(nil)
        }
    }

    /// The default place, with no owl to sit beside: the window's
    /// bottom-right corner, inside the screen.
    private func position(in w: NSWindow) {
        let size = panel.frame.size
        let screen = (w.screen ?? NSScreen.main)?.visibleFrame ?? w.frame
        var o = NSPoint(x: w.frame.maxX - size.width - 24, y: w.frame.minY + 100)
        o.x = min(max(o.x, screen.minX + 4), screen.maxX - size.width - 4)
        o.y = min(max(o.y, screen.minY + 4), screen.maxY - size.height - 4)
        setOrigin(o)
    }

    var isShown: Bool { panel.isVisible }

    func close() {
        stopTypingIndicator(renderAfter: false)
        abandon()
        hiddenWithTab = false
        unfollow()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        tab?.owl?.chatClosed()
    }

    func windowWillClose(_ notification: Notification) {
        stopTypingIndicator(renderAfter: false)
        abandon()
        hiddenWithTab = false
        // Closed by its own close button or Escape (not `close()`): stop
        // watching the tab's window too.
        unfollow()
        panel.parent?.removeChildWindow(panel)
        tab?.owl?.chatClosed()
    }

    /// The chip was last made for a typed change request.
    private var chipIsForChange = false

    /// The scope chip, the action titles (prose or code), the footer and the transcript.
    func refresh() {
        guard let tab else { return }
        chipIsForChange = OwlTools.asksForChange(input.stringValue)
        let s = snapshot()
        let history = docID.map { OwlChatStore.shared.history($0) } ?? []
        let tools = OwlChatStore.shared.previewUsesTools
        let server = AskCedricEngine.fakeDelay == nil && (AskCedricEngine.settings()?.backend.usesServer ?? false)
        let picture = OwlPicture.isPicture(fileName: s.fileName)
            ? SVGPictureSource(text: s.text) : nil
        let engineBudget = ContextWindow.budget(OwlChatStore.shared.contextBudget, for: s.text, server: server)
        let budget = OwlInlineAssist.documentBudget(engineBudget: engineBudget, instructionWrapper: "",
                                                    systemPrompt: OwlPrompts.chatSystem(toolsOn: tools, server: server),
                                                    history: history)
        scopes = OwlChatContext.scopes(for: s, budget: budget)
        // The user's own pick stays while it's offered; else the default
        // is worked out again each time.
        let current = pickedScope.flatMap { scopes.contains($0) ? $0 : nil }
        scopePopup.removeAllItems()
        for sc in scopes {
            // A typed question about the whole document is read in parts
            // when it doesn't fit: the chip never says "trimmed to fit" for it.
            let label = (chunkedReviewRunning && sc == .wholeDocument ? reviewScopeLabel : nil)
                ?? (sc == .wholeDocument && s.generation == readScopeGeneration ? readScopeLabel : nil)
                ?? OwlChatRequest.documentContext(s, scope: sc, engineBudget: engineBudget,
                                                       history: history, question: "", action: nil, tools: tools,
                                                       server: server, prose: isProse, imageSource: picture,
                                                       preview: true)
                    .map { OwlChunkedReviewRunner.previewLabel($0, question: input.stringValue) } ?? sc.title
            scopePopup.addItem(withTitle: label)
            scopePopup.lastItem?.representedObject = sc.rawValue
        }
        let pick = current ?? OwlChatContext.defaultScope(for: s, budget: budget)
        if let i = scopes.firstIndex(of: pick) { scopePopup.selectItem(at: i) }
        let prose = isProse
        let script = !prose && ScriptSafety.isScript(tab.doc.language)
        for (a, b) in actionButtons {
            b.title = a.title(prose: prose)
            b.isHidden = !a.isOffered(prose: prose, language: tab.doc.language)
        }
        if script { actionButtons[.explain]?.title = String(localized: "What Does It Do?") }
        if tab.textView.selectedRange().length > 0 { actionButtons[.explainLine]?.title = String(localized: "Explain Selection") }
        if AskCedricEngine.fakeDelay != nil {
            footer.stringValue = String(localized: "On this Mac · test engine")
        } else if let chat = AskCedricEngine.settings(), chat.backend == .online {
            footer.stringValue = String(localized: "Online · \(OwlChatStore.shared.displayTitle(settings: chat))")
        } else if let chat = AskCedricEngine.settings() {
            let place = chat.backend.usesServer ? (chat.baseURL.host ?? "this Mac") : String(localized: "this Mac")
            footer.stringValue = String(localized: "On \(place) · \(OwlChatStore.shared.displayTitle(settings: chat))")
        } else {
            footer.stringValue = String(localized: "No AI engine yet: set one up in Cedric AI Settings.")
        }
        if chunkedReviewRunning, let reviewProgress {
            footerBeforeReview = footer.stringValue
            footer.stringValue = reviewProgress
        }
        panel.title = String(localized: "Ask Cedric — \(tab.doc.displayName)")
        render()
        updateButtons()
        // Opening (or a check refreshing the panel) catches cards up. Typing
        // does not come through here.
        refreshCards()
    }

    /// Keep the footer on the resolved engine, including an auto-picked server model.
    private func showEngineTitle(_ engine: any OwlChatEngine) {
        if AskCedricEngine.fakeDelay != nil {
            footer.stringValue = String(localized: "On this Mac · test engine")
        } else if engine is OnlineChatEngine {
            footer.stringValue = String(localized: "Online · \(engine.title)")
        } else {
            let place = engine.usesServer ? (AskCedricEngine.settings()?.baseURL.host ?? String(localized: "this Mac")) : String(localized: "this Mac")
            footer.stringValue = String(localized: "On \(place) · \(engine.title)")
        }
        if chunkedReviewRunning, let reviewProgress {
            footerBeforeReview = footer.stringValue
            footer.stringValue = reviewProgress
        }
    }

    private var isProse: Bool {
        guard let tab else { return false }
        if let p = tab.grammar.lastSawProse { return p }
        return tab.doc.language == .plain || tab.doc.language == .markdown
    }

    private func updateButtons() {
        // Asking again while an answer runs cancels it (`ask`): Ask, the
        // field and the actions stay on; Stop shows beside them.
        sendButton.isHidden = false
        stopButton.isHidden = !running
        if !running { stopButton.title = String(localized: "Stop") }
        for b in actionButtons.values { b.isEnabled = true }
        input.isEnabled = true
    }

    var selectedScope: OwlChatScope {
        (scopePopup.selectedItem?.representedObject as? String).flatMap(OwlChatScope.init(rawValue:)) ?? .wholeDocument
    }

    func selectScope(_ s: OwlChatScope) {
        if let i = scopes.firstIndex(of: s) { scopePopup.selectItem(at: i); pickedScope = s; readScopeLabel = nil }
    }

    /// The scope the user picked from the menu (nil: the default).
    private var pickedScope: OwlChatScope?

    @objc private func scopeChanged(_ sender: Any?) { pickedScope = selectedScope; readScopeLabel = nil }

    // MARK: Transcript

    private func attributed(_ e: OwlChatEntry, index: Int? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
        let quiet: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor]
        switch e.role {
        case .user:
            out.append(NSAttributedString(string: String(localized: "You") + "\n", attributes: label))
            out.append(NSAttributedString(string: e.text + "\n\n", attributes: body))
        case .owl:
            out.append(NSAttributedString(string: String(localized: "Cedric") + "\n", attributes: label))
            out.append(NSAttributedString(string: OwlCitations.displayText(e.text), attributes: body))
            if !e.sections.isEmpty, let index {
                // The combined answer first; the parts' notes below, collapsed.
                let open = expandedSections.contains(index)
                let title = (open ? "▾ " : "▸ ") + OwlChatSection.disclosureTitle(count: e.sections.count)
                var link = label
                link[.link] = URL(string: "\(Self.sectionsLinkScheme)://\(index)")
                out.append(NSAttributedString(string: "\n\n", attributes: body))
                out.append(NSAttributedString(string: title, attributes: link))
                if open {
                    let note: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
                    for sec in e.sections {
                        out.append(NSAttributedString(string: "\n\n" + sec.title + "\n", attributes: label))
                        out.append(NSAttributedString(string: OwlCitations.displayText(sec.text), attributes: note))
                    }
                }
            }
            out.append(NSAttributedString(string: "\n\n", attributes: body))
        case .tool, .note:
            out.append(NSAttributedString(string: e.text + "\n", attributes: quiet))
        case .scan:
            out.append(NSAttributedString(string: String(localized: "Offline scan (no AI)") + "\n", attributes: label))
            let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]
            let code: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.labelColor]
            for run in ScriptSafety.displayRuns(e.text) {
                out.append(NSAttributedString(string: run.text, attributes: run.isCode ? code : text))
            }
            out.append(NSAttributedString(string: "\n\n", attributes: text))
        }
        return out
    }

    private var whereItGoes: String {
        guard AskCedricEngine.isOnline, let s = AskCedricEngine.settings() else {
            return String(localized: "Nothing leaves this Mac or your network.")
        }
        return String(localized: "What you ask goes to \(s.online.company(at: s.baseURL)), an online service. Cedric looks for private info in it first.")
    }

    private func render() {
        guard let id = docID, let storage = transcript.textStorage else { return }
        let all = NSMutableAttributedString()
        let h = OwlChatStore.shared.history(id)
        if h.isEmpty {
            all.append(NSAttributedString(string: String(localized: "Ask a question, or pick a quick action. Cedric starts with what the chip above says. If the model can use tools, Cedric can also look up other lines, listed below as ‘Looked at lines…’.") + " " + whereItGoes + "\n",
                                          attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        for (index, entry) in h.enumerated() {
            if index == h.count - 1, entry.role == .owl, entry.text.isEmpty, running, typingIndicatorActive {
                all.append(attributed(OwlChatEntry(role: .owl, text: waitingLabel)))
            } else {
                all.append(attributed(entry, index: index))
            }
        }
        transcript.setAccessibilityLabel(typingIndicatorActive
            ? String(localized: "Cedric is writing")
            : String(localized: "Conversation"))
        storage.setAttributedString(all)
        transcript.setAccessibilityHelp(h.contains { !$0.sections.isEmpty }
            ? String(localized: "Press Return to show or hide the section notes.") : nil)
        transcript.scrollToEndOfDocument(nil)
    }

    /// The transcript's text (checks).
    var transcriptText: String { transcript.string }

    /// Opens or closes the section notes under history entry `index`.
    func toggleSectionNotes(_ index: Int) {
        if expandedSections.contains(index) { expandedSections.remove(index) } else { expandedSections.insert(index) }
        render()
        // `render` shows the end, as for a new answer: go back to the notes that were opened or closed.
        guard let link = notesLinks().last(where: { $0.index == index }) else { return }
        transcript.setSelectedRange(NSRange(location: link.range.location, length: 0))
        transcript.scrollRangeToVisible(link.range)
    }

    /// The "Section notes" lines in the transcript, top to bottom.
    private func notesLinks() -> [(index: Int, range: NSRange)] {
        guard let storage = transcript.textStorage else { return [] }
        var out: [(index: Int, range: NSRange)] = []
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let url = value as? URL, url.scheme == Self.sectionsLinkScheme, let i = url.host.flatMap(Int.init) else { return }
            out.append((i, range))
        }
        return out
    }

    /// Return or Space in the transcript: the notes on the caret's line, else the last answer's. A link in a text
    /// that can't be edited is out of the keyboard's reach (astra-724).
    private func toggleNotesAtCaret() -> Bool {
        let links = notesLinks(), caret = transcript.selectedRange().location
        guard let link = links.first(where: { NSLocationInRange(caret, $0.range) }) ?? links.last else { return false }
        toggleSectionNotes(link.index)
        return true
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        if let url, url.scheme == Self.sectionsLinkScheme, let index = url.host.flatMap(Int.init) {
            toggleSectionNotes(index)
            return true
        }
        // Any other link in the transcript is the model's: it is opened only if the decision says so.
        return true
    }

    // MARK: Asking

    @objc func quickAction(_ sender: NSButton) {
        guard sender.tag < OwlQuickAction.allCases.count else { return }
        let a = OwlQuickAction.allCases[sender.tag]
        switch a {
        case .scriptSafety: checkScriptSafety()
        case .explainLine: explainLine()
        default: ask(question: sender.title, action: a)
        }
    }

    /// Explain Line: the selection, or the caret's whole line.
    func explainLine() {
        guard let tab else { return }
        let tv = tab.textView
        var sel = tv.selectedRange()
        let ns = tv.string as NSString
        if sel.length == 0 {
            let line = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            var len = line.length
            while len > 0, [10, 13].contains(Int(ns.character(at: line.location + len - 1))) { len -= 1 }
            guard len > 0 else { NSSound.beep(); return }
            sel = NSRange(location: line.location, length: len)
        }
        let title = actionButtons[.explainLine]?.title ?? OwlQuickAction.explainLine.title(prose: false)
        ask(question: title, action: .explainLine, selection: sel, scope: .selection)
    }

    /// The offline findings of the last script check (checks).
    private(set) var lastScan: [ScriptSafety.Finding]?
    /// The last script check's scan stopped at `ScriptSafety.maxLines` (checks).
    private(set) var lastScanTruncated = false
    /// The running script check's forced verdict, for an answer cut short.
    private var forcedVerdict: ScriptVerdict.Reason?
    /// The running script check's answer, clamped as it streams in.
    private var verdictStream: ScriptVerdictStream?
    /// This answer is about a script: "safe" claims are rewritten (`OwlChatRequest.safeClaimGuard`).
    private var safeClaimGuard: ScriptVerdict.Guard?
    /// What of the streamed answer the transcript shows now (script check).
    private var shownAnswer = ""
    /// Every text the script check's answer showed while streaming (checks).
    private(set) var streamedRenders: [String] = []

    /// Check for Risks: the offline scan first (no AI; works on any Mac),
    /// then, with Ask Cedric on and an engine ready, the model's review of
    /// the whole script (or a centred window) with the findings attached.
    /// The verdict is never "safe" (`ScriptVerdict`), and is "Don't run
    /// it" after a high finding or a partial review.
    func checkScriptSafety() {
        guard let tab, docID != nil else { return }
        // Over the auto-review cap: only once the user confirmed.
        guard !tab.autoReviewCapped || tab.autoReviewAskConfirmed else {
            tab.confirmAskingCedric(over: panel, wholeFile: true) { [weak self] in self?.checkScriptSafety() }
            return
        }
        guard let id = docID else { return }
        // A new question cancels the one running.
        if running { abandon() }
        let text = tab.textView.string
        let language = tab.doc.language
        discardProposal(nil)
        let question = String(localized: "Check this script for risks.")
        OwlChatStore.shared.append(OwlChatEntry(role: .user, text: question), to: id)
        render()
        running = true
        // This turn has streamed nothing yet: the previous answer's text must not come back as its Stop note (astra F7).
        streamed = ""
        pendingText = ""
        verdictStream = nil
        updateButtons()
        lifecycle.start { [weak self] ticket in
            let report = await Task.detached(priority: .userInitiated) { ScriptSafety.check(text, language: language) }.value
            guard let self, self.lifecycle.isCurrent(ticket), let id = self.docID else { return }
            self.lifecycle.finished(ticket)
            self.running = false
            self.lastScan = report.findings
            self.lastScanTruncated = report.truncated
            let summary = ScriptSafety.summary(report)
            OwlChatStore.shared.append(OwlChatEntry(role: .scan, text: summary), to: id)
            if Settings.shared.owlChat, AskCedricEngine.isAvailable {
                self.selectScope(.wholeDocument)
                self.ask(question: question, action: .scriptSafety, scope: .wholeDocument,
                         scan: report.findings.isEmpty && !report.truncated ? nil : summary,
                         scanHasHigh: report.hasHigh, scanTruncated: report.truncated, showQuestion: false)
            } else {
                var note = String(localized: "No AI engine is set up, so this is the offline scan only: it flags risky patterns, it can’t prove a script is harmless.")
                if let reason = ScriptVerdict.forcedReason(scanHasHigh: report.hasHigh, truncated: report.truncated) {
                    note += "\n" + reason.note + "\nVerdict: " + ScriptVerdict.forcedDontRun + "."
                }
                OwlChatStore.shared.append(OwlChatEntry(role: .note, text: note), to: id)
                self.render()
                self.updateButtons()
                self.onFinish?(nil)
            }
        }
    }

    /// The Ask Cedric setting (Settings › Ask Cedric).
    private var askEnabled: Bool { Settings.shared.owlChat }

    /// The chip said Selection but nothing is selected any more: ask once
    /// before the whole document goes to the engine. Cancel is the default
    /// (Return, and Escape); only the other button runs `proceed`.
    private func confirmWidening(then proceed: @escaping @MainActor () -> Void) {
        guard panel.attachedSheet == nil else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Ask about the whole document?")
        alert.informativeText = String(localized: "The scope was Selection, but nothing is selected now. Nothing has been sent. Cedric can see the whole document instead, or you can cancel and select the text first.")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        let ask = alert.addButton(withTitle: String(localized: "Ask About Whole Document"))
        cancel.keyEquivalent = "\r"
        ask.keyEquivalent = ""
        alert.escapePresses(cancel)
        alert.beginSheetModal(for: panel) { response in
            MainActor.assumeIsolated {
                if response == .alertSecondButtonReturn { proceed() }
            }
        }
    }

    /// Private info in what is about to go to an online service: Hide and Send (Return), Cancel (Escape), or
    /// Send Anyway, which takes a click. Stop, a new question or closing the panel ends the sheet as Cancel.
    private func reviewPrivateInfo(_ r: OnlineReview) async -> OnlineReview.Choice {
        guard panel.isVisible, panel.attachedSheet == nil, !Task.isCancelled else { return .cancel }
        let alert = NSAlert()
        alert.messageText = r.title
        alert.informativeText = r.message()
        if r.canHide { alert.addButton(withTitle: String(localized: "Hide and Send")) }
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        let send = alert.addButton(withTitle: r.sendTitle)
        cancel.keyEquivalent = "\u{1b}"
        send.keyEquivalent = ""
        let panel = self.panel, sheet = alert.window
        let response = await withTaskCancellationHandler {
            await alert.beginSheetModal(for: panel)
        } onCancel: {
            DispatchQueue.main.async { MainActor.assumeIsolated { if panel.attachedSheet === sheet { panel.endSheet(sheet, returnCode: .cancel) } } }
        }
        switch response {
        case .alertFirstButtonReturn: return r.canHide ? .hide : .cancel
        case .alertSecondButtonReturn: return r.canHide ? .cancel : .sendAnyway
        case .alertThirdButtonReturn: return .sendAnyway
        default: return .cancel
        }
    }

    /// Ask Cedric is off: say so in the transcript; nothing was sent.
    private func refuseAskOff() {
        guard let id = docID else { return }
        OwlChatStore.shared.append(OwlChatEntry(role: .note, text: String(localized: "Ask Cedric is turned off, so nothing was sent. Turn it on in Settings to ask questions.")), to: id)
        render()
    }

    @objc func send(_ sender: Any?) {
        let q = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        // A spelling request goes to the offline Fix Typos (OwlSpellingRoute.swift).
        let spelling = OwlSpellingIntent.isSpellingRequest(q)
        // With Ask Cedric off, nothing is sent; the typed question stays in the field.
        if !spelling, !askEnabled { refuseAskOff(); return }
        input.stringValue = ""
        if spelling, let tab, let id = docID {
            // Like ask(): a new request stops the running one first, or its
            // finish() would replace this Fix Typos note and show its cards.
            if running { abandon() }
            routeToFixTypos(q, tab: tab, id: id)
            render()
            return
        }
        ask(question: q, action: nil)
    }

    func snapshot() -> OwlDocumentSnapshot {
        guard let tab else { return OwlDocumentSnapshot(text: "", generation: 0) }
        let tv = tab.textView
        return OwlDocumentSnapshot(text: tv.string, generation: tab.doc.changeCount, selection: tv.selectedRange(),
                                   visible: tv.visibleCharacterRange, fileName: tab.doc.fileURL?.lastPathComponent,
                                   language: tab.doc.language.rawValue,
                                   // For check_document: the owl's facts and the grammar checker's findings now.
                                   facts: tab.owlFacts(wholeDocument: true), grammar: tab.grammar.issues)
    }

    /// `selection` and `scope` override the document's and the chip's;
    /// `scan` is the script check's findings.
    func ask(question: String, action: OwlQuickAction?, selection: NSRange? = nil, scope forced: OwlChatScope? = nil,
             scan: String? = nil, scanHasHigh: Bool = false, scanTruncated: Bool = false, showQuestion: Bool = true,
             inline: Bool = false, wideningConfirmed: Bool = false) {
        guard let tab, docID != nil else { return }
        // Every way in (typed question, quick action, Ask Again, script check)
        // ends here. With Ask Cedric off, nothing is sent (astra-229). A
        // Selection request with nothing selected any more is never widened
        // to the whole document unasked (astra-228): the user is asked first.
        let hasSelection = (selection ?? tab.textView.selectedRange()).length > 0
        let scope: OwlChatScope
        switch OwlAskGate.decide(askEnabled: askEnabled, scope: forced ?? selectedScope, hasSelection: hasSelection,
                                 inline: inline, wideningConfirmed: wideningConfirmed) {
        case .refuseAskOff:
            refuseAskOff()
            return
        case .confirmWiden:
            confirmWidening { [weak self] in
                self?.ask(question: question, action: action, selection: selection, scope: forced, scan: scan,
                          scanHasHigh: scanHasHigh, scanTruncated: scanTruncated, showQuestion: showQuestion, inline: inline,
                          wideningConfirmed: true)
            }
            return
        case .send(let s):
            scope = s
        }
        // Over the auto-review cap: asked for, so it may run, once the
        // user has confirmed (the size, and that auto-review is off). The
        // whole-file chunked review starts only from here.
        guard !tab.autoReviewCapped || tab.autoReviewAskConfirmed else {
            tab.confirmAskingCedric(over: panel, wholeFile: scope == .wholeDocument) { [weak self] in
                self?.ask(question: question, action: action, selection: selection, scope: forced, scan: scan,
                          scanHasHigh: scanHasHigh, scanTruncated: scanTruncated, showQuestion: showQuestion, inline: inline,
                          wideningConfirmed: wideningConfirmed)
            }
            return
        }
        // A new question cancels the one running (and its engine
        // request) before it starts; the user needn't press Stop first.
        if running { abandon() }
        guard let id = docID else { return }
        discardProposal(nil)
        forcedVerdict = nil
        verdictStream = nil
        safeClaimGuard = nil
        shownAnswer = ""
        streamedRenders = []
        pendingInlineNote = nil
        chunkedReviewRunning = false
        footerBeforeReview = nil
        reviewProgress = nil
        reviewScopeLabel = nil
        readScopeLabel = nil
        var snap = snapshot()
        if let selection {
            snap = OwlDocumentSnapshot(text: snap.text, generation: snap.generation, selection: selection, visible: snap.visible,
                                       fileName: snap.fileName, language: snap.language, facts: snap.facts, grammar: snap.grammar)
        }
        let originalSelection = inline ? snap.selection : nil
        let originalSelectionText = originalSelection.map(snap.substring)
        lastRequest = (question, action, inline, originalSelection, originalSelectionText)
        let prose = isProse
        var history = OwlChatStore.shared.history(id)
        if !showQuestion, history.last?.role == .scan { history.removeLast() }
        if !showQuestion, history.last?.role == .user { history.removeLast() }
        if showQuestion { OwlChatStore.shared.append(OwlChatEntry(role: .user, text: question), to: id) }
        OwlChatStore.shared.append(OwlChatEntry(role: .owl, text: ""), to: id)
        let subject = OwlChatSubject(snap, scope: scope)
        OwlChatStore.shared.markLast(about: subject, in: id)
        running = true
        startTypingIndicator()
        render()
        tab.contextBar?.refreshStates()
        asks += 1
        askBufferReplacements = tab.doc.bufferReplacements
        streamed = ""
        flushes = 0
        updateButtons()
        tab.owl?.chatCue(.asked)
        // The user asked: this request may load the built-in model
        // (BuiltInLoadIntent). Everything it starts inherits that.
        let online = OnlineAsk { @MainActor [weak self] in await self?.reviewPrivateInfo($0) ?? .cancel }
        BuiltInLoad.$intent.withValue(.userAsked) { OnlineAsk.$current.withValue(online) { lifecycle.start { @MainActor [weak self, snap, history] ticket in
            guard let self, self.lifecycle.isCurrent(ticket) else { return }
            let made = await OwlAskTurnGate.makeEngine(settings: { AskCedricEngine.settings() },
                                                       make: { await OwlChatStore.shared.engine() })
            guard let engine = made.engine?.fitted(to: snap.text) else {
                if let s = AskCedricEngine.settings(), await OwlChatEngines.needsModelChoice(settings: s) {
                    if s.backend == .online {
                        self.finish(ticket, nil, error: String(localized: "No model is chosen for the online service. Choose one in Cedric › Cedric AI Settings…"))
                        return
                    }
                    self.finish(ticket, nil, error: String(localized: "Your server has no model that Cedric picks on his own. Choose one in Cedric › Cedric AI Settings…"))
                    return
                }
                self.finish(ticket, nil, error: String(localized: "No AI engine is ready. Set one up in Cedric › Cedric AI Settings…"))
                return
            }
            // Abandoned (a newer question, Stop, closed) while the engine was made.
            guard self.lifecycle.isCurrent(ticket) else { return }
            self.showEngineTitle(engine)
            if let id = self.docID { OwlChatStore.shared.retagLast(engine.destination, in: id) }
            let tools = OwlChatStore.shared.useTools(engine)
            if inline, action == .rewrite, (!tools || !OwlChatStore.shared.gate.allowsTools(engine.scoreKey)) {
                self.finish(ticket, nil, error: String(localized: "This model is not enabled for proposed edits."))
                return
            }
            var requestSnapshot = snap
            var inlineClip: OwlInlineAssist.SelectionClip?
            // An SVG may offer describe_image even when the selected action
            // otherwise has no tools.
            let picture = OwlPicture.isPicture(fileName: snap.fileName)
                ? SVGPictureSource(text: snap.text) : nil
            // The chip can still say Selection after the user has clicked away: that ends in the error below
            // (the chip stays, the user chooses again), never in a silent switch to the whole document.
            let usedScope = scope
            // Read now: a new check could finish while the document is read.
            let scanFindings = action == .scriptSafety ? self.lastScan : nil
            // Each pass reads the whole document, so not on the main thread (fable-08).
            let built = await OwlAskPrep.offMain {
                OwlChatRequest.documentContext(snap, scope: usedScope, engineBudget: engine.contextBudget,
                                               history: history, question: question, action: action,
                                               tools: tools, server: engine.usesServer, prose: prose,
                                               imageSource: picture, scan: scan, inline: inline)
            }
            guard self.lifecycle.isCurrent(ticket) else { return }
            guard let ctx = built else {
                self.finish(ticket, nil, error: String(localized: "The selected text is no longer available."))
                return
            }
            if let index = self.scopes.firstIndex(of: usedScope) {
                // Labelled below, once it is known whether it is read in parts
                // (never "trimmed to fit" for a whole-document review).
                self.scopePopup.selectItem(at: index)
            }
            if inline, let action {
                let budgetRequest = OwlChatRequest(question: question, action: action, context: ctx, snapshot: snap,
                                                   history: history, useTools: tools, prose: prose, scan: scan,
                                                   scanHasHigh: scanHasHigh, scanTruncated: scanTruncated, imageSource: picture)
                let additions = await OwlAskPrep.offMain { budgetRequest.contextAdditions(engineBudget: engine.contextBudget) }
                guard self.lifecycle.isCurrent(ticket) else { return }
                let promptTools = !OwlTools.specs(budgetRequest.tools).isEmpty
                let system = OwlPrompts.chatSystem(toolsOn: promptTools, server: engine.usesServer,
                                                   digest: additions.digest != nil, checks: additions.checks != nil,
                                                   canEdit: budgetRequest.tools.contains(.proposeEdit),
                                                   partial: budgetRequest.contextIsPartial)
                let wrapper = OwlInlineAssist.instruction(action: action, selection: "", prose: prose,
                                                          toolsOn: tools, context: ctx)
                let room = OwlInlineAssist.remainingBudget(engineBudget: engine.contextBudget,
                                                           numberedContext: ctx.numbered, instructionWrapper: wrapper,
                                                           systemPrompt: system, history: budgetRequest.history,
                                                           digestReservation: additions.digestReservation)
                let clip = OwlInlineAssist.clip(snap.substring(snap.selection), budget: room)
                inlineClip = clip
                pendingInlineNote = clip.note
                requestSnapshot = OwlDocumentSnapshot(text: snap.text, generation: snap.generation,
                                                      selection: NSRange(location: snap.selection.location,
                                                                         length: (clip.text as NSString).length),
                                                      visible: snap.visible, fileName: snap.fileName, language: snap.language,
                                                      facts: snap.facts, grammar: snap.grammar)
                if clip.text.isEmpty {
                    self.finish(ticket, nil, error: String(localized: "There isn’t enough room in this model’s context for the selected text."))
                    return
                }
            }
            self.lastUsedTools = tools
            var req = OwlChatRequest(question: question, action: action, context: ctx, snapshot: requestSnapshot,
                                     history: history, useTools: tools, prose: prose, scan: scan,
                                     scanHasHigh: scanHasHigh, scanTruncated: scanTruncated, imageSource: picture,
                                     inlineSelection: inline ? inlineClip?.text : nil,
                                     inlineSelectionNote: inlineClip?.note, subject: subject)
            req.scanFindings = scanFindings
            req.askGate = Self.askGate(startedWith: made.started)
            let asked = req
            let planned = await OwlAskPrep.offMain { OwlChunkedReviewRunner.plan(asked, engine: engine) }
            guard self.lifecycle.isCurrent(ticket), !Task.isCancelled else { return }
            if let plan = planned {
                self.chunkedReviewRunning = true
                self.footerBeforeReview = self.footer.stringValue
                if let index = self.scopes.firstIndex(of: usedScope) {
                    // Every line is in some part: "Whole document (282 lines)".
                    let label = OwlChunkedReview.label(plan)
                    self.reviewScopeLabel = label
                    self.scopePopup.item(at: index)?.title = label
                }
                let total = plan.totalLines
                let result = await OwlChunkedReviewRunner.runConfirmed(req, plan: plan, engine: engine, model: engine.scoreKey,
                                                                       describeError: Self.describe, stage: { [weak self] stage in
                    let progress = stage.progress(totalLines: total)
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        guard let self, self.lifecycle.isCurrent(ticket), self.chunkedReviewRunning else { return }
                        self.reviewProgress = progress
                        self.footer.stringValue = progress
                    } }
                }, confirm: { @MainActor preflight in
                    guard self.lifecycle.isCurrent(ticket), !Task.isCancelled, self.panel.attachedSheet == nil else { return false }
                    let alert = NSAlert()
                    alert.messageText = preflight.message
                    // Escape is Cancel; Continue has no key: it takes a deliberate click.
                    alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
                    alert.addButton(withTitle: String(localized: "Continue")).keyEquivalent = ""
                    return await withCheckedContinuation { continuation in
                        alert.beginSheetModal(for: self.panel) { response in
                            continuation.resume(returning: response == .alertSecondButtonReturn)
                        }
                    }
                }) { _, _ in }
                guard let result else {
                    self.finish(ticket, nil, error: String(localized: "Canceled; nothing was sent."))
                    return
                }
                if !result.stopped, result.error == nil, plan.parts.count <= OwlChunkedReviewRunner.maxParts {
                    self.readScopeLabel = OwlChunkedReview.readLabel(plan)
                    self.readScopeGeneration = req.snapshot.generation
                }
                // Stop after the run returned but before this resumed: the
                // combined answer is not published as finished; the notes stay.
                if !result.stopped, result.error == nil, let why = req.askGate?.stopReason() {
                    self.finish(ticket, nil, error: why)   // the server moved during the last part (astra F2)
                    return
                }
                let shown = result.published(cancelled: Task.isCancelled)
                self.finish(ticket, shown.outcome, error: nil, stopped: shown.stopped, failed: shown.error != nil)
                return
            }
            if OwlChunkedReviewRunner.eligible(req) {
                req = await OwlAskPrep.offMain { OwlChunkedReviewRunner.wholeRequest(asked) }
                guard self.lifecycle.isCurrent(ticket) else { return }
            }
            if let index = self.scopes.firstIndex(of: usedScope) { self.scopePopup.item(at: index)?.title = req.context.label }
            self.forcedVerdict = req.forcedVerdict
            // Any answer about a script: clamped before it shows (ScriptVerdictStream).
            self.safeClaimGuard = req.safeClaimGuard
            if let mode = req.safeClaimGuard { self.verdictStream = ScriptVerdictStream(forced: req.forcedVerdict, guard: mode) }
            do {
                let outcome = try await OwlChatRunner.run(req, engine: engine, model: engine.scoreKey) { [weak self] ev in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(ev, ticket) } }
                }
                // The server may have moved while the last answer was coming: it is not shown as an answer then (astra F2).
                let moved = req.askGate?.stopReason()
                // Events queued before this point are delivered first.
                DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(ticket, moved == nil ? outcome : nil, error: moved) } }
            } catch is CancellationError {
                self.finish(ticket, nil, error: String(localized: "Stopped."))
            } catch LocalAIError.cancelled {
                self.finish(ticket, nil, error: String(localized: "Stopped."))
            } catch BuiltInError.cancelled {
                self.finish(ticket, nil, error: String(localized: "Stopped."))
            } catch {
                // A cut-off, limit-stopped or server-error stream keeps what arrived, marked by the error (astra F1).
                self.finish(ticket, nil, error: Self.describe(error), cutOff: AIResultCurrency.keepsPartial(for: error))
            }
        } } }
    }

    /// Asked before every POST of an Ask turn (astra-833): Ask Cedric still on, and the saved server still the one it began with.
    static func askGate(startedWith started: LocalAISettings?) -> OwlAskTurnGate? {
        guard let started else { return nil }
        let off = String(localized: "Stopped: Ask Cedric was turned off.")
        if AskCedricEngine.fakeDelay != nil { return OwlAskTurnGate { Settings.askCedricOffNow ? off : nil } }
        let env = DevEnvironment.values
        let suite = env["CEDRIC_AI_DEFAULTS"]
        let enabled = env["CEDRIC_AI"].map { $0 == "1" }
        let url = env["CEDRIC_AI_URL"].flatMap(LocalAISettings.parseEndpoint)
        return OwlAskTurnGate.forSaved(
            started: started, askAllowed: { !Settings.askCedricOffNow },
            saved: {
                var s = LocalAISettings.load(from: Self.askDefaults(suite))
                if let enabled { s.enabled = enabled }
                if let url { s.backend = .custom; s.baseURL = url }
                return s
            },
            appleAvailable: { AppleChatEngine.isAvailable },
            builtInInstalled: { !BuiltInEngine().installedModels.isEmpty },
            hasConsent: { LocalAISettings.hasServerConsent(for: $0, in: Self.askDefaults(suite)) })
    }

    /// The AI settings' defaults, from any thread (the gate reads them as it is asked).
    nonisolated static func askDefaults(_ suite: String?) -> UserDefaults {
        suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// Ask Cedric was unticked: an answer still coming stops now, before anything more is sent.
    private func askSettingChanged() {
        guard running, Settings.askCedricOffNow else { return }
        lifecycle.cancel()
        finish(nil, error: String(localized: "Stopped: Ask Cedric was turned off."), stopped: true)
    }

    nonisolated static func describe(_ e: Error) -> String {
        switch e {
        case LocalAIError.timedOut: return String(localized: "The model took too long to answer.")
        case LocalAIError.cutOff: return String(localized: "The answer was cut off before it finished.")
        case LocalAIError.cutAtLimit: return String(localized: "The answer was cut off at the model’s length limit.")
        case LocalAIError.serverError(let m):
            return m.isEmpty ? String(localized: "The AI server reported an error.") : String(localized: "The AI server reported an error: \(m)")
        case LocalAIError.badToolCall: return String(localized: "The model sent a tool call Owlink could not read, so nothing was run.")
        case LocalAIError.endpointNotLocal: return String(localized: "The AI address isn’t on this Mac or the local network.")
        case let stopped as OwlAskStopped: return stopped.reason
        case let online as OnlineAIError: return online.message
        case LocalAIError.http(404): return String(localized: "The AI server couldn’t find the model it was asked for (404). Check the address and the model in Cedric › Cedric AI Settings…")
        case LocalAIError.redirectRefused(true): return String(localized: "The AI server redirects from https to http, so Owlink didn’t send your text on. Check the server’s address.")
        case LocalAIError.redirectRefused(false): return String(localized: "The AI server redirects to another address, so Owlink didn’t send your text on. Check the server’s address.")
        case LocalAIError.http(let c): return String(localized: "The AI server answered with an error (\(c)).")
        case BuiltInError.promptTooLong: return String(localized: "Too much text for this model: select less and ask again.")
        case BuiltInError.notInstalled: return String(localized: "No model downloaded yet: download one in Settings › Cedric.")
        case BuiltInError.loadTimedOut: return String(localized: "The built-in model didn’t finish loading. Automatic AI is off for now; ask again to retry once, or restart Owlink.")
        case BuiltInError.stillLoading: return String(localized: "The built-in model didn’t finish loading in time and is still busy with that load. Try again in a little while, or restart Owlink.")
        case BuiltInError.unhealthy: return String(localized: "The built-in model didn’t finish loading earlier, and the one retry didn’t work either. Restart Owlink to try it again.")
        case BuiltInError.automaticLoadNotAllowed: return String(localized: "The built-in model isn’t loaded yet: ask again.")
        default: return String(localized: "Something went wrong: \(String(String(describing: e).prefix(160)))")
        }
    }

    /// An event from request `ticket`: dropped once that request was
    /// cancelled or replaced (nothing of it reaches the next question).
    private func handle(_ ev: OwlChatEvent, _ ticket: OwlAskLifecycle.Ticket) {
        guard running, lifecycle.isCurrent(ticket), let id = docID else { return }
        switch ev {
        case .text(let t):
            tab?.owl?.chatCue(.streaming)
            let firstText = typingIndicatorActive && !t.isEmpty
            if firstText { stopTypingIndicator() }
            pendingText += t
            if firstText {
                flush()
                return
            }
            if flushTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 30, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.flush() }
                }
                RunLoop.main.add(timer, forMode: .common)
                flushTimer = timer
            }
        case .tool(let name, let summary):
            flush()
            if name == .searchDocument || name == .getLines || name == .getOutline { waitingSearching = true }
            // Above the answer being written.
            OwlChatStore.shared.insertBeforeLast(OwlChatEntry(role: .tool, text: "· " + summary), in: id)
            render()
            if name == .searchDocument { tab?.owl?.chatCue(.searching) }
        case .proposal:
            tab?.owl?.chatCue(.proposing)
        case .phase(let p):
            tab?.owl?.chatCue(p == .thinking ? .asked : p == .searching ? .searching : .streaming)
        }
    }

    /// Streamed text into the last (Cedric) entry and the transcript's end.
    private func flush() {
        flushTimer?.invalidate()
        flushTimer = nil
        guard !pendingText.isEmpty, let id = docID else { return }
        let t = pendingText
        pendingText = ""
        streamed += t
        flushes += 1
        if var vs = verdictStream {
            // About a script: clamped before it shows (ScriptVerdictStream).
            let shown = vs.append(t)
            verdictStream = vs
            streamedRenders.append(shown)
            OwlChatStore.shared.replaceLast(OwlChatEntry(role: .owl, text: shown), in: id)
            if let storage = transcript.textStorage, storage.length >= 2 + (shownAnswer as NSString).length {
                let old = (shownAnswer as NSString).length
                storage.replaceCharacters(in: NSRange(location: storage.length - 2 - old, length: old),
                                          with: NSAttributedString(string: shown, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]))
                transcript.scrollToEndOfDocument(nil)
            }
            shownAnswer = shown
            return
        }
        OwlChatStore.shared.replaceLast(OwlChatEntry(role: .owl, text: streamed), in: id)
        // Before the trailing "\n\n" of the last entry.
        if let storage = transcript.textStorage, storage.length >= 2 {
            storage.insert(NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]),
                           at: storage.length - 2)
            transcript.scrollToEndOfDocument(nil)
        }
    }

    /// What shows in place of the answer until its first word: "Processing
    /// prompt… 12 s", never a bare "…" (a whole file's prefill on the
    /// built-in engine can take minutes).
    var waitingLabel: String {
        OwlAskWaiting.label(elapsed: lifecycle.elapsed(), searching: waitingSearching)
    }

    private func startTypingIndicator() {
        stopTypingIndicator(renderAfter: false)
        typingIndicatorActive = true
        waitingSearching = false
        typingDots = waitingLabel
        startElapsedTimer()
    }

    /// Once a second while a request runs: the waiting label's time, then
    /// (once text streams) Stop's.
    private func startElapsedTimer() {
        typingTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                if self.typingIndicatorActive {
                    let label = self.waitingLabel
                    guard label != self.typingDots else { return }
                    self.typingDots = label
                    self.render()
                } else {
                    let title = OwlAskWaiting.stopTitle(elapsed: self.lifecycle.elapsed())
                    if self.stopButton.title != title { self.stopButton.title = title }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        typingTimer = timer
    }

    private func stopTypingIndicator(renderAfter: Bool = true) {
        guard typingIndicatorActive else {
            if !running { typingTimer?.invalidate(); typingTimer = nil }
            return
        }
        typingIndicatorActive = false
        transcript.setAccessibilityLabel(String(localized: "Conversation"))
        if renderAfter { render() }
    }

    /// A flush timer or a request is pending (checks: none once closed).
    var hasTimers: Bool { flushTimer != nil || typingTimer != nil || lifecycle.isRunning }

    /// Times streamed text reached the transcript during this answer (checks).
    private(set) var flushes = 0
    /// Characters of answer shown so far (checks: streaming arrives in steps).
    var streamedCount: Int { streamed.count }

    /// The keyboard is on something in the panel other than the question and Stop.
    private var isReadingElsewhere: Bool {
        guard let view = panel.firstResponder as? NSView, view.window === panel, !view.isHiddenOrHasHiddenAncestor else { return false }
        return view !== input && view !== input.currentEditor() && view !== stopButton
    }

    /// Request `ticket` ended: only if it is still the panel's request.
    private func finish(_ ticket: OwlAskLifecycle.Ticket, _ outcome: OwlChatOutcome?, error: String?,
                        stopped: Bool = false, failed: Bool = false, cutOff: Bool = false) {
        guard lifecycle.isCurrent(ticket) else { return }
        let cancelled = Task.isCancelled
        lifecycle.finished(ticket)
        finish(outcome, error: error, stopped: stopped || cancelled, failed: failed, cutOff: cutOff)
    }

    /// `cutOff`: the stream ended before its finish marker (astra F1): what arrived stays, marked by the error; no answer.
    private func finish(_ outcome: OwlChatOutcome?, error: String?, stopped: Bool = false, failed: Bool = false, cutOff: Bool = false) {
        guard running else { return }
        let keepsPartial = stopped || cutOff
        var outcome = outcome
        let droppedProposals = !(outcome?.proposals.isEmpty ?? true)
            && !OwlBufferReplacement.proposalsSurvive(startGeneration: askBufferReplacements,
                                                      currentGeneration: tab?.doc.bufferReplacements ?? askBufferReplacements)
        if droppedProposals { outcome?.proposals = [] }
        stopTypingIndicator(renderAfter: false)
        typingTimer?.invalidate()
        typingTimer = nil
        flush()
        running = false
        chunkedReviewRunning = false
        reviewProgress = nil
        reviewScopeLabel = nil
        if let footerBeforeReview { footer.stringValue = footerBeforeReview; self.footerBeforeReview = nil }
        tab?.contextBar?.refreshStates()
        tab?.owl?.chatCue(stopped ? .stopped : failed || outcome == nil ? .failed : .answered)
        lastOutcome = outcome
        var said = ""
        if let id = docID {
            if let outcome {
                // An empty answer falls back to what streamed, guarded the same way.
                var text = OwlChatRunner.storedText(answer: outcome.answer, streamed: streamed, guard: safeClaimGuard, forced: forcedVerdict)
                // Not applied until Apply: the app says so, not the model.
                text = OwlProposalWording.guardClaims(text, proposals: outcome.proposals.count)
                said = OwlChatAnnouncement.text(text, proposals: min(outcome.proposals.count, OwlTools.maxProposals))
                OwlChatStore.shared.replaceLast(OwlChatEntry(role: .owl, text: text, proposals: outcome.proposals,
                                                             sections: outcome.sections), in: id)
                if !outcome.proposals.isEmpty {
                    let shown = min(outcome.proposals.count, OwlTools.maxProposals)
                    OwlChatStore.shared.append(OwlChatEntry(role: .note, text: OwlProposalWording.header(count: shown)), to: id)
                }
            } else if let error {
                // A script check cut short still never reads as "safe".
                let text = AIResultCurrency.failedTurnText(streamed: streamed, error: error, keepsPartial: keepsPartial,
                                                           guard: safeClaimGuard, forced: forcedVerdict)
                said = OwlChatAnnouncement.text(text, proposals: 0)
                // Over the answer being written; a script check stopped
                // during its offline scan has none yet.
                if OwlChatStore.shared.history(id).last?.role == .owl {
                    OwlChatStore.shared.replaceLast(OwlChatEntry(role: .note, text: text), in: id)
                } else {
                    OwlChatStore.shared.append(OwlChatEntry(role: .note, text: text), to: id)
                }
            }
            if droppedProposals { OwlChatStore.shared.append(OwlChatEntry(role: .note, text: OwlBufferReplacement.droppedNote), to: id) }
            if let note = pendingInlineNote {
                OwlChatStore.shared.append(OwlChatEntry(role: .note, text: note), to: id)
                pendingInlineNote = nil
            }
        }
        render()
        updateButtons()
        if let ps = outcome?.proposals, !ps.isEmpty { showProposals(ps) }
        // Back to the question, unless the person has moved on to the answer or a card meanwhile (astra-720).
        if !isReadingElsewhere { panel.makeFirstResponder(input) }
        if !said.isEmpty {
            NSAccessibility.post(element: panel, notification: .announcementRequested,
                                 userInfo: [.announcement: said, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        onFinish?(outcome)
    }

    /// Stop: the request is cancelled (the built-in engine aborts its
    /// prefill or decode). A whole-file review keeps the parts it
    /// finished, so it ends when the runner returns; anything else ends now.
    @objc func stop(_ sender: Any?) {
        guard running else { return }
        if chunkedReviewRunning, lifecycle.isRunning {
            lifecycle.stopWaiting()
            stopTypingIndicator()
            return
        }
        abandon()
    }

    /// Cancels the running request and ends it now ("Stopped."): a new
    /// question, the panel closing, Stop. Nothing it still sends arrives.
    func abandon() {
        guard running else { lifecycle.cancel(); return }
        lifecycle.cancel()
        finish(nil, error: String(localized: "Stopped."), stopped: true)
    }

    // MARK: The proposed edits

    /// A card per proposal (at most `OwlTools.maxProposals`), each with Apply / Skip.
    func showProposals(_ ps: [OwlEditProposal]) {
        removeCards()
        let shown = Array(ps.prefix(OwlTools.maxProposals))
        for (i, p) in shown.enumerated() {
            let c = OwlEditCard(p, index: i, of: shown.count, target: self, apply: #selector(applyCard(_:)),
                                skip: #selector(skipCard(_:)), askAgain: #selector(askAgain(_:)), applyAnyway: #selector(applyAnyway(_:)))
            c.onLayout = { [weak self] in self?.layoutCards() }
            c.translatesAutoresizingMaskIntoConstraints = false
            cardsStack.addArrangedSubview(c)
            c.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
            cards.append(c)
        }
        refreshCards()
        cardsScroll.contentView.scroll(to: .zero)
        panel.recalculateKeyViewLoop()
    }

    /// The scroll view as tall as the cards (a stale note adds a line), at most about two cards.
    private func layoutCards() {
        cardsScroll.isHidden = cards.isEmpty
        cardsStack.layoutSubtreeIfNeeded()
        // Up to about two cards high; more scroll.
        cardsHeight.constant = cards.isEmpty ? 0 : min(cardsStack.fittingSize.height, 250)
    }

    private func removeCards() {
        for c in cards { cardsStack.removeArrangedSubview(c); c.removeFromSuperview() }
        cards = []
        layoutCards()
    }

    /// The tab's buffer was replaced (`setText`). Every card goes, and
    /// a note says why: the proposals were for the previous text. A `.text`
    /// card whose find is still unique would otherwise stay Apply-ready.
    func documentBufferReplaced() {
        let kept = OwlBufferReplacement.kept(cards.map(\.proposal))
        guard kept.count != cards.count else { return }
        removeCards()
        if let id = docID {
            OwlChatStore.shared.append(OwlChatEntry(role: .note, text: OwlBufferReplacement.cardsDroppedNote), to: id)
            render()
        }
    }

    /// Read-only: Apply never applies (a read-only tab, a followed file,
    /// large-document mode, extras paused; on iOS, read mode).
    private var documentIsReadOnly: Bool {
        guard let tab else { return true }
        return OwlEditAccess.readOnly(editable: tab.textView.isEditable, following: tab.tail != nil,
                                      largeDocument: tab.isLargeDocument, extrasPaused: tab.extrasPaused,
                                      unwritableFile: tab.fileReadOnly != nil)
    }

    func state(of p: OwlEditProposal) -> OwlEditProposal.ApplyState {
        guard let tab else { return .stale }
        // Read-only refuses Apply whatever the proposal: no revalidation.
        let readOnly = documentIsReadOnly
        return (readOnly ? p : live(p)).state(text: tab.textView.string as NSString, generation: tab.doc.changeCount,
                                              readOnly: readOnly)
    }

    /// `p` validated against the live document when it changed since the
    /// proposal (OwlEditProposal.revalidated): the card refresh and Apply use it.
    private func live(_ p: OwlEditProposal) -> OwlEditProposal {
        guard let tab else { return p }
        return p.revalidated(text: tab.textView.string as NSString, generation: tab.doc.changeCount,
                             language: tab.doc.language.rawValue, fileName: tab.doc.fileURL?.lastPathComponent,
                             script: JSCSyntaxChecker())
    }

    /// Every card's Apply, against the document as it is now. One search
    /// per distinct find, and none at all when Apply is already refused.
    func refreshCards() {
        guard !cards.isEmpty, let tab else { layoutCards(); return }
        let readOnly = documentIsReadOnly
        let result = OwlEditProposal.refresh(cards.map { readOnly ? $0.proposal : live($0.proposal) },
                                             text: tab.textView.string as NSString,
                                             generation: tab.doc.changeCount, readOnly: readOnly)
        show(result.states, in: tab)
    }

    private func show(_ states: [OwlEditProposal.ApplyState], in tab: EditorWindowController) {
        for (c, s) in zip(cards, states) {
            // The title names where the unique match is now, not where it was proposed.
            if case .ready(let range) = s {
                let span = OwlEditProposal.lineSpan(range, in: tab.lineIndex)
                c.setLocation(first: span.first, last: span.last)
            }
            c.show(s)
        }
        layoutCards()
    }

    /// The first card applies now (checks).
    var isProposalCurrent: Bool {
        guard let p = pending else { return false }
        if case .ready = state(of: p) { return true }
        return false
    }

    private func card(for sender: Any?) -> OwlEditCard? {
        guard let b = sender as? NSButton else { return cards.first }
        return cards.first { $0.applyButton === b || $0.skipButton === b || $0.askAgainButton === b || $0.applyAnywayButton === b }
    }

    @objc private func applyCard(_ sender: Any?) { if let c = card(for: sender) { apply(c) } }
    @objc private func skipCard(_ sender: Any?) { if let c = card(for: sender) { skip(c) } }

    /// Apply Anyway…: Owlink's check refused the edit. Asked once, Cancel the default, then as Apply does: only where
    /// the text still is what the card shows, one undo step.
    @objc private func applyAnyway(_ sender: Any?) {
        guard let c = card(for: sender), case .failsValidation(let why) = state(of: c.proposal), panel.attachedSheet == nil else {
            NSSound.beep(); refreshCards(); return
        }
        let alert = NSAlert()
        alert.messageText = OwlApplyAnyway.title
        alert.informativeText = OwlApplyAnyway.message(why)
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        let anyway = alert.addButton(withTitle: OwlApplyAnyway.confirm)
        cancel.keyEquivalent = "\r"
        anyway.keyEquivalent = ""
        alert.escapePresses(cancel)
        alert.beginSheetModal(for: panel) { [weak self, weak c] response in
            MainActor.assumeIsolated {
                // The card can go meanwhile (a reload, a new question).
                guard response == .alertSecondButtonReturn, let self, let c, self.cards.contains(where: { $0 === c }) else { return }
                self.apply(c, ignoringCheck: true)
            }
        }
    }

    /// Apply the first card (checks).
    @discardableResult
    @objc func applyProposal(_ sender: Any?) -> Bool { cards.first.map { apply($0) } ?? false }

    /// Apply: one undo step, only where the proposal applies now (its text
    /// once in the document); otherwise the card says why and offers Ask Again.
    @discardableResult
    func apply(_ c: OwlEditCard, ignoringCheck: Bool = false) -> Bool {
        guard let tab else { return false }
        // The file may have become read-only since the card was shown.
        tab.recheckWriteAccess()
        let now = ignoringCheck ? c.proposal.ignoringCheck.state(text: tab.textView.string as NSString, generation: tab.doc.changeCount,
                                                                 readOnly: documentIsReadOnly)
            : state(of: c.proposal)
        guard case .ready(let range) = now else {
            c.show(now)
            NSSound.beep()
            return false
        }
        let p = c.proposal
        // Text an input method hasn't confirmed would refuse the edit: it is confirmed as it stands (hunt30-25).
        if tab.textView.hasMarkedText() {
            tab.textView.unmarkText()
            tab.textView.inputContext?.discardMarkedText()
        }
        guard tab.applyFixes([(range, p.insertion)], actionName: Self.editActionName) else { NSSound.beep(); return false }
        let r = NSRange(location: range.location, length: (p.insertion as NSString).length)
        latestChange = .document
        tab.textView.setSelectedRange(r)
        tab.reveal(r)
        remove(c)
        if let id = docID { OwlChatStore.shared.append(OwlChatEntry(role: .note, text: String(localized: "Applied. ⌘Z undoes it.")), to: id) }
        render()
        tab.owl?.chatCue(.applied)
        return true
    }

    func skip(_ c: OwlEditCard) {
        remove(c)
        if let id = docID {
            OwlChatStore.shared.append(OwlChatEntry(role: .note, text: String(localized: "Skipped.")), to: id)
            render()
        }
    }

    private func remove(_ c: OwlEditCard) {
        // The keyboard was on this card's Apply or Skip: it goes back to the question, not nowhere.
        let hadFocus = (panel.firstResponder as? NSView)?.isDescendant(of: c) == true
        cardsStack.removeArrangedSubview(c)
        c.removeFromSuperview()
        cards.removeAll { $0 === c }
        refreshCards()
        if hadFocus { panel.makeFirstResponder(input) }
    }

    /// Escape, anywhere in the panel: stops an answer under way, else closes it.
    private func escape() {
        if running { stop(nil) } else { panel.performClose(nil) }
    }

    /// Every card goes (a new question, Clear); with a sender, a note says so.
    @objc func discardProposal(_ sender: Any?) {
        guard !cards.isEmpty else { return }
        removeCards()
        if sender != nil, let id = docID {
            OwlChatStore.shared.append(OwlChatEntry(role: .note, text: String(localized: "Skipped.")), to: id)
            render()
        }
    }

    @objc func askAgain(_ sender: Any?) {
        guard let r = lastRequest else { return }
        if r.inline {
            guard let tab, let action = r.action else { NSSound.beep(); return }
            guard let range = r.selection, let originalText = r.selectionText,
                  let selection = OwlInlineAssist.askAgainSelection(originalRange: range, originalText: originalText,
                                                                    currentText: tab.textView.string) else {
                NSSound.beep()
                if let id = docID {
                    OwlChatStore.shared.append(OwlChatEntry(role: .note,
                                                            text: String(localized: "The original selection is no longer in the document.")), to: id)
                    render()
                }
                return
            }
            // Use the recovered original selection; do not require the caret to still be over it.
            let enabled = tab.canAskCedric && running != true
            let ready = AskCedricEngine.isAvailable
            let allowed = action == .rewrite
                ? OwlInlineAssist.canRewrite(askEnabled: enabled, engineReady: ready, hasSelection: true,
                                             allowsTools: ready && OwlChatStore.shared.inlineAllowsTools)
                : OwlInlineAssist.canExplain(askEnabled: enabled, engineReady: ready, hasSelection: true)
            guard allowed else { NSSound.beep(); return }
            discardProposal(nil)
            ask(question: r.question, action: action, selection: selection, scope: .selection, inline: true)
            return
        }
        discardProposal(nil)
        ask(question: r.question, action: r.action)
    }

    private var recheckQueued = false

    /// The document changed: a card may have gone stale (or come back).
    /// Rechecked once per burst of typing, not per key, and only while the
    /// panel is visible and the tab is not in large mode.
    func documentEdited() {
        guard !recheckQueued, shouldRefreshCards() else { return }
        recheckQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + OwlCardRefresh.debounce) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recheckQueued = false
                self.recheckCards()
            }
        }
    }

    private let cardChecker = OwlCardChecker()

    /// `refreshCards` after typing: a long file is checked off the main thread.
    private func recheckCards() {
        cardChecker.check(script: JSCSyntaxChecker()) { [weak self] in
            guard let self, self.shouldRefreshCards(), let tab = self.tab else { return nil }
            if self.documentIsReadOnly { self.refreshCards(); return nil }
            return OwlCardRecheck(proposals: self.cards.map(\.proposal), text: NSString(string: tab.textView.string) as String,
                                  generation: tab.doc.changeCount, language: tab.doc.language.rawValue,
                                  fileName: tab.doc.fileURL?.lastPathComponent)
        } deliver: { [weak self] job, states, followed in
            // Typed again, a card gone, another language: each of those checks the cards itself.
            guard let self, let tab = self.tab, tab.doc.changeCount == job.generation, tab.doc.language.rawValue == job.language,
                  self.cards.map(\.proposal) == job.proposals, !self.documentIsReadOnly else { return }
            for (card, p) in zip(self.cards, followed) { card.follow(p) }
            self.show(states, in: tab)
        }
    }

    private func shouldRefreshCards() -> Bool {
        OwlCardRefresh.shouldRefresh(panelVisible: isShown, largeDocument: tab?.isLargeDocument == true,
                                     extrasPaused: tab?.extrasPaused == true, hasCards: !cards.isEmpty)
    }

    // MARK: History

    @objc func copyMarkdown(_ sender: Any?) {
        guard let id = docID else { return }
        let md = OwlChatEntry.markdown(OwlChatStore.shared.history(id), fileName: tab?.doc.fileURL?.lastPathComponent)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
    }

    @objc func clearHistory(_ sender: Any?) {
        guard !running, let id = docID else { return }
        OwlChatStore.shared.clear(id)
        // Keyed by history index: a cleared history starts closed.
        expandedSections = []
        discardProposal(nil)
        render()
    }

    /// A key in the question field: the owl listens (throttled in `OwlController.chatCue`).
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === input else { return }
        latestChange = .panel
        tab?.owl?.chatCue(.typed)
        // The chip says what a change request sends (`previewLabel`); a running ask keeps its own.
        let change = OwlTools.asksForChange(input.stringValue)
        if change != chipIsForChange, !running { refresh() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            escape()
            return true
        }
        return false
    }
}

extension EditorWindowController {
    /// Cedric › Ask Cedric… is available: the setting is on, not in large mode.
    var canAskCedric: Bool { Settings.shared.owlChat && !extrasPaused }

    func openAskCedric() {
        guard canAskCedric else { NSSound.beep(); return }
        chatPanel().show()
    }

    func canInlineAssist(_ action: OwlQuickAction) -> Bool {
        let selected = textView.selectedRange().length > 0
        guard selected else { return false }
        let enabled = canAskCedric && owlChat?.running != true
        guard enabled else { return false }
        let ready = AskCedricEngine.isAvailable
        if action == .rewrite {
            return OwlInlineAssist.canRewrite(askEnabled: enabled, engineReady: ready, hasSelection: selected,
                                              allowsTools: ready && selected && OwlChatStore.shared.inlineAllowsTools)
        }
        return OwlInlineAssist.canExplain(askEnabled: enabled, engineReady: ready, hasSelection: selected)
    }

    func inlineAssist(_ action: OwlQuickAction) {
        guard canInlineAssist(action) else { NSSound.beep(); return }
        let selection = textView.selectedRange()
        let panel = chatPanel()
        panel.show()
        panel.ask(question: action == .explain ? String(localized: "Explain Selection") : String(localized: "Rewrite Selection"),
                  action: action, selection: selection, scope: .selection, inline: true)
    }

    /// Cedric › Check Script for Risks…: a script (shell, PowerShell,
    /// batch, .reg, Python, Ruby), not in large mode. Needs no AI: the
    /// offline scan always runs; the model's review follows when Ask
    /// Cedric is on with an engine ready.
    var canCheckScriptSafety: Bool { ScriptSafety.isScript(doc.language) && !extrasPaused }

    func checkScriptSafety() {
        guard canCheckScriptSafety else { NSSound.beep(); return }
        confirmAskingCedric(wholeFile: true) { [weak self] in
            guard let self else { return }
            let p = self.chatPanel()
            p.show()
            p.checkScriptSafety()
        }
    }
}

extension EditorWindowController {
    /// Cedric › Check Grammar with Cedric, and the owl's button.
    var canCheckGrammarWithAI: Bool { grammar.mayCheckWithAI }
    func checkGrammarWithAI() {
        guard canCheckGrammarWithAI else { NSSound.beep(); return }
        confirmAskingCedric { [weak self] in self?.grammar.checkWithAI(userAsked: true) }
    }
}

/// Top-down layout for the cards' scroll view.
private final class CardsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// The panel's window. After Apply the keyboard stays here, and the
/// transcript says "⌘Z undoes it": Undo and Redo then go to the document's
/// window, as if pressed there (`OwlPanelUndo`).
private final class AskPanel: NSPanel {
    /// The document's window when Undo (false) or Redo (true) is for it.
    var documentUndo: ((_ redo: Bool) -> NSWindow?)?
    var didUndoInDocument: (() -> Void)?
    /// Escape with the keyboard outside the question field.
    var onEscape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if let onEscape { onEscape() } else { super.cancelOperation(sender) }
    }

    /// A button with the keyboard doesn't turn Escape into `cancelOperation`: the key comes here as it is.
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        if event.keyCode == 53, plain, let onEscape { onEscape() } else { super.keyDown(with: event) }
    }

    private static let undoAction = #selector(undoFromMenu(_:))
    private static let redoAction = #selector(redoFromMenu(_:))

    @objc(undo:) func undoFromMenu(_ sender: Any?) { send(Self.undoAction, sender) }
    @objc(redo:) func redoFromMenu(_ sender: Any?) { send(Self.redoAction, sender) }

    private func send(_ action: Selector, _ sender: Any?) {
        let redo = action == Self.redoAction
        if let document = documentUndo?(redo) {
            document.perform(action, with: sender)
            didUndoInDocument?()
        } else if let window = class_getMethodImplementation(NSPanel.self, action) {
            // NSWindow's own undo: and redo:, which AppKit doesn't declare, so `super` can't name them.
            unsafeBitCast(window, to: (@convention(c) (AnyObject, Selector, Any?) -> Void).self)(self, action, sender)
        }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == Self.undoAction || item.action == Self.redoAction,
           let document = documentUndo?(item.action == Self.redoAction) {
            return document.validateMenuItem(item)
        }
        return super.validateMenuItem(item)
    }
}

/// The conversation. Return and Space open and close the section notes.
private final class TranscriptView: NSTextView {
    var onReturn: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        if plain, [36, 49, 76].contains(event.keyCode), onReturn?() == true { return }
        super.keyDown(with: event)
    }
}
