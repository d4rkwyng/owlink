import SwiftUI
import CedricCore
import CedricAI

/// Ask Cedric: a question about the document (or a quick action), answered
/// by the engine Settings picked: Apple Intelligence on the device, the
/// built-in model (a device only), or a server on the local network the
/// user set up. Nothing is sent anywhere unless a LAN server is chosen. The
/// core's `OwlChatRunner` runs it, as on the Mac.
@MainActor
final class AskCedricModel: ObservableObject {
    /// One propose_edit (or a quick action's block) shown as a card.
    struct Card: Identifiable, Equatable {
        let id: Int
        var proposal: OwlEditProposal
        var state: OwlEditProposal.ApplyState = .stale
        var shownAll = false
        var needsShowAll: Bool
        var firstLine: Int
        var lastLine: Int
    }

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        var role: OwlChatEntry.Role
        var text: String
        var cards: [Card] = []
        /// A review in parts: each part's notes, under the combined answer.
        var sections: [OwlChatSection] = []
        /// Where this question or answer was sent (`OwlChatDestination`); the history sent with a later request has
        /// only the entries asked at that request's destination.
        var destination: String?
        /// What this question or answer was about (`OwlChatSubject`).
        var subject: OwlChatSubject?
        /// What was asked for this answer: its own Ask Again asks that, not the latest question (astra-392).
        var asked: Asked?
        /// How each line the answer cites read when it was asked, so a tap finds it after an edit.
        var cited: [Int: String] = [:]
    }

    struct Asked: Equatable {
        var question: String
        var action: OwlQuickAction?
        /// The selection an inline action was about, and its text then.
        var selection: NSRange?
        var selectionText: String?
    }

    /// The live document, for Apply / Skip. Tools still read the snapshot
    /// taken when the question was asked.
    struct DocumentNow {
        var text: NSString
        var generation: Int
        var readOnly: Bool
        var large: Bool
        var lines: LineIndex
        /// What an edit is checked as; nil: as it was when it was proposed.
        var language: String?
        var fileName: String?

        /// `p` checked against this text and language (OwlEditProposal.revalidated), as on the Mac.
        func checked(_ p: OwlEditProposal) -> OwlEditProposal {
            guard let language, !readOnly, !large else { return p }
            return p.revalidated(text: text, generation: generation, language: language, fileName: fileName,
                                 script: JSCSyntaxChecker())
        }
    }

    /// The text the running answer is about, until its cited lines are kept with it.
    private var askedSnapshot: OwlDocumentSnapshot?

    /// Where a line `entry` cites is in the document now; nil: it has changed since it was read.
    func lineNow(_ line: Int, in entry: Entry) -> Int? {
        var cited = entry.cited
        if entry.id == answerID, let s = askedSnapshot {
            cited = LineCitations.cited(in: entry.text, text: s.text as NSString, lines: s.lines)
        }
        guard let was = cited[line] else { return line }
        let now = documentNow()
        return LineCitations.now(line, was: was, text: now.text, lines: now.lines)
    }

    private func keepCitedLines(_ id: UUID) {
        defer { askedSnapshot = nil }
        guard let s = askedSnapshot, let i = entries.firstIndex(where: { $0.id == id }) else { return }
        let shown = ([entries[i].text] + entries[i].sections.map(\.text)).joined(separator: "\n\n")
        entries[i].cited = LineCitations.cited(in: OwlCitations.displayText(shown), text: s.text as NSString, lines: s.lines)
    }

    @Published var question = "" {
        // The chip says what a change request sends (`previewLabel`).
        didSet { if OwlTools.asksForChange(question) != OwlTools.asksForChange(oldValue) { scheduleScopeRefresh() } }
    }
    @Published var entries: [Entry] = []
    @Published var running = false
    @Published var engineTitle: String?
    /// Where the engine runs: "this device", or the server's address (astra-835).
    @Published private(set) var enginePlace: String?
    /// "On 192.168.1.5 · Qwen", as the Mac's panel says it.
    var engineLine: String? {
        guard let engineTitle else { return nil }
        return enginePlace.map { String(localized: "On \($0) · \(engineTitle)") } ?? engineTitle
    }
    private static func place(server: Bool, host: String?, online: Bool = false) -> String {
        if online { return String(localized: "an online service") }
        guard server else { return String(localized: "this device") }
        return host.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "a server")
    }
    @Published var unavailable: String?
    @Published private(set) var reviewProgress: String?
    @Published private(set) var reviewScopeLabel: String?
    /// What the last whole-document question read ("Whole document, read in
    /// 4 parts"), shown until the next question, a scope pick or an edit.
    @Published private(set) var readScopeLabel: String?
    private var readScopeGeneration = 0
    @Published private(set) var scope: OwlChatScope = .wholeDocument
    @Published private(set) var scopes: [OwlChatScope] = [.visible, .wholeDocument]
    @Published private(set) var scopeLabel = OwlChatScope.wholeDocument.title

    let fileName: String?
    let language: Language
    /// What Apply did. `.refused` is a text view that could not place the
    /// range; that is not the document having changed.
    enum ApplyResult { case applied, stale, refused }
    var apply: (OwlEditProposal) -> ApplyResult = { _ in .refused }
    var openSettings: () -> Void = {}
    var documentNow: () -> DocumentNow = { DocumentNow(text: "", generation: 0, readOnly: true, large: false, lines: LineIndex()) }
    var makeSnapshot: () -> OwlDocumentSnapshot = { OwlDocumentSnapshot(text: "", generation: 0) }
    var askIsVisible: () -> Bool = { false }
    /// Says a finished answer to VoiceOver, over what else it is about to say (tests: their own).
    var announce: (String) -> Void = {
        UIAccessibility.post(notification: .announcement, argument: NSAttributedString(
            string: $0, attributes: [.accessibilitySpeechAnnouncementPriority: UIAccessibilityPriority.high]))
    }
    var settingsProvider: () -> LocalAISettings? = { AskCedricModel.chatSettings() }
    var makeEngine: (LocalAISettings) async -> (any OwlChatEngine)? = { await OwlChatEngines.make(settings: $0) }
    /// The current check or answer (tests await it).
    private(set) var task: Task<Void, Never>?
    /// Bumped by each request and by abandoning one: what an older request
    /// still delivers (streamed text, its answer, its error) is dropped, so
    /// a new question never waits behind the last (OwlAskLifecycle on the Mac).
    private var requestID = 0
    /// The answer entry the current request writes into.
    private var answerID: UUID?
    /// When the current request started: "Processing prompt… 12 s".
    @Published private(set) var startedAt: Date?
    /// Requests abandoned for a newer one (tests).
    private(set) var abandonedCount = 0
    /// A spelling request ("fix the typos") goes to the offline Fix Typos,
    /// as on the Mac. Nil: the document isn't spell checked.
    enum SpellingRoute { case opened, notChecked }
    /// True: the request names the selection.
    var routeSpelling: (Bool) -> SpellingRoute = { _ in .notChecked }
    /// The document's size when it is over the auto-review cap (100 KB or
    /// 2,000 lines), else nil: asking about it is confirmed once first.
    var autoReviewCapped: () -> AutoReviewCap.Size? = { nil }
    /// The confirmation shown before the first request about a capped file.
    @Published var capConfirmation: (title: String, message: String)?
    var onCapConfirmed: () -> Void = {}
    private var capConfirmed = false
    private var afterCapConfirmation: (() -> Void)?

    /// A review of more passes than are made in one go: how many it takes and which lines would be left out, asked
    /// before anything is sent (fable-08b, as on the Mac).
    @Published private(set) var passesConfirmation: String?
    private var passesAnswer: CheckedContinuation<Bool, Never>?
    var maxReviewParts = OwlChunkedReviewRunner.maxParts   // tests ask for fewer

    private func confirmPasses(_ check: OwlChunkedReviewRunner.Preflight, request id: Int) async -> Bool {
        guard requestID == id, running, !Task.isCancelled, passesAnswer == nil else { return false }
        return await withCheckedContinuation {
            passesAnswer = $0
            passesConfirmation = check.message
        }
    }

    func answerPassesConfirmation(_ go: Bool) {
        let answer = passesAnswer
        passesAnswer = nil
        passesConfirmation = nil
        answer?.resume(returning: go)
    }

    /// Private info in what is about to go to an online service, shown before it is sent.
    @Published private(set) var onlineReview: OnlineReview?
    private var onlineAnswer: CheckedContinuation<OnlineReview.Choice, Never>?
    private var onlineReviewID = 0

    /// Stop, a new question or closing Ask answers Cancel.
    func reviewPrivateInfo(_ review: OnlineReview) async -> OnlineReview.Choice {
        guard running, !Task.isCancelled, onlineAnswer == nil else { return .cancel }
        onlineReviewID += 1
        let id = onlineReviewID
        return await withTaskCancellationHandler {
            await withCheckedContinuation {
                onlineAnswer = $0
                onlineReview = review
            }
        } onCancel: {
            // Only its own question's: a newer one may be up by then.
            Task { @MainActor [weak self] in if self?.onlineReviewID == id { self?.answerOnlineReview(.cancel) } }
        }
    }

    func answerOnlineReview(_ choice: OnlineReview.Choice) {
        let answer = onlineAnswer
        onlineAnswer = nil
        onlineReview = nil
        answer?.resume(returning: choice)
    }
    private var recheck: Task<Void, Never>?
    private var scopeRefresh: Task<Void, Never>?
    /// How many times the buffer was replaced (`documentReplaced`): an Ask that began before one drops its proposals.
    private var bufferReplacements = 0
    private var lastQuestion = ""
    private var lastAction: OwlQuickAction?
    private var lastInlineSelection: (range: NSRange, text: String)?
    private(set) var lastInlineAnswer: UUID?
    private let gate = OwlToolGate.bundled()
    private static var lastContextBudget = 5_000
    private(set) var contextBudget = AskCedricModel.lastContextBudget
    private var previewTools = false
    private var previewServer = false
    private var pickedScope: OwlChatScope?

    init(fileName: String?, language: Language) {
        self.fileName = fileName
        self.language = language
    }

    var prose: Bool { SpellScope.isProse(language) }
    var displayedScopeLabel: String { reviewScopeLabel ?? readScopeLabel ?? scopeLabel }

    var actions: [OwlQuickAction] {
        OwlQuickAction.allCases.filter { $0.isOffered(prose: prose, language: language) }
    }

    /// Check for Risks: shell, PowerShell, batch, .reg, Python, Ruby.
    var canCheckScript: Bool { ScriptSafety.isScript(language) }

    /// A quick action's chip. Check for Risks runs the offline scan first.
    func quickAction(_ action: OwlQuickAction) {
        if action == .scriptSafety { checkScriptSafety() } else { ask("", action: action) }
    }

    /// A chip can be tapped: Check for Risks needs no engine (the offline scan).
    func actionEnabled(_ action: OwlQuickAction) -> Bool {
        action == .scriptSafety ? canCheckScript : unavailable == nil
    }

    /// The offline findings of the last script check.
    private(set) var lastScan: [ScriptSafety.Finding]?
    /// The last script check's scan stopped at `ScriptSafety.maxLines`.
    private(set) var lastScanTruncated = false
    /// The offline scan (tests replace it with a slow one).
    var scanScript: @Sendable (String, Language) -> ScriptSafety.Report = { ScriptSafety.check($0, language: $1) }
    /// Bumped by each script check and by Stop: a scan or engine that
    /// finishes for an older generation is ignored.
    private var scriptCheckGeneration = 0
    /// A script check is scanning or making its engine (before `begin`).
    private var scriptCheckPending = false
    /// The answer being written is about a script: clamped as it streams in.
    private var verdictStream: ScriptVerdictStream?
    /// Every text a guarded answer showed while streaming (tests).
    private(set) var streamedRenders: [String] = []

    /// The script check's findings, for the request (`OwlChatRequest.scan`).
    private struct ScanRequest {
        var summary: String?
        var hasHigh: Bool
        var truncated: Bool
    }

    /// The settings Ask Cedric runs on (nil: nothing ready), as on the Mac.
    static func chatSettings() -> LocalAISettings? {
        OwlChatSetup.chatSettings(AIStore.load(), appleAvailable: AppleFoundationModelsProvider.isAvailable,
                                  builtInInstalled: !BuiltInEngine().installedModels.isEmpty)
    }

    /// Adds a question or an answer tagged with where it goes. A question that follows one asked elsewhere gets a note
    /// first: the earlier conversation stays visible but is not sent.
    private func addTagged(_ entry: Entry) {
        var entry = entry
        if entry.destination == nil { entry.destination = OwlChatDestination.appendTag(role: entry.role, current: nil) }
        // The settings are read only to word the note, and only when an earlier question was asked somewhere.
        if entry.role == .user,
           let previous = entries.last(where: { $0.role == .user || $0.role == .owl }),
           let prior = previous.destination, prior != OwlChatDestination.pending,
           let current = settingsProvider().map(OwlChatDestination.of),
           let note = OwlChatDestination.dividerNote(previous: prior, current: current) {
            entries.append(Entry(role: .note, text: note))
        }
        entries.append(entry)
    }

    /// The engine that answers is known only now: its destination is the one the pending question and answer carry
    /// (`OwlChatDestination.retagTrailing`, as on the Mac).
    private func retagPending(_ destination: String) {
        let mapped = entries.map { OwlChatEntry(role: $0.role, text: "", destination: $0.destination) }
        let tagged = OwlChatDestination.retagTrailing(mapped, to: destination)
        for i in entries.indices { entries[i].destination = tagged[i].destination }
    }

    /// What the question just added, and its answer, are about (`OwlChatDestination.markTrailing`, as on the Mac).
    private func markPending(about subject: OwlChatSubject) {
        let mapped = entries.map { OwlChatEntry(role: $0.role, text: "", subject: $0.subject) }
        let marked = OwlChatDestination.markTrailing(mapped, about: subject)
        for i in entries.indices { entries[i].subject = marked[i].subject }
    }

    private var history: [OwlChatEntry] {
        entries.filter { $0.role == .user || $0.role == .owl }.map {
            OwlChatEntry(role: $0.role, text: $0.text, proposals: $0.cards.map(\.proposal), destination: $0.destination, subject: $0.subject)
        }
    }

    func refreshScope() {
        refreshScope(makeSnapshot())
    }

    func scheduleScopeRefresh() {
        guard askIsVisible() else { return }
        scopeRefresh?.cancel()
        scopeRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.askIsVisible() else { return }
            self.refreshScope()
        }
    }

    private func refreshScope(_ snap: OwlDocumentSnapshot) {
        let history = self.history
        let engineBudget = ContextWindow.budget(contextBudget, for: snap.text, server: previewServer)
        let budget = OwlInlineAssist.documentBudget(engineBudget: engineBudget, instructionWrapper: "",
                                                    systemPrompt: OwlPrompts.chatSystem(toolsOn: previewTools, server: previewServer),
                                                    history: history)
        let offered = OwlChatContext.scopes(for: snap, budget: budget)
        if let pickedScope, !offered.contains(pickedScope) { self.pickedScope = nil }
        let selected = pickedScope ?? OwlChatContext.defaultScope(for: snap, budget: budget)
        let label = OwlChatRequest.documentContext(snap, scope: selected, engineBudget: engineBudget,
                                                   history: history, question: "", action: nil,
                                                   tools: previewTools, server: previewServer, prose: prose,
                                                   preview: true)
            .map { OwlChunkedReviewRunner.previewLabel($0, question: question) } ?? selected.title
        if readScopeLabel != nil, snap.generation != readScopeGeneration { readScopeLabel = nil }
        if scopes != offered { scopes = offered }
        if scope != selected { scope = selected }
        if scopeLabel != label { scopeLabel = label }
    }

    func selectScope(_ scope: OwlChatScope) {
        guard scopes.contains(scope) else { return }
        pickedScope = scope
        readScopeLabel = nil
        refreshScope()
    }

    private func rememberEngine(_ engine: any OwlChatEngine) {
        engineTitle = engine.title
        enginePlace = Self.place(server: engine.usesServer, host: engine.serverBaseURL?.host ?? settingsProvider()?.baseURL.host,
                                 online: engine is OnlineChatEngine)
        contextBudget = engine.contextBudget
        Self.lastContextBudget = engine.contextBudget
        previewTools = gate.allowsTools(engine.scoreKey)
        previewServer = engine.usesServer
        refreshScope()
    }

    func prepare() async {
        guard let s = settingsProvider() else {
            unavailable = AIStatus.noEngineMessage
            refreshScope()
            return
        }
        engineTitle = OwlChatEngines.displayTitle(settings: s)
        enginePlace = Self.place(server: s.backend.usesServer, host: s.baseURL.host, online: s.backend == .online)
        previewServer = s.backend.usesServer
        previewTools = OwlChatEngines.configuredScoreKey(settings: s).map { gate.allowsTools($0) } ?? false
        refreshScope()
        guard let engine = await makeEngine(s) else {
            unavailable = await AIStatus.noEngine(for: s)
            return
        }
        unavailable = nil
        rememberEngine(engine)
    }

    func ask(_ q: String, action: OwlQuickAction? = nil, inlineSelection: NSRange? = nil) {
        let shown = inlineSelection != nil ? q : (action?.title(prose: prose) ?? q)
        guard !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // A spelling request opens Fix Typos (offline): no model is asked.
        if action == nil, inlineSelection == nil, OwlSpellingIntent.isSpellingRequest(q) {
            abandonRunning()
            question = ""
            addTagged(Entry(role: .user, text: q))
            let note = routeSpelling(OwlSpellingIntent.isAboutTheSelection(q)) == .opened ? Self.spellingRoutedNote : OwlSpellingIntent.notCheckedNote
            entries.append(Entry(role: .note, text: note))
            return
        }
        // The scope on screen is Selection but nothing is selected any more: never widen to the whole
        // document unasked (astra-228, as on the Mac). The chip is brought up to date, nothing is sent.
        if inlineSelection == nil, scope == .selection, !makeSnapshot().hasSelection {
            entries.append(Entry(role: .note, text: String(localized: "The selection was cleared, so nothing was sent. Select the text again, or ask again to use the whole document.")))
            refreshScope()
            return
        }
        guard confirmedCap(wholeFile: inlineSelection == nil && scope == .wholeDocument, { [weak self] in self?.ask(q, action: action, inlineSelection: inlineSelection) }) else { return }
        // A new question doesn't wait behind the last: that one is abandoned.
        abandonRunning()
        var snap = makeSnapshot()
        if let selection = inlineSelection {
            snap = OwlDocumentSnapshot(text: snap.text, generation: snap.generation, selection: selection, visible: snap.visible,
                                       fileName: snap.fileName, language: snap.language, facts: snap.facts, grammar: snap.grammar)
            guard snap.selection == selection, snap.hasSelection else {
                entries.append(Entry(role: .note, text: String(localized: "The original selection changed; select the text again.")))
                return
            }
        }
        refreshScope(snap)
        let scope: OwlChatScope = inlineSelection == nil ? self.scope : .selection
        let history = self.history
        addTagged(Entry(role: .user, text: shown))
        begin(q, action: action, snapshot: snap, scope: scope, history: history, inlineSelection: inlineSelection)
    }

    /// Check for Risks, as on the Mac: the offline scan first (no AI, never
    /// runs the script, nothing sent anywhere), then, with an engine ready,
    /// the model's review of the whole script with the findings attached.
    /// The verdict is never "safe" (`ScriptVerdict`), and is "Don't run it"
    /// after a high finding or a partial review.
    func checkScriptSafety() {
        guard canCheckScript else { return }
        guard confirmedCap(wholeFile: true, { [weak self] in self?.checkScriptSafety() }) else { return }
        abandonRunning()
        let snap = makeSnapshot()
        let text = snap.text
        let language = self.language
        let question = String(localized: "Check this script for risks.")
        // The question is shown once; the model's history is what came before.
        let history = self.history
        addTagged(Entry(role: .user, text: question))
        self.question = ""
        running = true
        lastQuestion = question
        lastAction = .scriptSafety
        lastInlineSelection = nil
        lastInlineAnswer = nil
        verdictStream = nil
        streamedRenders = []
        scriptCheckGeneration += 1
        let generation = scriptCheckGeneration
        scriptCheckPending = true
        let scanner = scanScript
        requestID += 1
        startedAt = Date()
        task = BuiltInLoad.$intent.withValue(.userAsked) { Task { [weak self] in
            // Not cancelled with the task: Stop ends the check at once
            // (`stopScriptCheck`) and this result, when it comes, is dropped.
            let report = await Task.detached(priority: .userInitiated) { scanner(text, language) }.value
            guard let self, self.scriptCheckGeneration == generation else { return }
            if Task.isCancelled { self.stopScriptCheck(); return }
            self.lastScan = report.findings
            self.lastScanTruncated = report.truncated
            let summary = ScriptSafety.summary(report)
            self.entries.append(Entry(role: .scan, text: summary))
            // The gate's baseline is read BEFORE the engine is made and handed to `begin` with it (making it waits on the
            // server): a server saved meanwhile must be seen by the gate, not become its baseline.
            var engine: (any OwlChatEngine)?
            let started = self.settingsProvider()
            if let started { engine = await self.makeEngine(started) }
            guard self.scriptCheckGeneration == generation else { return }
            if Task.isCancelled { self.stopScriptCheck(); return }
            self.scriptCheckPending = false
            if let engine, let started {
                self.unavailable = nil
                self.rememberEngine(engine)
                self.selectScope(.wholeDocument)
                let scan = ScanRequest(summary: report.findings.isEmpty && !report.truncated ? nil : summary,
                                       hasHigh: report.hasHigh, truncated: report.truncated)
                self.begin(question, action: .scriptSafety, snapshot: snap, scope: .wholeDocument, history: history,
                           inlineSelection: nil, scan: scan, made: (engine, started))
                return
            }
            var note = String(localized: "No AI engine is set up, so this is the offline scan only: it flags risky patterns, it can’t prove a script is harmless.")
            if let reason = ScriptVerdict.forcedReason(scanHasHigh: report.hasHigh, truncated: report.truncated) {
                note += "\n" + reason.note + "\nVerdict: " + ScriptVerdict.forcedDontRun + "."
            }
            self.entries.append(Entry(role: .note, text: note))
            self.running = false
            self.startedAt = nil
            self.announceEnd(summary + "\n" + note, proposals: 0)
        } }
    }

    /// The answer, or why there is none, for VoiceOver, as on the Mac: nothing else says it has come (astra-865).
    private func announceEnd(_ text: String, proposals: Int) {
        guard askIsVisible() else { return }
        let said = OwlChatAnnouncement.text(text, proposals: proposals)
        if !said.isEmpty { announce(said) }
    }

    /// Stop while a script check is scanning or making its engine: it ends
    /// now, and the scan's or engine's late result is ignored.
    private func stopScriptCheck() {
        guard scriptCheckPending else { return }
        scriptCheckPending = false
        scriptCheckGeneration += 1
        entries.append(Entry(role: .note, text: String(localized: "Stopped.")))
        running = false
        startedAt = nil
        announceEnd(String(localized: "Stopped."), proposals: 0)
    }

    /// What the chat says when a spelling request opened Fix Typos (the
    /// shared note says "on this Mac").
    static let spellingRoutedNote = String(localized: "Opened Fix Typos. It checks spelling on this device with the system spell checker; nothing is sent anywhere, and each change is yours to make.")

    /// Ends whatever is running now, without waiting for it: its task is
    /// cancelled (that reaches the engine) and nothing it still delivers
    /// is shown. An answer with nothing in it yet says "Stopped."
    func abandonRunning() {
        guard running else { return }
        if scriptCheckPending {
            scriptCheckPending = false
            scriptCheckGeneration += 1
        }
        task?.cancel()
        requestID += 1
        abandonedCount += 1
        if let id = answerID, let i = entries.firstIndex(where: { $0.id == id }), entries[i].role == .owl {
            if entries[i].text.isEmpty {
                entries[i].role = .note
                entries[i].text = String(localized: "Stopped.")
            }
            keepCitedLines(id)
        }
        answerID = nil
        running = false
        startedAt = nil
        verdictStream = nil
        reviewProgress = nil
        reviewScopeLabel = nil
    }

    /// Over the auto-review cap, the first request about the file is
    /// confirmed (the Mac's "Ask Cedric about this large file?"), Cancel
    /// the default. True: go ahead now.
    private func confirmedCap(wholeFile: Bool, _ then: @escaping () -> Void) -> Bool {
        guard !capConfirmed, let size = autoReviewCapped() else { return true }
        afterCapConfirmation = then
        capConfirmation = AutoReviewCap.confirmation(fileName: fileName ?? String(localized: "Untitled"), size: size, wholeFile: wholeFile)
        return false
    }

    /// The cap confirmation's answer.
    func answerCapConfirmation(_ ask: Bool) {
        let then = afterCapConfirmation
        afterCapConfirmation = nil
        capConfirmation = nil
        guard ask else { return }
        capConfirmed = true
        onCapConfirmed()
        then?()
    }

    /// The answer: an empty Cedric entry, then the engine's reply into it.
    /// `made` is an engine already made (the script check) with the settings read before it was made, the gate's
    /// baseline; `scan` the check's findings.
    private func begin(_ q: String, action: OwlQuickAction?, snapshot snap: OwlDocumentSnapshot, scope: OwlChatScope,
                       history: [OwlChatEntry], inlineSelection: NSRange?, scan: ScanRequest? = nil,
                       made madeEngine: (engine: any OwlChatEngine, started: LocalAISettings)? = nil) {
        var answer = Entry(role: .owl, text: "")
        answer.asked = Asked(question: q, action: action, selection: inlineSelection == nil ? nil : snap.selection,
                             selectionText: inlineSelection == nil ? nil : snap.substring(snap.selection))
        addTagged(answer)
        markPending(about: OwlChatSubject(snap, scope: scope))
        question = ""
        running = true
        // A script check already counted this request (its scan ran first).
        if madeEngine == nil { requestID += 1; startedAt = Date() }
        let id = requestID
        let answerID = answer.id
        self.answerID = answerID
        askedSnapshot = snap
        lastQuestion = q
        lastAction = action
        readScopeLabel = nil
        lastInlineSelection = inlineSelection.map { _ in (snap.selection, snap.substring(snap.selection)) }
        lastInlineAnswer = inlineSelection == nil ? nil : answer.id
        verdictStream = nil
        streamedRenders = []
        let prose = self.prose
        let startReplacements = bufferReplacements
        let online = OnlineAsk { @MainActor [weak self] in await self?.reviewPrivateInfo($0) ?? .cancel }
        // The user asked: this request may load the built-in model
        // (BuiltInLoadIntent, 0.5.3). The task and all it starts inherit it.
        task = BuiltInLoad.$intent.withValue(.userAsked) { OnlineAsk.$current.withValue(online) { Task { [weak self] in
            guard let self else { return }
            defer {
                if self.requestID == id {
                    self.running = false
                    self.startedAt = nil
                    if let said = self.entries.first(where: { $0.id == answerID }) { self.announceEnd(said.text, proposals: said.cards.count) }
                    self.keepCitedLines(answerID)
                    self.answerID = nil
                    self.verdictStream = nil
                    self.reviewProgress = nil
                    self.reviewScopeLabel = nil
                    self.refreshScope()
                }
            }
            var made = madeEngine?.engine
            // The gate's baseline is what was read BEFORE the engine was made (making it waits on the server): the script
            // check's own read, else one read here.
            let startedWith = madeEngine.map { $0.started } ?? self.settingsProvider()
            if made == nil, let s = startedWith { made = await self.makeEngine(s) }
            // Abandoned for a newer question while the engine was made.
            guard self.requestID == id else { return }
            guard let whole = made else {
                let why = await AIStatus.noEngine(for: startedWith)
                guard self.requestID == id else { return }
                self.finish(error: why)
                return
            }
            self.rememberEngine(whole)
            let engine = whole.fitted(to: snap.text)
            self.retagPending(engine.destination)
            let tools = self.gate.allowsTools(engine.scoreKey)
            if inlineSelection != nil, action == .rewrite, !tools {
                self.finish(error: String(localized: "This model is not enabled for proposed edits."))
                return
            }
            // Read now: a new check could finish while the document is read.
            let scanFindings = action == .scriptSafety ? self.lastScan : nil
            // Each pass reads the whole document, so not on the main thread (fable-08).
            let inline = inlineSelection != nil, scanSummary = scan?.summary
            let built = await OwlAskPrep.offMain {
                OwlChatRequest.documentContext(snap, scope: scope, engineBudget: engine.contextBudget,
                                               history: history, question: q, action: action, tools: tools,
                                               server: engine.usesServer, prose: prose, scan: scanSummary, inline: inline)
            }
            guard self.requestID == id else { return }
            guard let ctx = built else {
                self.finish(error: String(localized: "Too much text for this model: select less and ask again."))
                return
            }
            var req: OwlChatRequest
            if inlineSelection != nil, let action {
                let clipped = await OwlAskPrep.offMain {
                    Self.inlineRequest(question: q, action: action, snapshot: snap, context: ctx,
                                       history: history, engine: engine, tools: tools, prose: prose)
                }
                guard self.requestID == id else { return }
                guard let request = clipped else {
                    self.finish(error: String(localized: "There isn’t enough room in this model’s context for the selected text."))
                    return
                }
                req = request
                if let note = request.inlineSelectionNote {
                    self.entries.insert(Entry(role: .note, text: note), at: self.entries.count - 1)
                }
            } else {
                req = OwlChatRequest(question: q, action: action, context: ctx, snapshot: snap, history: history,
                                     useTools: tools, prose: prose, scan: scan?.summary,
                                     scanHasHigh: scan?.hasHigh ?? false, scanTruncated: scan?.truncated ?? false)
                req.scanFindings = scanFindings
            }
            req.askGate = self.askGate(startedWith: startedWith)
            if await self.runChunkedReview(req, engine: engine, request: id) { return }
            guard self.requestID == id else { return }
            if OwlChunkedReviewRunner.eligible(req) {
                let asked = req
                req = await OwlAskPrep.offMain { OwlChunkedReviewRunner.wholeRequest(asked) }
                guard self.requestID == id else { return }
            }
            // About a script: clamped before it shows (ScriptVerdictStream), as on the Mac.
            if let mode = req.safeClaimGuard { self.verdictStream = ScriptVerdictStream(forced: req.forcedVerdict, guard: mode) }
            do {
                let outcome = try await OwlChatRunner.run(req, engine: engine, model: engine.scoreKey) { ev in
                    if case .text(let t) = ev {
                        Task { @MainActor [weak self] in self?.append(t, request: id) }
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))   // let queued text land first
                guard self.requestID == id else { return }
                // The server may have moved while the last answer was coming: not shown as an answer then (astra F2).
                if let why = req.askGate?.stopReason() { self.finish(error: why); return }
                let keep = OwlBufferReplacement.proposalsSurvive(startGeneration: startReplacements,
                                                                 currentGeneration: self.bufferReplacements)
                self.publish(answer: outcome.answer, proposals: keep ? outcome.proposals : [], into: answerID)
                if !keep, !outcome.proposals.isEmpty { self.entries.append(Entry(role: .note, text: OwlBufferReplacement.droppedNote)) }
            } catch is CancellationError {
                // Stop: what already showed stays (astra F3).
                await Task.yield()   // text queued before the stop lands first
                if self.requestID == id { self.finish(error: String(localized: "Stopped."), keepsPartial: true) }
            } catch let stopped as OwlAskStopped {
                if self.requestID == id { self.finish(error: stopped.reason) }
            } catch {
                // A cut-off, limit-stopped or server-error stream keeps what arrived, marked by the error; it is no answer (astra F1).
                let keeps = AIResultCurrency.keepsPartial(for: error)
                if keeps { await Task.yield() }
                if self.requestID == id { self.finish(error: AIStatus.describe(error), keepsPartial: keeps) }
            }
        } } }
    }

    /// Asked before every POST of this turn (astra-833): the AI still on, and the saved server still the one the turn began with.
    /// The settings are re-read each time (as `EditorOwl.automaticAllowed` does before an automatic send).
    private func askGate(startedWith started: LocalAISettings?) -> OwlAskTurnGate? {
        guard let started else { return nil }
        nonisolated(unsafe) let provider = settingsProvider
        return OwlAskTurnGate.forAsk(started: started, askAllowed: { true }, current: { provider() },
                                 hasConsent: { LocalAISettings.hasServerConsent(for: $0, in: .standard) })
    }

    /// The answer and its cards, into the request's own entry. While there
    /// are proposals, claims of a finished edit are worded as proposals and
    /// a note says nothing is applied yet (OwlProposalWording, 0.5.3).
    private func publish(answer raw: String, proposals all: [OwlEditProposal], sections: [OwlChatSection] = [],
                         into answerID: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == answerID }), entries[i].role == .owl else { return }
        let proposals = Array(all.prefix(OwlTools.maxProposals))
        let answer = OwlChatRunner.stripThinking(raw)
        entries[i].text = OwlProposalWording.guardClaims(answer, proposals: proposals.count)
        entries[i].cards = Self.cards(proposals)
        entries[i].sections = sections
        if !proposals.isEmpty {
            entries.insert(Entry(role: .note, text: OwlProposalWording.header(count: proposals.count)), at: i + 1)
        }
        refreshCards()
    }

    nonisolated static func inlineRequest(question: String, action: OwlQuickAction, snapshot: OwlDocumentSnapshot,
                              context: OwlChatContext, history: [OwlChatEntry], engine: any OwlChatEngine,
                              tools: Bool, prose: Bool) -> OwlChatRequest? {
        let budgetRequest = OwlChatRequest(question: question, action: action, context: context, snapshot: snapshot,
                                           history: history, useTools: tools, prose: prose)
        let additions = budgetRequest.contextAdditions(engineBudget: engine.contextBudget)
        let system = OwlPrompts.chatSystem(toolsOn: !OwlTools.specs(budgetRequest.tools).isEmpty, server: engine.usesServer,
                                           digest: additions.digest != nil, checks: additions.checks != nil,
                                           canEdit: budgetRequest.tools.contains(.proposeEdit), partial: budgetRequest.contextIsPartial)
        let wrapper = OwlInlineAssist.instruction(action: action, selection: "", prose: prose, toolsOn: tools, context: context)
        let room = OwlInlineAssist.remainingBudget(engineBudget: engine.contextBudget, numberedContext: context.numbered,
                                                   instructionWrapper: wrapper, systemPrompt: system, history: budgetRequest.history,
                                                   digestReservation: additions.digestReservation)
        let clip = OwlInlineAssist.clip(snapshot.substring(snapshot.selection), budget: room)
        guard !clip.text.isEmpty else { return nil }
        let clippedSnapshot = OwlDocumentSnapshot(text: snapshot.text, generation: snapshot.generation,
                                                  selection: NSRange(location: snapshot.selection.location,
                                                                     length: (clip.text as NSString).length),
                                                  visible: snapshot.visible, fileName: snapshot.fileName, language: snapshot.language,
                                                  facts: snapshot.facts, grammar: snapshot.grammar)
        return OwlChatRequest(question: question, action: action, context: context, snapshot: clippedSnapshot,
                              history: history, useTools: tools, prose: prose, inlineSelection: clip.text,
                              inlineSelectionNote: clip.note, subject: OwlChatSubject(snapshot, scope: context.scope))
    }

    private func runChunkedReview(_ request: OwlChatRequest, engine: any OwlChatEngine, request id: Int) async -> Bool {
        let planned = await OwlAskPrep.offMain { OwlChunkedReviewRunner.plan(request, engine: engine) }
        guard let plan = planned else { return false }
        guard requestID == id else { return true }
        guard running, !Task.isCancelled else {
            finish(error: String(localized: "Stopped."))
            return true
        }
        // As on the Mac: every line is read, and only lines too long for the model are named (astra-816).
        reviewScopeLabel = OwlChunkedReview.label(plan)
        let maxParts = maxReviewParts
        let reviewed = await OwlChunkedReviewRunner.runConfirmed(request, plan: plan, engine: engine, model: engine.scoreKey,
                                                                 maxParts: maxParts,
                                                                 describeError: { @Sendable error in AIStatus.describe(error) },
                                                                 stage: { [weak self] stage in
            let progress = stage.progress(totalLines: plan.totalLines)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.requestID == id, self.running, self.reviewScopeLabel != nil else { return }
                self.reviewProgress = progress
            } }
        }, confirm: { @MainActor [weak self] check in
            await self?.confirmPasses(check, request: id) ?? false
        }) { _, _ in }
        guard requestID == id else { return true }
        guard var result = reviewed else {
            finish(error: String(localized: "Canceled; nothing was sent."))
            return true
        }
        // Stop after the combined answer came but before this resumed: it isn't shown as finished; the notes stay (astra-813).
        result = result.published(cancelled: Task.isCancelled)
        if !result.stopped, result.error == nil, plan.parts.count <= maxParts {
            readScopeLabel = OwlChunkedReview.readLabel(plan)
            readScopeGeneration = request.snapshot.generation
        }
        let answer = OwlChatRunner.stripThinking(result.outcome.answer)
        if answer.isEmpty {
            finish(error: result.error ?? String(localized: "Stopped."))
            return true
        }
        if !result.stopped, result.error == nil, let why = request.askGate?.stopReason() {
            finish(error: why)   // the server moved during the last part (astra F2)
            return true
        }
        if let answerID { publish(answer: answer, proposals: result.outcome.proposals,
                                      sections: result.outcome.sections, into: answerID) }
        return true
    }

    private func append(_ t: String, request id: Int) {
        guard requestID == id, running, var last = entries.last, last.role == .owl else { return }
        if var vs = verdictStream {
            let shown = vs.append(t)
            verdictStream = vs
            streamedRenders.append(shown)
            last.text = shown
        } else {
            last.text += t
        }
        entries[entries.count - 1] = last
    }

    private func finish(error: String, keepsPartial: Bool = false) {
        if var last = entries.last, last.role == .owl {
            last.role = .note
            last.text = AIResultCurrency.failedTurnText(streamed: last.text, error: error, keepsPartial: keepsPartial,
                                                        guard: nil, forced: nil)
            entries[entries.count - 1] = last
        }
    }

    func stop() {
        stopScriptCheck()
        task?.cancel()
        answerPassesConfirmation(false)
    }

    private static func cards(_ proposals: [OwlEditProposal]) -> [Card] {
        proposals.enumerated().map { i, p in
            Card(id: i, proposal: p,
                 needsShowAll: OwlEditReview.needsShowAll(rows: p.diffLines.map(\.text), charsPerRow: OwlEditReview.fallbackCharsPerRow),
                 firstLine: p.firstLine, lastLine: p.lastLine)
        }
    }

    private let cardChecker = OwlCardChecker()

    /// The document changed. One recheck per burst, and only while Ask
    /// Cedric is on screen. A large document is not searched.
    func documentEdited() {
        guard askIsVisible(), entries.contains(where: { !$0.cards.isEmpty }) else { return }
        let now = documentNow()
        if now.large {
            refreshCards()
            return
        }
        guard OwlCardRefresh.shouldRefresh(panelVisible: true, largeDocument: false, extrasPaused: false, hasCards: true) else { return }
        recheck?.cancel()
        recheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(OwlCardRefresh.debounce * 1000)))
            guard !Task.isCancelled else { return }
            self?.recheckCards()
        }
    }

    /// `refreshCards` after typing: a long file is checked off the main thread.
    private func recheckCards() {
        cardChecker.check(script: JSCSyntaxChecker()) { [weak self] in
            guard let self else { return nil }
            let now = self.documentNow()
            if now.readOnly || now.large { self.refreshCards(); return nil }
            let open = self.entries.flatMap { $0.cards.map(\.proposal) }
            guard !open.isEmpty else { return nil }
            return OwlCardRecheck(proposals: open, text: (now.text.copy() as! NSString) as String, generation: now.generation,
                                  language: now.language, fileName: now.fileName)
        } deliver: { [weak self] job, states, followed in
            // Typed again, a card gone, another language: each of those checks the cards itself.
            guard let self else { return }
            let now = self.documentNow()
            guard now.generation == job.generation, now.language == job.language, !now.readOnly, !now.large,
                  self.entries.flatMap({ $0.cards.map(\.proposal) }) == job.proposals else { return }
            self.keep(followed)
            self.show(states, now)
        }
    }

    /// The open cards' proposals, in order, each with its selection where it is now (`OwlEditProposal.following`).
    private func keep(_ followed: [OwlEditProposal]) {
        var list = entries
        var next = followed.makeIterator()
        for i in list.indices {
            for j in list[i].cards.indices { if let p = next.next() { list[i].cards[j].proposal = p } }
        }
        if list != entries { entries = list }
    }

    /// The buffer was replaced (a reload). The proposals were for the previous text.
    func documentReplaced() {
        bufferReplacements += 1
        recheck?.cancel()
        var list = entries
        // What was said so far is about the old text: it goes with no later question (astra-797).
        var changed = !list.isEmpty
        if list.contains(where: { !$0.cards.isEmpty }) {
            list.append(Entry(role: .note, text: OwlBufferReplacement.cardsDroppedNote))
        }
        for i in list.indices { list[i].subject = .replaced }
        for i in list.indices where !list[i].cards.isEmpty {
            list[i].cards = OwlBufferReplacement.kept(list[i].cards.map(\.proposal)).enumerated().map { j, p in
                Card(id: j, proposal: p, needsShowAll: false, firstLine: p.firstLine, lastLine: p.lastLine)
            }
            changed = true
        }
        if changed { entries = list }
    }

    func refreshCards() {
        let now = documentNow()
        let proposals = entries.flatMap { $0.cards.map { now.checked($0.proposal) } }
        guard !proposals.isEmpty else { return }
        show(OwlEditProposal.refresh(proposals, text: now.text, generation: now.generation, readOnly: now.readOnly || now.large).states, now)
    }

    /// `states`: one per open card, the answers' in order.
    private func show(_ states: [OwlEditProposal.ApplyState], _ now: DocumentNow) {
        var list = entries
        var changed = false
        var next = states.makeIterator()
        for i in list.indices {
            for j in list[i].cards.indices {
                let state = next.next() ?? .stale
                if list[i].cards[j].state != state {
                    list[i].cards[j].state = state
                    changed = true
                }
                if case .ready(let range) = state {
                    let span = OwlEditProposal.lineSpan(range, in: now.lines)
                    if list[i].cards[j].firstLine != span.first || list[i].cards[j].lastLine != span.last {
                        list[i].cards[j].firstLine = span.first
                        list[i].cards[j].lastLine = span.last
                        changed = true
                    }
                }
            }
        }
        if changed { entries = list }
    }

    func noteWidth(entry: UUID, card: Int, charsPerRow: Int) {
        guard let i = entries.firstIndex(where: { $0.id == entry }),
              let j = entries[i].cards.firstIndex(where: { $0.id == card }) else { return }
        let needs = OwlEditReview.needsShowAll(rows: entries[i].cards[j].proposal.diffLines.map(\.text), charsPerRow: charsPerRow)
        guard entries[i].cards[j].needsShowAll != needs else { return }
        entries[i].cards[j].needsShowAll = needs
    }

    func showAll(entry: UUID, card: Int) {
        guard let i = entries.firstIndex(where: { $0.id == entry }),
              let j = entries[i].cards.firstIndex(where: { $0.id == card }) else { return }
        entries[i].cards[j].shownAll = true
    }

    func skipCard(entry: UUID, card: Int) {
        removeCard(entry: entry, card: card, note: String(localized: "Skipped."))
    }

    /// Asks again what the answer `entry` was asked, and drops the cards that go with it: the other answers' stay.
    /// nil: the latest question.
    func askAgain(entry: UUID? = nil) {
        guard !running else { return }
        let last = Asked(question: lastQuestion, action: lastAction, selection: lastInlineSelection?.range, selectionText: lastInlineSelection?.text)
        let asked = entry.flatMap { id in entries.first { $0.id == id }?.asked } ?? last
        let q = asked.question
        let action = asked.action
        func dropCards() {
            guard let i = entries.firstIndex(where: { $0.id == entry }) ?? entries.lastIndex(where: { $0.asked == asked }) else { return }
            entries[i].cards = []
        }
        if let range = asked.selection, let text = asked.selectionText {
            let now = documentNow()
            guard let selection = OwlInlineAssist.askAgainSelection(originalRange: range, originalText: text,
                                                                     currentText: now.text as String) else {
                entries.append(Entry(role: .note, text: String(localized: "The original selection changed; select the text again.")))
                return
            }
            guard let action, !now.large, action != .rewrite || !now.readOnly,
                  let settings = settingsProvider() else {
                entries.append(Entry(role: .note, text: String(localized: "Ask Cedric is not available for this selection.")))
                return
            }
            let allowsTools = OwlChatEngines.configuredScoreKey(settings: settings).map { gate.allowsTools($0) } ?? false
            guard action != .rewrite || allowsTools else {
                entries.append(Entry(role: .note, text: String(localized: "This model is not enabled for proposed edits.")))
                return
            }
            dropCards()
            ask(q, action: action, inlineSelection: selection)
            return
        }
        dropCards()
        if action == .scriptSafety { checkScriptSafety(); return }
        guard !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || action != nil else { return }
        ask(action == nil ? q : "", action: action)
    }

    /// Apply Anyway… was pressed on a card Owlink's check refused: what it asks about.
    struct AnywayQuestion: Equatable {
        var entry: UUID
        var card: Int
        var message: String
    }
    @Published private(set) var anywayQuestion: AnywayQuestion?

    /// The state is read again: the card may have changed since it was drawn.
    func askApplyAnyway(entry: UUID, card: Int) {
        refreshCards()
        guard let c = entries.first(where: { $0.id == entry })?.cards.first(where: { $0.id == card }),
              case .failsValidation(let why) = c.state, !c.needsShowAll || c.shownAll else { return }
        anywayQuestion = AnywayQuestion(entry: entry, card: card, message: OwlApplyAnyway.message(why))
    }

    func answerApplyAnyway(_ yes: Bool) {
        guard let q = anywayQuestion else { return }
        anywayQuestion = nil
        if yes { applyCard(entry: q.entry, card: q.card, ignoringCheck: true) }
    }

    func applyCard(entry: UUID, card: Int, ignoringCheck: Bool = false) {
        guard let i = entries.firstIndex(where: { $0.id == entry }),
              let j = entries[i].cards.firstIndex(where: { $0.id == card }) else { return }
        let card = entries[i].cards[j]
        let now = documentNow()
        // Checked again: the text or the language may have changed since the card was made (astra-479).
        let proposal = ignoringCheck ? card.proposal.ignoringCheck : now.checked(card.proposal)
        let state = proposal.state(text: now.text, generation: now.generation, readOnly: now.readOnly || now.large)
        entries[i].cards[j].state = state
        let ready = if case .ready = state { true } else { false }
        guard OwlEditReview.applyEnabled(ready: ready, needsShowAll: card.needsShowAll, hasShownAll: card.shownAll) else { return }
        switch apply(proposal) {
        case .applied:
            removeCard(entry: entry, card: card.id, note: String(localized: "Applied. Undo puts it back."))
        case .stale:
            entries.append(Entry(role: .note, text: String(localized: "The text changed since Cedric read it, so the edit wasn’t applied.")))
        case .refused:
            entries.append(Entry(role: .note, text: String(localized: "Couldn’t apply this edit here; ask again.")))
        }
        refreshCards()
    }

    private func removeCard(entry: UUID, card: Int, note: String) {
        guard let i = entries.firstIndex(where: { $0.id == entry }) else { return }
        entries[i].cards.removeAll { $0.id == card }
        entries.append(Entry(role: .note, text: note))
    }
}

/// "Section notes (6)" under the answer to a long document, closed at
/// first, as on the Mac: what Cedric noted for each part.
struct AskSectionNotes: View {
    let sections: [OwlChatSection]
    let colors: AskColors
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(sections.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(sections[i].title).font(.footnote.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(.init(LineCitations.linked(OwlCitations.displayText(sections[i].text)))).font(.footnote)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 4)
        } label: {
            Text(OwlChatSection.disclosureTitle(count: sections.count)).font(.footnote.weight(.semibold))
                .frame(minHeight: 44)
        }
        .foregroundStyle(colors.secondary)
        .tint(colors.accent)
        .accessibilityIdentifier("ask.sections")
    }
}

struct AskCedricView: View {
    /// VoiceOver names, the Mac's (0.5.1): the scope chip says what Cedric
    /// is asked about; the field is the question (its placeholder alone
    /// isn't a name).
    static var scopeAccessibilityLabel: String { String(localized: "Asking about") }
    static var questionAccessibilityLabel: String { String(localized: "Question for Cedric") }

    @ObservedObject var model: AskCedricModel
    /// Called by Done instead of dismissing, when the view is not in a sheet
    /// (the docked side panel on wide screens).
    var onDone: (() -> Void)? = nil
    /// The iPad side panel, offered as a sheet over the editor instead.
    /// Nil in the sheet itself.
    var onPopOut: (() -> Void)? = nil
    /// A "Line N" citation was tapped. The editor jumps; the text is not changed.
    var onJumpToLine: ((Int) -> Void)? = nil
    /// A tapped citation's line is no longer in the document.
    var onLineChanged: ((Int) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focused: Bool
    @State private var theme = AppSettings.theme
    @ScaledMetric(relativeTo: .title3) private var owlSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var introOwlSize: CGFloat = 52

    private static let endID = "ask.end"

    private var palette: EditorPalette { theme.palette(systemIsDark: colorScheme == .dark) }
    private var colors: AskColors { AskColors(palette) }

    var body: some View {
        let c = colors
        VStack(spacing: 0) {
            header(c)
            Rectangle().fill(c.hairline).frame(height: 1)
                .ignoresSafeArea(.container, edges: .horizontal)
            ScrollViewReader { proxy in
                ScrollView {
                    // A plain VStack: a LazyVStack mis-measured a long,
                    // streamed answer, so its end couldn't be scrolled to.
                    VStack(alignment: .leading, spacing: 14) {
                        if model.entries.isEmpty { intro(c) }
                        ForEach(model.entries) { e in row(e, c).id(e.id) }
                        Color.clear.frame(height: 1).id(Self.endID)
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                // The input bar sits under the scroll view's content, so the
                // last line scrolls clear of it; a soft fade above the bar.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [c.background.opacity(0), c.background], startPoint: .top, endPoint: .bottom)
                            .frame(height: 18)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .ignoresSafeArea(.container, edges: .horizontal)
                        inputBar(c)
                    }
                }
                .onChange(of: model.entries) { _, _ in proxy.scrollTo(Self.endID, anchor: .bottom) }
            }
        }
        .foregroundStyle(c.text)
        .tint(c.accent)
        .background(c.background.ignoresSafeArea())
        .environment(\.colorScheme, palette.isDark ? .dark : .light)
        .environment(\.openURL, links(in: nil))
        .presentationBackground(c.background)
        .onReceive(NotificationCenter.default.publisher(for: AppSettings.changed)) { _ in theme = AppSettings.theme }
        .task { await model.prepare() }
        // A file over the auto-review cap: asked for, so confirmed once (Cancel the default).
        .alert(model.capConfirmation?.title ?? "", isPresented: Binding(
            get: { model.capConfirmation != nil },
            set: { if !$0 && model.capConfirmation != nil { model.answerCapConfirmation(false) } })) {
            Button(String(localized: "Cancel"), role: .cancel) { model.answerCapConfirmation(false) }
            Button(String(localized: "Ask Cedric")) { model.answerCapConfirmation(true) }
                .accessibilityIdentifier("ask.capConfirm")
        } message: {
            Text(model.capConfirmation?.message ?? "")
        }
        .alert(String(localized: "Review a very long document?"), isPresented: Binding(
            get: { model.passesConfirmation != nil },
            set: { if !$0 && model.passesConfirmation != nil { model.answerPassesConfirmation(false) } })) {
            Button(String(localized: "Cancel"), role: .cancel) { model.answerPassesConfirmation(false) }
            Button(String(localized: "Continue")) { model.answerPassesConfirmation(true) }
                .accessibilityIdentifier("ask.passesConfirm")
        } message: {
            Text(model.passesConfirmation ?? "")
        }
        .alert(OwlApplyAnyway.title, isPresented: Binding(
            get: { model.anywayQuestion != nil },
            set: { if !$0 && model.anywayQuestion != nil { model.answerApplyAnyway(false) } })) {
            Button(String(localized: "Cancel"), role: .cancel) { model.answerApplyAnyway(false) }
            Button(OwlApplyAnyway.confirm) { model.answerApplyAnyway(true) }
                .accessibilityIdentifier("ask.applyAnywayConfirm")
        } message: {
            Text(model.anywayQuestion?.message ?? "")
        }
        .alert(model.onlineReview?.title ?? "", isPresented: Binding(
            get: { model.onlineReview != nil },
            set: { if !$0 && model.onlineReview != nil { model.answerOnlineReview(.cancel) } }), presenting: model.onlineReview) { review in
            if review.canHide {
                Button(String(localized: "Hide and Send")) { model.answerOnlineReview(.hide) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("ask.online.hide")
            }
            Button(review.sendTitle) { model.answerOnlineReview(.sendAnyway) }
                .accessibilityIdentifier("ask.online.send")
            Button(String(localized: "Cancel"), role: .cancel) { model.answerOnlineReview(.cancel) }
        } message: { review in
            Text(review.message(limit: 6))
        }
    }

    // MARK: Header

    private func header(_ c: AskColors) -> some View {
        HStack(spacing: 10) {
            // One owl at a time: the intro's big one, then this small one.
            if !model.entries.isEmpty {
                Image("Owl", bundle: .owlink).resizable().scaledToFit()
                    .frame(width: owlSize, height: owlSize)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(String(localized: "Ask Cedric")).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let t = model.engineLine {
                    Text(t).font(.caption).foregroundStyle(c.secondary).lineLimit(1)
                        .accessibilityIdentifier("ask.engine")
                }
            }
            Spacer(minLength: 8)
            if let onPopOut {
                Button(action: onPopOut) {
                    Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(c.accent)
                .accessibilityLabel(String(localized: "Show as Sheet"))
                .accessibilityIdentifier("ask.popOut")
            }
            Button {
                model.stop()
                if let onDone { onDone() } else { dismiss() }
            } label: {
                Text(String(localized: "Done")).font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(c.accent)
            .accessibilityIdentifier("ask.done")
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6)
        // Full width: the bar's colour runs under a side inset (the folded
        // iPhone Duo's vertical bar left a darker strip), the text stays inside.
        .background(c.bar.ignoresSafeArea(.container, edges: [.horizontal, .top]))
    }

    // MARK: Empty state

    private func intro(_ c: AskColors) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 12) {
                Image("Owl", bundle: .owlink).resizable().scaledToFit()
                    .frame(width: introOwlSize, height: introOwlSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Ask about this document.")).font(.headline)
                    if let t = model.engineTitle {
                        Text(model.enginePlace.map { String(localized: "Answered by \(t), on \($0).") }
                            ?? String(localized: "Answered by \(t).")).font(.footnote).foregroundStyle(c.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let why = model.unavailable {
                VStack(alignment: .leading, spacing: 8) {
                    Text(why).font(.footnote).foregroundStyle(c.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(String(localized: "Open Settings")) { model.openSettings() }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
            }
            if !model.actions.isEmpty {
                section(String(localized: "Quick actions"), c)
                FlowButtons(actions: model.actions, prose: model.prose, colors: c,
                            enabled: { model.actionEnabled($0) }) { model.quickAction($0) }
            }
            section(String(localized: "Try asking…"), c)
            VStack(spacing: 8) {
                ForEach(examples, id: \.self) { q in
                    Button { model.ask(q) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "text.bubble").foregroundStyle(c.accent).accessibilityHidden(true)
                            Text(q).font(.subheadline).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(c.chipFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(c.hairline, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(c.text)
                    .accessibilityIdentifier("ask.example")
                }
            }
            .disabled(model.unavailable != nil)
            .opacity(model.unavailable != nil ? 0.5 : 1)
        }
    }

    private func section(_ title: String, _ c: AskColors) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(c.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    /// A few starter questions, asked as typed.
    private var examples: [String] {
        if model.prose {
            return [String(localized: "What is this about, in two sentences?"),
                    String(localized: "Which parts are unclear or wordy?"),
                    String(localized: "Suggest a better opening line."),
                    String(localized: "What questions might a reader still have?")]
        }
        return [String(localized: "What does this file do?"),
                String(localized: "Are there any bugs here?"),
                String(localized: "How could this be simpler?"),
                String(localized: "What should I test first?")]
    }

    // MARK: Conversation

    @ViewBuilder private func row(_ e: AskCedricModel.Entry, _ c: AskColors) -> some View {
        switch e.role {
        case .user:
            Text(e.text).font(.body)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(c.userBubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
        case .owl:
            VStack(alignment: .leading, spacing: 8) {
                if e.text.isEmpty && model.running {
                    // Never a bare "…": the model may be loading or reading a whole file.
                    HStack(spacing: 8) {
                        AskTypingDots(color: c.secondary)
                        if let started = model.startedAt { AskWaitingLabel(startedAt: started, color: c.secondary) }
                    }
                } else {
                    Text(.init(LineCitations.linked(OwlCitations.displayText(e.text)))).font(.body).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .tint(c.accent)
                        .environment(\.openURL, links(in: e))
                        .accessibilityIdentifier("ask.answer")
                }
                if !e.sections.isEmpty { AskSectionNotes(sections: e.sections, colors: c).environment(\.openURL, links(in: e)) }
                ForEach(e.cards) { card in
                    AskEditCard(entry: e.id, card: card, count: e.cards.count, colors: c,
                                apply: { model.applyCard(entry: e.id, card: card.id) },
                                skip: { model.skipCard(entry: e.id, card: card.id) },
                                showAll: { model.showAll(entry: e.id, card: card.id) },
                                askAgain: { model.askAgain(entry: e.id) },
                                applyAnyway: { model.askApplyAnyway(entry: e.id, card: card.id) },
                                noteWidth: { model.noteWidth(entry: e.id, card: card.id, charsPerRow: $0) })
                }
                if model.lastInlineAnswer == e.id && !model.running && !e.cards.contains(where: { $0.state == .stale }) {
                    Button(String(localized: "Ask Again")) { model.askAgain(entry: e.id) }
                        .font(.footnote)
                        .accessibilityIdentifier("ask.again")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .scan:
            // The offline findings, labelled as on the Mac: no AI was involved.
            let scan = Self.scanRow(e.text)
            VStack(alignment: .leading, spacing: 4) {
                Text(scan.label)
                    .font(.footnote.weight(.semibold)).foregroundStyle(c.secondary)
                    .accessibilityAddTraits(.isHeader)
                Text(scan.body).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ask.scan")
        default:
            Text(e.text).font(.footnote).foregroundStyle(c.secondary)
        }
    }

    /// A tapped link in an answer: only a line citation does anything, and it goes to that line as it is now.
    private func links(in entry: AskCedricModel.Entry?) -> OpenURLAction {
        OpenURLAction { [onJumpToLine, onLineChanged, weak model] url in
            switch LineCitations.decision(for: url) {
            case .jumpToLine(let line):
                guard let entry, let model else { onJumpToLine?(line); return .handled }
                if let now = model.lineNow(line, in: entry) { onJumpToLine?(now) } else { onLineChanged?(line) }
                return .handled
            case .discard:
                return .discarded
            }
        }
    }

    /// The offline scan's row, as on the Mac: its label, then the summary
    /// (`ScriptSafety.summary`, with the truncation note when cut short).
    static func scanRow(_ text: String) -> (label: String, body: AttributedString) {
        let body = ScriptSafety.displayRuns(text).reduce(into: AttributedString()) { out, run in
            var part = AttributedString(run.text)
            if run.isCode { part.font = .callout.monospaced() }
            out += part
        }
        return (String(localized: "Offline scan (no AI)"), body)
    }

    // MARK: Input

    private func inputBar(_ c: AskColors) -> some View {
        let empty = model.question.trimmingCharacters(in: .whitespaces).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(model.scopes, id: \.self) { scope in
                    Button {
                        model.selectScope(scope)
                    } label: {
                        if scope == model.scope {
                            Label(scope.title, systemImage: "checkmark")
                        } else {
                            Text(scope.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(model.displayedScopeLabel).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(c.chipFill, in: Capsule())
                .overlay(Capsule().strokeBorder(c.hairline, lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Self.scopeAccessibilityLabel)
            .accessibilityValue(model.displayedScopeLabel)
            .accessibilityIdentifier("ask.scope")
            if let progress = model.reviewProgress {
                Text(progress)
                    .font(.caption)
                    .foregroundStyle(c.secondary)
                    .accessibilityIdentifier("ask.reviewProgress")
            }
            HStack(alignment: .bottom, spacing: 4) {
                TextField(String(localized: "Ask Cedric…"), text: $model.question, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit { model.ask(model.question) }
                    .padding(.leading, 14).padding(.vertical, 11)
                    .accessibilityLabel(Self.questionAccessibilityLabel)
                    .accessibilityIdentifier("ask.field")
                Group {
                    // Typing a new question while one runs: Send asks it,
                    // and the running one is abandoned (it doesn't wait).
                    if model.running && empty {
                        Button { model.stop() } label: {
                            Image(systemName: "stop.circle.fill").font(.title2)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .foregroundStyle(c.accent)
                        .accessibilityLabel(String(localized: "Stop"))
                    } else {
                        Button { model.ask(model.question) } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.title2)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .foregroundStyle(empty || model.unavailable != nil ? c.secondary.opacity(0.6) : c.accent)
                        .disabled(empty || model.unavailable != nil)
                        .accessibilityLabel(String(localized: "Send"))
                        .accessibilityIdentifier("ask.send")
                    }
                }
                .buttonStyle(.plain)
                .padding(.trailing, 2)
            }
            .background(c.field, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(focused ? c.accent.opacity(0.7) : c.hairline, lineWidth: 1))
        }
        // Close to the bottom safe area (the home indicator), riding the keyboard when it is up.
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
        .background(c.bar.ignoresSafeArea(.container, edges: [.bottom, .horizontal]).ignoresSafeArea(.keyboard, edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(c.hairline).frame(height: 1).ignoresSafeArea(.container, edges: .horizontal) }
    }
}

/// One proposed edit: the reason, the before/after lines, Apply and Skip.
/// Apply stays off until the proposal matches the live document and a long
/// replacement has been opened. Read-only never applies.
struct AskTypingDots: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func activeDot(at date: Date) -> Int {
        let step = floor(date.timeIntervalSince1970 / 0.3)
        return Int((step.truncatingRemainder(dividingBy: 3) + 3).truncatingRemainder(dividingBy: 3))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.3, paused: reduceMotion)) { context in
            let active = Self.activeDot(at: context.date)
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    Circle()
                        .fill(color)
                        .frame(width: 6, height: 6)
                        .opacity(reduceMotion || index == active ? 1 : 0.3)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: active)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Cedric is writing"))
            .accessibilityIdentifier("ask.thinking")
        }
    }
}

/// "Processing prompt… 12 s" while Cedric hasn't written anything yet
/// (OwlAskWaiting, as on the Mac).
struct AskWaitingLabel: View {
    let startedAt: Date
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text(OwlAskWaiting.label(elapsed: context.date.timeIntervalSince(startedAt)))
                .font(.footnote).foregroundStyle(color)
                .monospacedDigit()
                .accessibilityIdentifier("ask.waiting")
        }
    }
}

struct AskEditCard: View {
    let entry: UUID
    let card: AskCedricModel.Card
    let count: Int
    let colors: AskColors
    var apply: () -> Void
    var skip: () -> Void
    var showAll: () -> Void
    var askAgain: () -> Void
    var applyAnyway: () -> Void
    var noteWidth: (Int) -> Void
    /// The diff follows the text size, as the rest of the card does. Its
    /// characters per row do too: they decide whether Show all is needed.
    @ScaledMetric(relativeTo: .caption) private var diffSize: CGFloat = 12
    @State private var diffWidth: CGFloat = 0

    private var ready: Bool { if case .ready = card.state { return true }; return false }
    private var canApply: Bool { OwlEditReview.applyEnabled(ready: ready, needsShowAll: card.needsShowAll, hasShownAll: card.shownAll) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.footnote.weight(.semibold))
                Spacer(minLength: 4)
                // The app says whether an edit happened, not the model.
                Text(OwlProposalWording.badge)
                    .font(.caption2.weight(.semibold)).foregroundStyle(colors.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(colors.hairline, lineWidth: 1))
                    .accessibilityIdentifier("ask.card.badge")
            }
            if !reason.isEmpty {
                Text(reason).font(.footnote).foregroundStyle(colors.secondary)
            }
            if let failure = card.proposal.check.failureText {
                Text(failure).font(.footnote.weight(.semibold)).foregroundStyle(.red)
                    .accessibilityIdentifier("ask.card.failure")
            }
            if let warning = card.proposal.check.warningText {
                Text(warning).font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                    .accessibilityIdentifier("ask.card.warning")
            }
            if OwlEditInvisibles.contains(card.proposal.original) || OwlEditInvisibles.contains(card.proposal.replacement) {
                Text(OwlEditInvisibles.warning).font(.footnote.weight(.semibold)).foregroundStyle(.purple)
            }
            diff
            if card.needsShowAll && !card.shownAll {
                Button(String(localized: "Show all"), action: showAll)
                    .font(.footnote)
                    .accessibilityIdentifier("ask.showAll")
            }
            if case .stale = card.state {
                Text(card.proposal.staleText).font(.footnote).foregroundStyle(.orange)
                Button(String(localized: "Ask Again"), action: askAgain).font(.footnote)
            } else if case .readOnly = card.state {
                Text(String(localized: "This document is read-only, so the change can’t be applied.")).font(.footnote).foregroundStyle(.orange)
            }
            // Under one another where large text leaves no room beside.
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .font(.footnote)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(colors.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("ask.card")
    }

    @ViewBuilder private var buttons: some View {
        Button(String(localized: "Apply"), action: apply)
            .buttonStyle(.borderedProminent)
            .disabled(!canApply)
            .accessibilityIdentifier("ask.apply")
        Button(String(localized: "Skip"), action: skip)
            .accessibilityIdentifier("ask.skip")
        // Only when Owlink's own check is what keeps Apply off.
        if case .failsValidation = card.state {
            Button(OwlApplyAnyway.button, action: applyAnyway)
                .disabled(card.needsShowAll && !card.shownAll)
                .accessibilityIdentifier("ask.applyAnyway")
        }
    }

    var title: String {
        let lines = card.firstLine == card.lastLine
            ? String(localized: "line \(card.firstLine)")
            : String(localized: "lines \(card.firstLine)–\(card.lastLine)")
        if count > 1 { return String(localized: "Change \(card.id + 1) of \(count), \(lines)") }
        return card.firstLine == card.lastLine
            ? String(localized: "Proposed change to line \(card.firstLine)")
            : String(localized: "Proposed change to lines \(card.firstLine)–\(card.lastLine)")
    }

    /// The model's reason, worded as a proposal ("Fixed the typo" → "Proposed fix: the typo").
    var reason: String { OwlProposalWording.guardReason(card.proposal.reason) }

    /// What VoiceOver reads for the card (tests read it too).
    var label: String {
        var text = title + ", " + OwlProposalWording.badge
        if !reason.isEmpty { text += ": " + reason }
        if let failure = card.proposal.check.failureText { text += ". " + failure }
        if let warning = card.proposal.check.warningText { text += ". " + warning }
        text += ". " + card.proposal.spokenDiff
        return text
    }

    private var diff: some View {
        let rows = card.proposal.diffLines
        let cap: CGFloat = card.shownAll || !card.needsShowAll ? 220 : CGFloat(OwlEditReview.visibleRows) * diffSize * 1.5
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    let rendered = OwlEditInvisibles.render(row.text).text
                    let prefix = row.kind == .removed ? "- " : row.kind == .added ? "+ " : "  "
                    Text(prefix + rendered)
                        .font(.system(size: diffSize, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(row.kind == .removed ? Color.red.opacity(0.18) : row.kind == .added ? Color.green.opacity(0.18) : Color.clear)
                }
            }
            .background(GeometryReader { geo in
                Color.clear.preference(key: AskDiffWidth.self, value: geo.size.width)
            })
        }
        .frame(maxHeight: cap)
        .onPreferenceChange(AskDiffWidth.self) { diffWidth = $0; tellWidth() }
        .onChange(of: diffSize) { tellWidth() }
    }

    private func tellWidth() {
        let sample = ("0" as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: diffSize, weight: .regular)]).width
        guard sample > 0.5, diffWidth > 20 else { return }
        noteWidth(max(8, Int(diffWidth / sample)))
    }
}

private struct AskDiffWidth: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The view's colours, from the editor theme's palette.
struct AskColors {
    let background, text, secondary, accent, bar, field, hairline, chipFill, userBubble: Color

    init(_ p: EditorPalette) {
        let fg = Color(uiColor: UIColor(hex: p.foreground))
        let accent = Color(uiColor: UIColor(hex: p.caret))
        background = Color(uiColor: UIColor(hex: p.background))
        text = fg
        secondary = Color(uiColor: UIColor(hex: p.gutterForeground))
        self.accent = accent
        bar = Color(uiColor: UIColor(hex: p.statusBar))
        field = Color(uiColor: UIColor(hex: p.gutterBackground))
        hairline = fg.opacity(p.isDark ? 0.18 : 0.14)
        chipFill = accent.opacity(p.isDark ? 0.14 : 0.08)
        userBubble = accent.opacity(p.isDark ? 0.24 : 0.14)
    }
}

/// The quick actions as a wrapping row of chips.
struct FlowButtons: View {
    let actions: [OwlQuickAction]
    let prose: Bool
    let colors: AskColors
    /// Check for Risks works without an engine; the others need one.
    var enabled: (OwlQuickAction) -> Bool = { _ in true }
    let tap: (OwlQuickAction) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(actions, id: \.self) { a in
                Button { tap(a) } label: {
                    Text(a.title(prose: prose)).font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(colors.chipFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(colors.hairline, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(colors.text)
                .disabled(!enabled(a))
                .opacity(enabled(a) ? 1 : 0.5)
                .accessibilityIdentifier(a == .scriptSafety ? "ask.action.checkScript" : "ask.action")
            }
        }
    }
}

/// Lays its children out left to right, wrapping onto new rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(range: Range<Int>, height: CGFloat, sizes: [CGSize])] {
        var result: [(range: Range<Int>, height: CGFloat, sizes: [CGSize])] = []
        var start = 0, x: CGFloat = 0, h: CGFloat = 0
        var sizes: [CGSize] = []
        for (i, v) in subviews.enumerated() {
            var s = v.sizeThatFits(.unspecified)
            if s.width > width { s = v.sizeThatFits(ProposedViewSize(width: width, height: nil)); s.width = min(s.width, width) }
            if i > start && x + spacing + s.width > width {
                result.append((start..<i, h, sizes))
                start = i; x = 0; h = 0; sizes = []
            }
            x += (i > start ? spacing : 0) + s.width
            h = max(h, s.height)
            sizes.append(s)
        }
        if start < subviews.count { result.append((start..<subviews.count, h, sizes)) }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rs = rows(width, subviews)
        let used = rs.map { $0.sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max($0.sizes.count - 1, 0)) }.max() ?? 0
        let height = rs.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rs.count - 1, 0))
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for r in rows(bounds.width, subviews) {
            var x = bounds.minX
            for (k, i) in r.range.enumerated() {
                let s = r.sizes[k]
                subviews[i].place(at: CGPoint(x: x, y: y + (r.height - s.height) / 2), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += r.height + spacing
        }
    }
}
