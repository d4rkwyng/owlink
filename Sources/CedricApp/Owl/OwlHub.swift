import AppKit
import CedricCore
import CedricAI

/// App-wide owl state: the provider registry, the coordinator (dedupe,
/// snooze, throttle) and the one timer that asks for hints. Each tab has
/// its own `OwlController` for the views.
@MainActor
final class OwlHub {
    static let shared = OwlHub()

    let registry = OwlProviderRegistry()
    let coordinator: OwlCoordinator
    private var queryTimer: Timer?
    private weak var activeTab: EditorWindowController?
    private var querying = false
    private let env = DevEnvironment.values
    /// Called after a hint is shown (the in-process check).
    var onPresent: ((EditorWindowController, OwlHint) -> Void)?
    /// The local-AI provider (Cedric AI…), off by default.
    let ai: LocalAIOwlBridge
    /// Tabs whose context the AI scheduler should see, sent together on a
    /// short trailing timer so typing and scrolling never pay for it.
    private var aiPending: [UUID: WeakTab] = [:]
    private var aiFeedTimer: Timer?
    static let aiFeedDelay: TimeInterval = 0.3

    private init() {
        coordinator = OwlCoordinator(registry: registry)
        ai = LocalAIOwlBridge(registry: registry, automaticSend: coordinator.automaticSend, makeProvider: AIStore.makeProvider,
                               serverConsent: { s in LocalAISettings.hasServerConsent(for: s.baseURL, in: AIStore.defaultsAnyThread()) })
        // Dev/test knobs, not saved.
        if let v = env["CEDRIC_OWL_INTERVAL"].flatMap(Double.init) { coordinator.queryInterval = v }
        if let v = env["CEDRIC_OWL_PAUSE"].flatMap(Double.init) { coordinator.typingPause = v }
        if env["CEDRIC_OWL_RESET"] == "1" { coordinator.resetNeverShown(); coordinator.endQuiet() }
        registry.register(RulesHintProvider())
        registry.onChange = { [weak self] in self?.applySource() }
        applySource()
        NotificationCenter.default.addObserver(forName: .cedricOwlSettingsChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { OwlHub.shared.settingsChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { OwlHub.shared.schedule(); OwlHub.shared.appActiveChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { OwlHub.shared.appActiveChanged() }
        }
        NotificationCenter.default.addObserver(forName: .cedricBuiltInModelUnhealthy, object: nil, queue: .main) { n in
            let seconds = n.userInfo?["seconds"] as? Int ?? Int(BuiltInWatchdog.seconds)
            MainActor.assumeIsolated { OwlHub.shared.builtInModelUnhealthy(seconds: seconds) }
        }
        coordinator.onQuietEnd = { [weak self] in self?.endQuiet() }
        ai.isQuiet = { [send = coordinator.automaticSend] in send.isQuiet() }
        coordinator.automaticSend.setGrammarProseOn { Settings.checkGrammarNow }
        ai.onThinking = { [weak self] id, on in self?.tab(for: id)?.owl?.setThinking(on) }
        ai.onHints = { [weak self] ctx, hints in self?.presentAI(hints, context: ctx) }
        ai.onAskedCheckEnded = { [weak self] id, outcome in self?.askedCheckEnded(id, outcome) }
        ai.onStateChange = { [weak self] in self?.applySource() }
        ai.onConsentNeeded = { [weak self] s in self?.presentServerConsent(s) }
        OwlView.statusProvider = { OwlHub.shared.ai.statusLine() }
        appActiveChanged()
        // Checks only (a release build drops CEDRIC_*): a run that is about the owl, not the consent
        // notice, records the app's own approval for the server it will use, in its own check suite,
        // before the AI is applied (the notice would otherwise open at launch).
        let suite = env["CEDRIC_AI_DEFAULTS"] ?? ""
        if env["CEDRIC_AI_GRANT_CONSENT"] == "1", CheckIsolation.isCheckSuiteName(suite) || suite.hasPrefix("cedric-owl-check-") {
            LocalAISettings.recordServerConsent(in: AIStore.defaults, for: AIStore.load().baseURL)
        }
        let saved = AIStore.load()
        if saved.enabled { Task { @MainActor in await self.ai.apply(saved) } }
    }

    // MARK: Local AI

    /// Saves new AI settings and applies them. Turning the AI on (it was
    /// off, and the engine is now running) selects "Rules + AI". A change
    /// while it is already on leaves a Rules choice the user made.
    func applyAISettings(_ s: LocalAISettings) async {
        let wasActive = ai.isActive
        AIStore.save(s)
        await ai.apply(s)
        let source = Settings.shared.owlHintSource.afterAIApply(wasActive: wasActive, isActive: ai.isActive)
        if source != Settings.shared.owlHintSource { Settings.shared.owlHintSource = source }
    }

    /// Notices shown for a built-in load that hung (checks).
    private(set) var unhealthyNotices = 0

    /// The built-in model did not finish loading within the watchdog's
    /// limit: say so once in the front tab's owl bubble (no alert, no
    /// focus change). Automatic AI is already off (BuiltInSession); the
    /// popover's status line says so too.
    func builtInModelUnhealthy(seconds: Int) {
        unhealthyNotices += 1
        applySource()
        let target = activeTab ?? tabs.first { $0.window?.isKeyWindow == true } ?? tabs.first
        target?.owl?.showNotice(
            id: OwlController.builtInUnhealthyID,
            title: String(localized: "The built-in model didn’t finish loading"),
            detail: String(localized: "It was still loading after \(seconds) seconds. Automatic AI is off for now; rules hints keep working. Ask Cedric or Review can try it once more, or restart Owlink."))
    }

    func appActiveChanged() {
        ai.setAppActive(NSApp.isActive || OwlController.assumeVisible)
    }

    private func tab(for id: UUID) -> EditorWindowController? { tabs.first { $0.doc.id == id } }

    /// The editor scrolled: the AI sees the new visible text (same generation).
    func visibleChanged(in tab: EditorWindowController) { feedAI(tab) }

    func closed(_ tab: EditorWindowController) {
        aiPending[tab.doc.id] = nil
        coordinator.automaticSend.setHintsOff(tab.doc.id, false)
        coordinator.documentClosed(tab.doc.id)
        ai.documentClosed(tab.doc.id)
    }

    /// A context waiting for the feed timer is dropped (over the cap).
    func dropPendingFeed(_ id: UUID) { aiPending[id] = nil }

    /// Automatic checks are on for a server nobody confirmed (the address moved to a new one): ask. Until
    /// Confirm, nothing is sent on its own and the owl's status line says why. Cancel leaves it held.
    private func presentServerConsent(_ s: LocalAISettings) {
        guard let server = s.consentServerName else { return }
        Self.consentPromptsShown += 1
        let alert = NSAlert()
        alert.messageText = LocalAISettings.consentTitle(server: server)
        alert.informativeText = LocalAISettings.consentMessage(server: server)
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Confirm"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let url = s.baseURL
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            LocalAISettings.recordServerConsent(in: AIStore.defaults, for: url)
            self?.ai.consentChanged()
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow { alert.beginSheetModal(for: window) { r in MainActor.assumeIsolated { finish(r) } } }
        else { finish(alert.runModal()) }
    }

    /// How many automatic-checks consent prompts (the server notice and the one-time re-consent prompt) were opened (checks).
    static var consentPromptsShown = 0

    /// The one-time re-consent prompt is on screen (one at a time, app-wide).
    private var reconsentShowing = false

    /// An automatic check on a server that was on under the old notice
    /// would send now, but the new notice isn't confirmed: ask once, in a
    /// sheet on this document's window (not app-modal). Nothing is sent
    /// while it is open (automatic checks are held off until Confirm).
    /// Confirm records the notice and lets the check go; Not now leaves
    /// automatic checks off and never asks again for this notice.
    private func presentReconsentIfNeeded(for tab: EditorWindowController) {
        guard !reconsentShowing, AIStore.env["CEDRIC_AI_AUTO"] == nil,
              LocalAISettings.reconsentPromptNeeded(in: AIStore.defaults),
              let window = tab.window, window.isVisible, window.attachedSheet == nil,
              let server = AIStore.load().consentServerName ?? LocalAISettings.load(from: AIStore.defaults).consentServerName
        else { return }
        reconsentShowing = true
        Self.consentPromptsShown += 1
        let alert = NSAlert()
        alert.messageText = LocalAISettings.consentTitle(server: server)
        alert.informativeText = LocalAISettings.consentMessage(server: server) + "\n\n"
            + LocalAISettings.reconsentNote(settingsPath: "Settings › Cedric")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Confirm"))
        alert.addButton(withTitle: String(localized: "Not now"))
        // Ignore keys for the first second (a space typed as it appears must
        // not answer it): the buttons stay disabled, then Not now, the safe
        // answer, takes the focus.
        let gate = ReconsentSheetGate()
        alert.buttons.forEach { $0.isEnabled = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + ReconsentSheetGate.inputDelay) { [weak alert] in
            guard let alert else { return }
            alert.buttons.forEach { $0.isEnabled = true }
            alert.window.makeFirstResponder(alert.buttons.last)
        }
        alert.beginSheetModal(for: window) { [weak self, weak tab] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reconsentShowing = false
                let choice: ReconsentSheetGate.Choice = response == .alertFirstButtonReturn ? .confirm : .notNow
                // Too early (the sheet was torn down inside the delay): nothing
                // is recorded and the prompt stays due.
                let outcome = gate.respond(choice, in: AIStore.defaults)
                guard outcome != .ignored else { return }
                let confirmed = outcome == .confirmed
                Task { @MainActor in
                    await self.applyAISettings(AIStore.load())
                    if confirmed, let tab { self.feedAI(tab) }
                }
            }
        }
    }

    private func feedAI(_ tab: EditorWindowController) {
        if ai.isActive, !ai.isAutomatic, !ai.isPaused, enabled, tab.owl != nil, !tab.owlIdleForSpeed, !tab.autoReviewCapped {
            presentReconsentIfNeeded(for: tab)
        }
        // Automatic checks off (Intel's default), or the document over the
        // auto-review cap: nothing is fed, no context is built, except
        // while an asked-for check runs for this tab (an edit cancels it).
        queueAIContext(tab)
    }

    /// Queues `tab`'s current context for the feed timer, if the AI may see it now.
    private func queueAIContext(_ tab: EditorWindowController) {
        guard ai.isActive, ai.wantsContext(for: tab.doc.id), !ai.isPaused, !coordinator.automaticSend.isQuiet(), enabled, tab.owl != nil, !tab.owlIdleForSpeed else { return }
        aiPending[tab.doc.id] = WeakTab(tab: tab)
        guard aiFeedTimer?.isValid != true else { return }
        let t = Timer(timeInterval: Self.aiFeedDelay, repeats: false) { _ in
            MainActor.assumeIsolated { OwlHub.shared.flushAIFeed() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        aiFeedTimer = t
    }

    private func flushAIFeed() {
        aiFeedTimer = nil
        let pending = aiPending.values.compactMap(\.tab)
        aiPending = [:]
        for tab in pending where tab.owl != nil && !tab.owlIdleForSpeed { ai.contextChanged(tab.owlContextWindow(sent: true).context) }
    }

    /// A tab entered or left large mode: the AI forgets it (or may see it
    /// again), and its pending rules query is dropped.
    func largeModeChanged(_ tab: EditorWindowController) {
        let idle = tab.owlIdleForSpeed
        if idle { aiPending[tab.doc.id] = nil }
        ai.setLargeDocument(tab.doc.id, idle)
        tab.owl?.setThinking(false)
    }

    /// The owl was clicked: in large mode that's the only time the rules
    /// look (at the visible window only, as always).
    func userAsked(in tab: EditorWindowController, nothing: @escaping @MainActor () -> Void) {
        guard enabled, let owl = tab.owl, owl.bubble == nil, !querying else { nothing(); return }
        let window = tab.owlContextWindow(cap: OwlContextWindow.offlineByteCap)
        let facts = tab.owlFacts(wholeDocument: window.isWholeDocument, textStart: window.offset)
        querying = true
        Task { @MainActor in
            let hint = await coordinator.queryNow(window, facts: facts) { [weak tab] in
                (tab?.textView.textStorage?.length ?? -1, tab?.doc.changeCount ?? -1)
            }
            querying = false
            if let hint, tab.owl === owl, owl.bubble == nil, !owl.popoverShown {
                owl.present(hint, context: window.context)
                onPresent?(tab, hint)
            } else {
                nothing()
            }
        }
    }

    /// "Ask AI Now" in the owl's popover: one AI check of what's in view,
    /// whatever the schedule (the only way the AI is asked when automatic
    /// checks are off). Not in large mode. Over the auto-review cap only
    /// once the user confirmed (`confirmAskingCedric`).
    var canAskAI: Bool { enabled && ai.canCheckNow }

    @discardableResult
    func askAI(in tab: EditorWindowController) -> Bool {
        guard canAskAI, tab.owl != nil, !tab.owlIdleForSpeed else { return false }
        guard !tab.autoReviewCapped || tab.autoReviewAskConfirmed else { return false }
        return ai.checkNow(tab.owlContextWindow(sent: true).context)
    }

    /// Hints from the AI scheduler: same dedupe/snooze/range checks as the
    /// rules, then the same bubble. Dropped while a bubble or the popover
    /// is up, while Ask Cedric is busy with the owl, or when the source
    /// isn't "Rules + AI".
    private func presentAI(_ hints: [OwlHint], context: OwlContext) {
        guard enabled, let tab = tab(for: context.documentID), let owl = tab.owl,
              owl.bubble == nil, !owl.popoverShown, !owl.chatBusy else { return }
        let length = tab.textView.textStorage?.length ?? -1
        guard let hint = coordinator.acceptAI(hints, context: context, length: length, generation: tab.doc.changeCount,
                                              userAsked: ai.isAsked(context.documentID)) else { return }
        owl.present(hint, context: context)
        onPresent?(tab, hint)
    }

    /// Ask AI Now ended. Its hint is up, or the owl says why there is none:
    /// the popover with the status line closed when the check began.
    private func askedCheckEnded(_ id: UUID, _ outcome: OwlScheduler.Outcome) {
        guard enabled, let owl = tab(for: id)?.owl, owl.bubble == nil, !owl.popoverShown, !owl.chatBusy,
              let note = LocalAIOwlBridge.askedCheckNote(outcome) else { return }
        owl.showNotice(id: OwlController.askedCheckID, title: note, detail: "")
    }

    var enabled: Bool { Settings.shared.showOwl }

    /// "Rules + AI" only counts once an AI provider has registered.
    private func applySource() {
        coordinator.source = registry.hasAIProvider ? Settings.shared.owlHintSource : .rules
        coordinator.automaticSend.setAutomaticOn(ai.sendsAutomatically)
        ai.setPaused(!(enabled && coordinator.source == .rulesAndAI))
    }

    private var tabs: [EditorWindowController] { (NSApp.delegate as? AppDelegate)?.tabs ?? [] }

    private func settingsChanged() {
        applySource()
        for t in tabs { t.setOwlVisible(enabled) }
        if !enabled { queryTimer?.invalidate(); queryTimer = nil }
    }

    // MARK: Asking

    /// An edit, an open, a save or a file change in `tab`.
    func activity(in tab: EditorWindowController) {
        guard enabled else { return }
        activeTab = tab
        coordinator.noteActivity()
        schedule()
        feedAI(tab)
    }

    /// A document was opened: schedule an initial offline rules pass promptly
    /// (without waiting for the 30 s edit queryInterval).
    func documentOpened(_ tab: EditorWindowController) {
        guard enabled else { return }
        activeTab = tab
        coordinator.noteOpen(documentID: tab.doc.id)
        schedule()
        feedAI(tab)
    }

    /// A tab became key: make it active and resume any pending check that
    /// deferred while the window was not yet visible/key.
    func tabActivated(_ tab: EditorWindowController) {
        guard enabled else { return }
        activeTab = tab
        if coordinator.pending { schedule() }
    }

    /// "Quiet for 1 hour": no queries, and no text goes to the AI either. A
    /// context already waiting for the feed timer is dropped.
    func startQuiet(for seconds: TimeInterval) {
        coordinator.quiet(for: seconds)
        ai.quietBegan()
        aiPending = [:]
        aiFeedTimer?.invalidate()
        aiFeedTimer = nil
    }

    func endQuiet() {
        coordinator.endQuiet()
        queryTimer?.invalidate()
        queryTimer = nil
        schedule()
        // The scheduler dropped its contexts when Quiet began: feed every open tab's current one.
        for tab in tabs { queueAIContext(tab) }
    }

    /// One timer at the coordinator's due date. Typing doesn't move it: when
    /// it fires early it sets itself again for the new due date.
    func schedule() {
        guard enabled, !querying, queryTimer?.isValid != true, let due = coordinator.nextDueDate else { return }
        let t = Timer(fire: max(due, Date().addingTimeInterval(0.05)), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { OwlHub.shared.fire() }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        queryTimer = t
    }

    private func fire() {
        queryTimer = nil
        guard enabled, let tab = activeTab, let owl = tab.owl, owl.canAnimate else { return } // resumes on activation
        guard !tab.owlIdleForSpeed else { return } // large mode: only when clicked (userAsked)
        guard coordinator.isDue else { schedule(); return }
        // One bubble at a time, and none while Ask Cedric is busy with
        // him: the next edit asks again.
        guard owl.bubble == nil, !owl.popoverShown, !owl.chatBusy else { return }
        let window = tab.owlContextWindow(cap: OwlContextWindow.offlineByteCap)
        let facts = tab.owlFacts(wholeDocument: window.isWholeDocument, textStart: window.offset)
        // Fast: the AI's registry entry answers nothing here; the AI
        // scheduler asks the model on its own and shows "thinking" then.
        querying = true
        Task { @MainActor in
            let hint = await coordinator.queryIfDue(window, facts: facts) { [weak tab] in
                (tab?.textView.textStorage?.length ?? -1, tab?.doc.changeCount ?? -1)
            }
            querying = false
            if let hint, tab.owl === owl, owl.bubble == nil {
                owl.present(hint, context: window.context)
                onPresent?(tab, hint)
            } else if hint == nil, tab.owl === owl, owl.bubble == nil, tab.spelling.offerAfterPause(), let shown = owl.bubble?.hint {
                // Nothing from the rules: typos, on the same pause (after
                // an edit, or once after a prose document opens).
                onPresent?(tab, shown)
            }
            schedule()
        }
    }
}

struct WeakTab { weak var tab: EditorWindowController? }
