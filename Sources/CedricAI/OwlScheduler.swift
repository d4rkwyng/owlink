import Foundation
import CedricCore

/// "Only checks so often." Decides when a provider is asked, per document:
///
/// - only after typing pauses for `pauseDelay` (5 s), and only once the
///   document has been open and untouched for `minIdle` (10 s in the app);
/// - never for a document marked large (`setLargeDocument`): its text
///   isn't sent and, for the built-in engine, no model is loaded;
/// - never on its own for a document over the auto-review cap
///   (`setAutoReviewCapped`, `AutoReviewCap`: 100 KB or 2,000 lines): no
///   timer is armed for it, so no model is loaded because it was opened,
///   saved or left idle. `checkNow` (the user asking, after the app's
///   confirmation) still works;
/// - never on its own while the provider's `OwlAutomaticGate` says no
///   (the built-in engine before the user has loaded its model this
///   session, or after a load hung): the provider is not asked, so no
///   model is loaded because a file was opened, saved or left idle.
///   Rules hints are not affected; `checkNow` still works;
/// - never on its own while `sendAllowed` says no (Quiet for 1 Hour, Never,
///   "Not in This File", automatic checks off), asked again at the moment
///   the request would go out, so a hint queued before Quiet began sends
///   nothing after it. `checkNow` is not affected;
/// - never when the text has fewer than `HintPrompt.minimumHintCharacters`
///   non-whitespace characters: an empty document has nothing to check,
///   and asking invents a problem;
/// - at most once per `minInterval` (90 s) per document;
/// - never while the app is inactive, in Low Power Mode, or on battery
///   below `minimumBattery` (20 %);
/// - never twice for the same `editGeneration`;
/// - each request is hard-capped at `timeout` (20 s) and cancelled as soon
///   as the document is edited again.
///
/// Results for a generation that is no longer current are dropped.
///
/// With `Config.automatic` off (the default on Intel Macs) none of the
/// above fires on its own: nothing is armed and only `checkNow` (the user
/// asking) starts a request.
public actor OwlScheduler {
    public struct Config: Sendable, Equatable {
        public var pauseDelay: TimeInterval
        public var minInterval: TimeInterval
        public var timeout: TimeInterval
        public var minimumBattery: Int
        /// The document must have been open, and untouched, at least this
        /// long (whichever of this and `pauseDelay` is longer applies to edits).
        public var minIdle: TimeInterval
        /// False: no timers at all; only `checkNow` starts a request
        /// (Intel's default, `LocalAISettings.automaticChecks`).
        public var automatic: Bool

        public init(pauseDelay: TimeInterval = 5, minInterval: TimeInterval = 90,
                    timeout: TimeInterval = 20, minimumBattery: Int = 20, minIdle: TimeInterval = 0, automatic: Bool = true) {
            self.automatic = automatic
            self.pauseDelay = pauseDelay
            self.minIdle = minIdle
            self.minInterval = minInterval
            self.timeout = timeout
            self.minimumBattery = minimumBattery
        }
    }

    public enum Gate: Sendable, Equatable {
        case fire
        /// Automatic checks are off in the config: only `checkNow` starts a request.
        case automaticOff
        case typing(remaining: TimeInterval)
        case throttled(remaining: TimeInterval)
        case inactive
        case power
        case alreadyAsked
        case busy
        case unknownDocument
        /// Marked large (too big or with very long lines): never asked.
        case largeDocument
        /// Empty, or under `HintPrompt.minimumHintCharacters` non-whitespace
        /// characters: never asked, by any engine.
        case tooShort
        /// Over `AutoReviewCap`: never asked on its own; `checkNow` only.
        case autoReviewCapped
        /// The provider can't be used automatically yet (`OwlAutomaticGate`:
        /// the built-in model isn't loaded by the user this session, or a
        /// load hung). Not re-armed; the next edit or scroll looks again.
        case needsExplicitLoad
        /// `sendAllowed` says no (Quiet, Never, hints off for the file).
        /// Not re-armed; the next edit or scroll looks again.
        case sendNotAllowed
    }

    public enum Outcome: Sendable, Equatable {
        case delivered(count: Int)
        case timedOut
        /// The engine or its server didn't answer, or answered with an error (astra-819).
        case failed
        case cancelled
        case stale
    }

    struct Doc {
        var context: OwlContext
        var opened: TimeInterval
        var lastEdit: TimeInterval
        var lastFire: TimeInterval?
        var askedGeneration: Int?
        /// Quiet began after `context` was fed: it may no longer be the text in the editor, so
        /// nothing automatic sends it. A fresh `contextChanged` (or an asked-for check) clears it.
        var stale = false
        var timer: Task<Void, Never>?
        var inflight: Task<Void, Never>?
    }

    let provider: any OwlHintProvider
    public private(set) var config: Config
    let clock: any OwlClock
    let power: any PowerSource
    let deliver: @Sendable (OwlContext, [OwlHint]) async -> Void
    let onOutcome: (@Sendable (UUID, Outcome) -> Void)?
    /// The same for a request the user asked for (`checkNow`), before `onOutcome`.
    let onAskedOutcome: (@Sendable (UUID, Outcome) -> Void)?
    /// Called when a request starts (the owl's "thinking" pose); every
    /// start is followed by exactly one `onOutcome`.
    let onStart: (@Sendable (OwlContext) -> Void)?
    /// May this document be sent on its own now? (`AutomaticSend.allowed`.)
    /// Read when a request is about to go out. Not consulted for `checkNow`.
    let sendAllowed: @Sendable (UUID) -> Bool
    /// Asked by the client with the address it is about to POST to, for an automatic request only (G70-1).
    let consent: SendGate.Consent?
    /// How many times Quiet has begun (`AutomaticSend.quietEpoch`). A request captures it when it starts.
    let quietEpoch: @Sendable () -> Int

    var docs: [UUID: Doc] = [:]
    /// Documents in large mode: ignored until unmarked.
    public private(set) var largeDocuments: Set<UUID> = []
    /// Documents over the auto-review cap: no timer, only `checkNow`.
    public private(set) var autoReviewCapped: Set<UUID> = []
    public private(set) var appActive = true
    /// How many requests were started, for tests and the budget log.
    public private(set) var requestCount = 0
    /// Automatic checks that were due but not made (`.needsExplicitLoad`).
    public private(set) var gatedAutomatic = 0

    public init(provider: any OwlHintProvider, config: Config = Config(),
                clock: any OwlClock = SystemClock(), power: any PowerSource = SystemPowerSource(),
                onOutcome: (@Sendable (UUID, Outcome) -> Void)? = nil,
                onAskedOutcome: (@Sendable (UUID, Outcome) -> Void)? = nil,
                onStart: (@Sendable (OwlContext) -> Void)? = nil,
                sendAllowed: @escaping @Sendable (UUID) -> Bool,
                quietEpoch: @escaping @Sendable () -> Int = { 0 },
                consent: SendGate.Consent? = nil,
                deliver: @escaping @Sendable (OwlContext, [OwlHint]) async -> Void) {
        self.provider = provider
        self.config = config
        self.clock = clock
        self.power = power
        self.onOutcome = onOutcome
        self.onAskedOutcome = onAskedOutcome
        self.onStart = onStart
        self.sendAllowed = sendAllowed
        self.consent = consent
        self.quietEpoch = quietEpoch
        self.deliver = deliver
    }

    // MARK: Inputs from the app

    /// Call on every edit (new generation) and on scroll (same generation,
    /// new visible text). An edit cancels the document's in-flight request
    /// and restarts the pause timer; a scroll only refreshes the context.
    public func contextChanged(_ context: OwlContext) {
        let now = clock.now
        let id = context.documentID
        if largeDocuments.contains(id) { return }
        if autoReviewCapped.contains(id) {
            // Never armed. Only an asked-for check's context is kept up to
            // date, so an edit still cancels it.
            guard var doc = docs[id] else { return }
            if context.editGeneration != doc.context.editGeneration {
                doc.lastEdit = now
                doc.inflight?.cancel()
                doc.inflight = nil
            }
            doc.context = context
            doc.stale = keptOnlyForAsked(id)
            doc.timer?.cancel()
            doc.timer = nil
            docs[id] = doc
            return
        }
        if var doc = docs[id] {
            let isEdit = context.editGeneration != doc.context.editGeneration
            doc.context = context
            doc.stale = keptOnlyForAsked(id)
            if isEdit {
                doc.lastEdit = now
                doc.inflight?.cancel()
                doc.inflight = nil
            }
            docs[id] = doc
            if isEdit || doc.timer == nil { arm(id, after: isEdit ? idleDelay : remainingWait(doc, now)) }
        } else {
            docs[id] = Doc(context: context, opened: now, lastEdit: now, stale: keptOnlyForAsked(id))
            arm(id, after: idleDelay)
        }
    }

    /// Nothing automatic may be sent now, so this text came only so that an edit cancels an asked-for check. What is
    /// deleted after that check is not fed any more: the text must not go out once automatic checks are on again
    /// (astra-699). The next edit or scroll then brings the text as it is.
    private func keptOnlyForAsked(_ id: UUID) -> Bool { !config.automatic || !sendAllowed(id) }

    /// Typing must pause this long.
    private var idleDelay: TimeInterval { max(config.pauseDelay, config.minIdle) }

    /// Quiet for 1 Hour began. The app feeds no context during Quiet, so every context held
    /// now (and any timer armed with it) can be out of date by the time Quiet ends: cancel the
    /// timers and mark each document stale. Nothing automatic sends a stale document; the
    /// context the app re-feeds on Resume (or the next edit) replaces it. A request already
    /// in flight is left alone here: it may still be waiting on the server's name lookup, and
    /// the client asks the gate and the Quiet epoch again right before the POST (`SendGate.mayRetry`),
    /// so one that has not gone out yet is dropped.
    public func quietBegan() {
        for id in Array(docs.keys) {
            docs[id]?.timer?.cancel()
            docs[id]?.timer = nil
            docs[id]?.stale = true
        }
    }

    /// Large mode on: forget the document (cancelling anything in flight)
    /// and ignore its contexts until it's unmarked.
    public func setLargeDocument(_ id: UUID, _ large: Bool) {
        if large {
            documentClosed(id)
            largeDocuments.insert(id)
        } else {
            largeDocuments.remove(id)
        }
    }

    /// Over the auto-review cap (`AutoReviewCap`) or back under it. Going
    /// over (on open, or an edit made it so, which cancels a check anyway)
    /// forgets the document, cancelling its timer and anything in flight,
    /// as for large mode. Back under: its next context is a fresh open.
    public func setAutoReviewCapped(_ id: UUID, _ capped: Bool) {
        if capped {
            guard !autoReviewCapped.contains(id) else { return }
            docs[id]?.timer?.cancel()
            docs[id]?.inflight?.cancel()
            docs[id] = nil
            autoReviewCapped.insert(id)
        } else {
            guard autoReviewCapped.remove(id) != nil else { return }
            if docs[id]?.inflight == nil { docs[id]?.timer?.cancel(); docs[id] = nil }
        }
    }

    /// From NSApplication didBecomeActive / didResignActive. Going inactive
    /// cancels everything in flight; coming back re-arms the timers.
    public func setAppActive(_ active: Bool) {
        appActive = active
        for id in docs.keys {
            if active {
                if autoReviewCapped.contains(id) { continue }
                if docs[id]?.askedGeneration != docs[id]?.context.editGeneration {
                    arm(id, after: config.pauseDelay)
                }
            } else {
                docs[id]?.timer?.cancel(); docs[id]?.timer = nil
                if let task = docs[id]?.inflight {
                    // Interrupted before an answer: that generation may be asked again.
                    task.cancel()
                    docs[id]?.inflight = nil
                    docs[id]?.askedGeneration = nil
                }
            }
        }
    }

    public func documentClosed(_ id: UUID) {
        largeDocuments.remove(id)
        autoReviewCapped.remove(id)
        docs[id]?.timer?.cancel()
        docs[id]?.inflight?.cancel()
        docs[id] = nil
    }

    /// New pause, interval, timeout or automatic flag. In-flight checks keep
    /// running. Pause timers are armed again from the new config, or dropped
    /// when automatic checks are off.
    public func updateConfig(_ config: Config) {
        self.config = config
        let now = clock.now
        for id in Array(docs.keys) {
            docs[id]?.timer?.cancel()
            docs[id]?.timer = nil
            if !config.automatic { docs[id]?.stale = true }   // nothing is fed from here on
            guard config.automatic, !autoReviewCapped.contains(id), let doc = docs[id], !doc.stale, doc.inflight == nil else { continue }
            guard doc.askedGeneration != doc.context.editGeneration else { continue }
            arm(id, after: remainingWait(doc, now))
        }
    }

    /// The provider is going away (AI switched off, settings changed):
    /// cancel every timer and request and forget the documents.
    public func shutdown() {
        for id in Array(docs.keys) { documentClosed(id) }
    }

    /// Asked for (the user clicked "Ask AI Now"): starts a request for
    /// `context` now, whatever the typing pause, the interval, the power
    /// state or `minIdle` say, and also for a document over the
    /// auto-review cap (the app confirms with the user first). Still never
    /// for a large document or one with almost no text, and an edit still
    /// cancels it. False when it
    /// didn't start (large, too short, or a request for this generation
    /// is already running).
    @discardableResult
    public func checkNow(_ context: OwlContext) -> Bool {
        let id = context.documentID
        if largeDocuments.contains(id) { return false }
        if !HintPrompt.hasEnoughText(context.text) { return false }
        let now = clock.now
        var doc = docs[id] ?? Doc(context: context, opened: now, lastEdit: now)
        if doc.inflight != nil, doc.context.editGeneration == context.editGeneration { return false }
        doc.inflight?.cancel()
        doc.inflight = nil
        doc.timer?.cancel()
        doc.timer = nil
        doc.context = context
        // An asked-for snapshot taken while automatic sends are closed (Quiet, Not in This
        // File, automatic off) stays stale for the automatic path: it is sent once, because
        // the user asked, and never again by a timer. Only a context the app feeds later (on
        // Resume, or the next edit) may go out automatically. astra-691: Ask AI Now during
        // Quiet, Hints: Rules (interrupting it), the text deleted, Resume (nothing fed while
        // AI hints are paused), Rules + AI: the kept snapshot was re-armed and sent.
        doc.stale = keptOnlyForAsked(id)
        docs[id] = doc
        start(id, userAsked: true)
        return true
    }

    // MARK: Decisions

    /// The gate for `id` right now. Pure apart from reading the clock and
    /// the power source, so tests drive it with fakes.
    public func gate(for id: UUID) -> Gate {
        if largeDocuments.contains(id) { return .largeDocument }
        if autoReviewCapped.contains(id) { return .autoReviewCapped }
        guard let doc = docs[id] else { return .unknownDocument }
        if !config.automatic { return .automaticOff }
        if doc.stale { return sendAllowed(id) ? .unknownDocument : .sendNotAllowed }
        if !HintPrompt.hasEnoughText(doc.context.text) { return .tooShort }
        let now = clock.now
        if !appActive { return .inactive }
        if doc.askedGeneration == doc.context.editGeneration { return .alreadyAsked }
        if doc.inflight != nil { return .busy }
        let sinceEdit = now - doc.lastEdit
        if sinceEdit < idleDelay { return .typing(remaining: idleDelay - sinceEdit) }
        let sinceOpen = now - doc.opened
        if sinceOpen < config.minIdle { return .typing(remaining: config.minIdle - sinceOpen) }
        if let last = doc.lastFire, now - last < config.minInterval {
            return .throttled(remaining: config.minInterval - (now - last))
        }
        if !power.current().allowsChecks(minimumBattery: config.minimumBattery) { return .power }
        if let g = provider as? any OwlAutomaticGate, !g.allowsAutomaticRequests { return .needsExplicitLoad }
        if !sendAllowed(id) { return .sendNotAllowed }
        return .fire
    }

    private func remainingWait(_ doc: Doc, _ now: TimeInterval) -> TimeInterval {
        var wait = max(0, idleDelay - (now - doc.lastEdit), config.minIdle - (now - doc.opened))
        if let last = doc.lastFire { wait = max(wait, config.minInterval - (now - last)) }
        return wait
    }

    private func arm(_ id: UUID, after delay: TimeInterval) {
        docs[id]?.timer?.cancel()
        docs[id]?.timer = nil
        guard config.automatic, !autoReviewCapped.contains(id) else { return }   // asked for only
        let clock = self.clock
        docs[id]?.timer = Task { [weak self] in
            do { try await clock.sleep(seconds: delay) } catch { return }
            await self?.timerFired(id)
        }
    }

    /// Evaluate the gate and act on it. The timer calls this; tests may too.
    @discardableResult
    public func timerFired(_ id: UUID) -> Gate {
        docs[id]?.timer = nil
        let g = gate(for: id)
        switch g {
        case .fire: start(id)
        case .typing(let r), .throttled(let r): arm(id, after: r)
        case .power: arm(id, after: config.minInterval)   // re-check the battery later
        case .needsExplicitLoad: gatedAutomatic += 1
        case .inactive, .alreadyAsked, .busy, .unknownDocument, .largeDocument, .tooShort, .autoReviewCapped, .sendNotAllowed, .automaticOff: break
        }
        return g
    }

    /// Seconds a check the user asked for may take, at least: it may have to
    /// load the model first, and someone is waiting for the answer.
    static let askedTimeout: TimeInterval = 60

    /// `userAsked`: from `checkNow`. The request runs as
    /// `BuiltInLoadIntent.userAsked` (it may load the built-in model);
    /// one from a timer stays automatic (it may not).
    private func start(_ id: UUID, userAsked: Bool = false) {
        guard var doc = docs[id], HintPrompt.hasEnoughText(doc.context.text) else { return }
        // The last look before text leaves: Quiet may have begun since the
        // request was queued. Asked-for requests go through.
        guard userAsked || (config.automatic && sendAllowed(id) && !doc.stale) else { return }
        let context = doc.context
        doc.lastFire = clock.now
        doc.askedGeneration = context.editGeneration
        requestCount += 1
        onStart?(context)
        let provider = self.provider, clock = self.clock
        let timeout = userAsked ? max(config.timeout, Self.askedTimeout) : config.timeout
        // An automatic request carries its gate, so a retry inside the provider asks it again.
        let sendAllowed = self.sendAllowed
        var gate: SendGate.Check?
        var same: SendGate.Check?
        if !userAsked {
            gate = SendGate.Check { sendAllowed(id) }
            let epochNow = quietEpoch, began = quietEpoch()
            same = SendGate.Check { epochNow() == began }
        }
        let consentCheck: SendGate.Consent? = userAsked ? nil : consent
        doc.inflight = SendGate.$consent.withValue(consentCheck) { SendGate.$current.withValue(gate) { SendGate.$sameQuiet.withValue(same) { BuiltInLoad.$intent.withValue(userAsked ? .userAsked : .automatic) {
            Task { [weak self] in
                let result = await Self.race(provider: provider, context: context, clock: clock, timeout: timeout)
                await self?.finish(context, result, userAsked: userAsked)
            }
        } } } }
        docs[id] = doc
    }

    #if DEBUG
    // Test seams (r1213-06): each layer of "automatic off sends nothing" gets its own guard test, so a
    // layer removed on its own fails a test even while the other layers still stop the send.

    /// Documents with a pause timer armed (not yet fired, not cancelled).
    var debugArmedTimerCount: Int { docs.values.filter { $0.timer != nil }.count }
    /// Documents with a request started and not yet finished.
    var debugInFlightCount: Int { docs.values.filter { $0.inflight != nil }.count }
    /// Documents this scheduler holds (zero after `shutdown`).
    var debugDocumentCount: Int { docs.count }
    /// No timer armed and no request in flight: nothing this scheduler holds can still send.
    var debugNothingPending: Bool { debugArmedTimerCount == 0 && debugInFlightCount == 0 }
    /// `start` as a timer reaching it would (automatic, not asked for), past the gate: tests the
    /// start-time re-check on its own, which the gate otherwise shields.
    func debugStartAsIfTimerFired(_ id: UUID) { start(id) }
    #endif

    /// What came of one request.
    enum Answer: Sendable, Equatable {
        case hints([OwlHint])
        case failed
        /// Timed out or cancelled.
        case noAnswer
    }

    /// One check. A request a gate stopped before it was sent (`cancelled`) found nothing; it didn't fail.
    static func ask(_ provider: any OwlHintProvider, _ context: OwlContext) async -> Answer {
        do { return .hints(try await provider.checkedHints(for: context)) } catch {
            switch error {
            case LocalAIError.cancelled, is CancellationError: return .hints([])
            case LocalAIError.timedOut: return .noAnswer
            default: return .failed
            }
        }
    }

    static func race(provider: any OwlHintProvider, context: OwlContext,
                     clock: any OwlClock, timeout: TimeInterval) async -> Answer {
        await withTaskGroup(of: Answer.self) { group in
            group.addTask { await ask(provider, context) }
            group.addTask {
                try? await clock.sleep(seconds: timeout)
                return .noAnswer
            }
            let first = await group.next() ?? .noAnswer
            group.cancelAll()
            return first
        }
    }

    private func finish(_ context: OwlContext, _ result: Answer, userAsked: Bool) async {
        let id = context.documentID
        func end(_ outcome: Outcome) {
            if userAsked { onAskedOutcome?(id, outcome) }
            onOutcome?(id, outcome)
        }
        guard var doc = docs[id] else { end(.cancelled); return }   // closed meanwhile
        let current = doc.context.editGeneration == context.editGeneration
        if current { doc.inflight = nil; docs[id] = doc }
        let outcome: Outcome
        if Task.isCancelled || (!current && result == .noAnswer) {
            outcome = .cancelled
        } else if !current {
            outcome = .stale
        } else if case .hints(let hints) = result {
            outcome = .delivered(count: hints.count)
            await deliver(context, hints)
        } else {
            outcome = result == .failed ? .failed : .timedOut
        }
        end(outcome)
    }
}
