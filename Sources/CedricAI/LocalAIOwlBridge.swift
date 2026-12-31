import Foundation
import CedricCore

/// What the AI registers in the owl's provider registry. The registry
/// entry only tells the owl an AI source exists ("Rules + AI" becomes
/// available); it answers the coordinator's own queries with nothing, so
/// the model is asked only when `OwlScheduler` decides, never on the
/// coordinator's 30-second rules cadence.
public struct ScheduledAIEntry: OwlHintProvider {
    public let name: String
    public init(name: String) { self.name = name }
    public func hints(for context: OwlContext) async -> [OwlHint] { [] }
}

/// Wires the local-AI provider into the owl: applies `LocalAISettings`
/// (register / unregister in the registry), owns the scheduler, takes the
/// editor's context changes and the app's active state, and reports
/// "thinking" and the hints that arrive. The app supplies the callbacks;
/// everything here runs on the main actor and never waits on the network
/// (the scheduler is an actor; requests run in its tasks).
@MainActor
public final class LocalAIOwlBridge {
    public typealias ProviderFactory = @MainActor (LocalAISettings) async -> (any OwlHintProvider)?
    public typealias EngineResolver = @MainActor (LocalAISettings) -> any AIEngine

    public let registry: OwlProviderRegistry
    public private(set) var settings: LocalAISettings = .default { didSet { refreshConsent() } }
    /// The registered provider's name ("local:<model>"), nil while off.
    public private(set) var providerName: String?
    public private(set) var scheduler: OwlScheduler?
    /// Documents with a request in flight.
    public private(set) var thinking: Set<UUID> = []
    /// Why the last `apply` left the AI off (nil: on, or simply disabled).
    public private(set) var lastProblem: String?
    /// The active engine's name ("Apple Intelligence", "Built-in"), nil while off.
    public private(set) var engineTitle: String?
    /// The last finished check, for the owl's "Last checked … ago" line.
    public private(set) var lastCheck: (date: Date, outcome: OwlScheduler.Outcome)?
    /// After each finished check (delivered, timed out, cancelled, stale).
    public var onCheck: (() -> Void)?

    /// A check the user asked for ended, after `onHints` had what it found.
    public var onAskedCheckEnded: ((UUID, OwlScheduler.Outcome) -> Void)?

    /// What to say when a check the user asked for ended with no hint to
    /// show; nil when nothing needs saying (an edit or a newer check ended it).
    nonisolated public static func askedCheckNote(_ outcome: OwlScheduler.Outcome) -> String? {
        switch outcome {
        case .delivered(count: 0): return String(localized: "Cedric found nothing to point out.")
        case .delivered: return String(localized: "Cedric found nothing new to point out.")
        case .timedOut: return String(localized: "Cedric couldn’t finish the check: the AI took too long. Try again.")
        case .failed: return String(localized: "Cedric couldn’t finish the check: the AI didn’t answer.")
        case .cancelled, .stale: return nil
        }
    }

    /// A request started (true) or ended, timed out or was cancelled (false).
    public var onThinking: ((UUID, Bool) -> Void)?
    /// Hints for a context; ranges are relative to `context.text`.
    public var onHints: ((OwlContext, [OwlHint]) -> Void)?
    /// After `apply` registered or unregistered the provider.
    public var onStateChange: (() -> Void)?

    private let makeProvider: ProviderFactory
    private let serverConsent: @Sendable (LocalAISettings) -> Bool
    private let resolveEngine: EngineResolver
    private let clock: any OwlClock
    /// Wall-clock time for the "Last checked … ago" line: stamps each check and ages it. A test pins it.
    private let wallClock: @Sendable () -> Date
    private let power: any PowerSource
    private var applyToken = 0
    private var appActive = true
    private var paused = false
    /// Documents in large mode, kept across scheduler rebuilds.
    public private(set) var largeDocuments: Set<UUID> = []
    /// Documents over the auto-review cap (`AutoReviewCap`), kept across
    /// scheduler rebuilds: never checked on their own, only when asked.
    public private(set) var autoReviewCapped: Set<UUID> = []

    public init(registry: OwlProviderRegistry, automaticSend: AutomaticSend,
                clock: any OwlClock = SystemClock(), power: any PowerSource = SystemPowerSource(),
                wallClock: @escaping @Sendable () -> Date = { Date() },
                engine: @escaping EngineResolver = { AIEngines.engine(for: $0) },
                makeProvider: @escaping ProviderFactory = { await LocalAIOwl.makeProvider(settings: $0) },
                serverConsent: @escaping @Sendable (LocalAISettings) -> Bool = { _ in false }) {
        self.registry = registry
        self.automaticSend = automaticSend
        self.resolveEngine = engine
        self.clock = clock
        self.power = power
        self.wallClock = wallClock
        self.makeProvider = makeProvider
        self.serverConsent = serverConsent
    }

    public var isActive: Bool { scheduler != nil }

    /// Automatic checks on a server the user has not confirmed (`LocalAISettings.hasServerConsent`)
    /// are held: nothing is sent on its own, and nothing is kept to send later. Called once per
    /// server when that happens, so the app can ask. A check the user asks for is not held. The
    /// default consent check refuses; the app injects the real one.
    public var onConsentNeeded: ((LocalAISettings) -> Void)?
    private let consentFlag = ConsentFlag()
    private var consentAsked: String?

    /// The current engine needs no confirmation (no server) or its server was confirmed.
    public var consentOK: Bool { !settings.backend.usesServer || serverConsent(settings) }

    private func refreshConsent() { consentFlag.set(consentOK) }

    private func askConsentIfNeeded() {
        guard settings.enabled, settings.automaticChecks, settings.backend.usesServer, !consentOK else { return }
        let key = LocalEndpointPolicy.destinationKey(settings.baseURL)
        guard consentAsked != key else { return }
        consentAsked = key
        onConsentNeeded?(settings)
    }

    /// The user answered the notice (or settings that decide consent changed): ask the gate again.
    public func consentChanged() {
        consentAsked = nil
        refreshConsent()
        onStateChange?()
    }

    /// "Quiet for 1 hour" is on: no automatic context goes to the engine
    /// (a LAN server would otherwise still receive the text). The app wires
    /// this to `AutomaticSend`'s Quiet (the same state the scheduler's
    /// send-time gate reads). An asked-for check still runs.
    public var isQuiet: () -> Bool = { false }

    /// Applies new settings. A change of only the schedule (the interval,
    /// automatic checks, the pause or the timeout) updates the running
    /// scheduler and leaves the provider in place, so an in-flight check
    /// is not cancelled and a server is not asked for its models again.
    /// Anything else (turning AI off, or a new backend, model or address)
    /// tears the provider down and, when enabled with a local endpoint and
    /// a model (configured or auto-picked), registers a new one. A later
    /// `apply` wins over an earlier one still waiting on model discovery.
    public func apply(_ new: LocalAISettings) async {
        let previous = settings
        // The newest request has reached its turn: from here `settings` carries it.
        if requested == new { requested = nil }
        // Only a running provider is kept: with none (no model yet), the same
        // settings again are a retry, e.g. after the first model download.
        if new.enabled, previous.enabled, scheduler != nil, Self.sameEngine(previous, new) {
            settings = new
            if let sched = scheduler { await sched.updateConfig(Self.schedulerConfig(new)) }
            if new.loadModelAtLaunch, !previous.loadModelAtLaunch { preloadIfWanted() }
            // Settings changed with the provider kept (automatic checks turned
            // on or off, timings): everything derived from the bridge, such as
            // the automatic-send gate, must refresh now, not at the next launch.
            onStateChange?()
            askConsentIfNeeded()
            return
        }
        applyToken += 1
        let token = applyToken
        settings = new
        teardown()
        lastProblem = nil
        guard new.enabled else { onStateChange?(); return }
        // An online service answers only questions asked in Ask Cedric: no hints from it, and none waiting for it.
        guard new.backend != .online else { onStateChange?(); return }
        let engine = resolveEngine(new)
        guard engine.isAvailable else {
            lastProblem = engine.unavailableReason ?? "That engine isn’t available on this Mac."
            onStateChange?(); return
        }
        guard !new.backend.usesServer || LocalEndpointPolicy.isAllowed(new.baseURL) else {
            lastProblem = "The address isn’t on this Mac or the local network."
            onStateChange?(); return
        }
        let provider = await makeProvider(new)
        guard token == applyToken else { return }
        guard let provider else {
            lastProblem = new.backend == .builtIn
                ? "No model downloaded yet: download one in Settings › Cedric."
                : "No model: pick one, or start the server and test the connection."
            onStateChange?(); return
        }
        // Typed on its own: inline, `Optional.map` with a nested closure and `??` inside
        // this long initialiser made the type checker give up.
        let gate = automaticSend
        let consent = consentFlag
        let sendAllowed: @Sendable (UUID) -> Bool = { id in consent.value && gate.allowed(for: id) }
        // One rule for every automatic send: the client asks the consent RECORD for the address it is about to POST to,
        // right before the POST, so it does not matter when `consent` (a flag) was last refreshed.
        let own = new, record = serverConsent
        let consentCheck = SendGate.Consent { url in
            guard own.backend.usesServer else { return true }
            var s = own
            s.baseURL = url
            return record(s)
        }
        let sched = OwlScheduler(
            provider: provider,
            config: Self.schedulerConfig(new),
            clock: clock, power: power,
            onOutcome: { [weak self] id, outcome in
                Task { @MainActor in
                    self?.setThinking(id, false, token: token)
                    self?.recordCheck(outcome, token: token)
                }
            },
            onAskedOutcome: { [weak self] id, outcome in
                Task { @MainActor in
                    guard let self, token == self.applyToken, self.asked[id] != nil else { return }
                    self.askedEnded(id)
                    // A newer check the user asked for ended this one: that one says how it went.
                    if self.asked[id] == nil { self.onAskedCheckEnded?(id, outcome) }
                }
            },
            onStart: { [weak self] ctx in
                Task { @MainActor in self?.setThinking(ctx.documentID, true, token: token) }
            },
            sendAllowed: sendAllowed,
            quietEpoch: { gate.quietEpoch },
            consent: consentCheck,
            deliver: { [weak self] ctx, hints in
                await MainActor.run {
                    guard let self, token == self.applyToken, !self.paused else { return }
                    self.onHints?(ctx, hints)
                }
            })
        scheduler = sched
        let large = largeDocuments
        if !large.isEmpty { Task { for id in large { await sched.setLargeDocument(id, true) } } }
        let capped = autoReviewCapped
        if !capped.isEmpty { Task { for id in capped { await sched.setAutoReviewCapped(id, true) } } }
        providerName = provider.name
        engineTitle = Self.shortTitle(new.backend)
        automaticGate = provider as? any OwlAutomaticGate
        preloader = provider as? any OwlPreloadingProvider
        registry.register(ScheduledAIEntry(name: provider.name), isAI: true)
        let active = appActive && !paused
        if !active { Task { await sched.setAppActive(false) } }
        preloadIfWanted()
        onStateChange?()
        askConsentIfNeeded()
    }

    /// Quiet, Never and "Not in This File" (`OwlCoordinator.automaticSend`):
    /// asked by the scheduler before every automatic request. Required at
    /// construction: a bridge cannot exist without one, so it cannot fail open.
    public let automaticSend: AutomaticSend
    /// The provider's precondition for automatic requests (the built-in
    /// engine's session state), nil when it has none.
    private var automaticGate: (any OwlAutomaticGate)?
    private var preloader: (any OwlPreloadingProvider)?
    /// "Load model at launch" loads started, for tests.
    public private(set) var preloadsStarted = 0

    /// Automatic requests can reach the engine now (always for engines
    /// without a gate; for the built-in one, while a model the user or the
    /// launch opt-in loaded is still in memory, and not after a load hung).
    public var automaticAllowedNow: Bool { automaticGate?.allowsAutomaticRequests ?? true }
    /// The built-in model's load hung this session (`BuiltInWatchdog`).
    public var engineUnhealthy: Bool { automaticGate?.isUnhealthy ?? false }

    /// "Load model at launch" (`LocalAISettings.loadModelAtLaunch`): with
    /// it on, load the built-in model now, in the background (the host's
    /// actor and llama.cpp's queue, under the watchdog; never the main
    /// thread). Not when already loaded or after a load hung. With it off,
    /// applying settings or turning AI on loads nothing.
    private func preloadIfWanted() {
        guard settings.enabled, settings.loadModelAtLaunch, let p = preloader,
              let gate = automaticGate, !gate.allowsAutomaticRequests, !gate.isUnhealthy else { return }
        preloadsStarted += 1
        let token = applyToken
        Task { [weak self] in
            try? await p.preload()
            guard let self, token == self.applyToken else { return }
            self.onStateChange?()
        }
    }

    private func recordCheck(_ outcome: OwlScheduler.Outcome, token: Int) {
        guard token == applyToken, scheduler != nil, outcome != .cancelled else { return }
        lastCheck = (wallClock(), outcome)
        onCheck?()
    }

    /// One line for the owl's tooltip and popover, e.g. "Last checked 12 s
    /// ago · Apple Intelligence · no suggestions"; nil while the AI is off.
    /// `autoReviewCapped`: about a document over the auto-review cap, which
    /// is only checked when asked, whatever the automatic setting.
    public func statusLine(now: Date? = nil, autoReviewCapped: Bool = false) -> String? {
        guard let engine = engineTitle, scheduler != nil else { return nil }
        if paused { return "\(engine) · paused" }
        if settings.enabled, settings.automaticChecks, settings.backend.usesServer, !consentOK, !autoReviewCapped {
            return "Automatic checks are waiting for you to allow \(settings.baseURL.host ?? settings.baseURL.absoluteString)"
        }
        if engineUnhealthy { return "\(engine) · didn’t finish loading · automatic AI is off" }
        if settings.backend.usesServer, isAutomatic, !autoReviewCapped, !automaticAllowedNow {
            return "\(engine) · the server doesn’t have this model any more · automatic hints are paused"
        }
        if lastCheck == nil, isAutomatic, !autoReviewCapped, !automaticAllowedNow {
            return "\(engine) · automatic hints start after you ask Cedric"
        }
        guard let last = lastCheck else {
            return isAutomatic && !autoReviewCapped ? "\(engine) · waiting for a pause in typing" : "\(engine) · checks only when you ask"
        }
        let line = Self.statusLine(engine: engine, outcome: last.outcome, age: (now ?? wallClock()).timeIntervalSince(last.date))
        // The built-in model leaves memory after a while without use, and automatic checks never load it (astra-679).
        guard isAutomatic, !autoReviewCapped, !automaticAllowedNow else { return line }
        return line + " · automatic hints start again after you ask Cedric"
    }

    nonisolated public static func statusLine(engine: String, outcome: OwlScheduler.Outcome, age: TimeInterval) -> String {
        let s = max(0, Int(age))
        let ago = s < 60 ? "\(s) s" : s < 3600 ? "\(s / 60) min" : "\(s / 3600) h"
        let result: String
        switch outcome {
        case .delivered(let n): result = n == 0 ? "no suggestions" : n == 1 ? "1 suggestion" : "\(n) suggestions"
        case .timedOut: result = "timed out"
        case .failed: result = "the check failed"
        case .cancelled, .stale: result = "interrupted by an edit"
        }
        return "Last checked \(ago) ago · \(engine) · \(result)"
    }

    /// Backend, model and address. The schedule is not part of this: those
    /// changes go through `OwlScheduler.updateConfig`.
    private static func sameEngine(_ a: LocalAISettings, _ b: LocalAISettings) -> Bool {
        a.backend == b.backend && a.model == b.model && a.baseURL == b.baseURL
    }

    private static func schedulerConfig(_ s: LocalAISettings) -> OwlScheduler.Config {
        .init(pauseDelay: s.pauseDelay, minInterval: s.minInterval, timeout: s.timeout,
              minIdle: s.minIdle, automatic: s.automaticChecks)
    }

    private func teardown() {
        automaticGate = nil
        preloader = nil
        lastCheck = nil
        asked = [:]
        engineTitle = nil
        #if DEBUG
        if let s = scheduler { debugRetiredSchedulers.append(DebugWeakScheduler(s)) }
        #endif
        if let s = scheduler { Task { await s.shutdown() } }
        scheduler = nil
        if let name = providerName { registry.unregister(name: name) }
        providerName = nil
        for id in thinking { onThinking?(id, false) }
        thinking = []
    }

    /// The engine's name without the picker's parenthetical.
    nonisolated public static func shortTitle(_ b: LocalAISettings.Backend) -> String {
        switch b {
        case .builtIn: return "Built-in"
        case .lmStudio: return "LM Studio"
        case .ollama: return "Ollama"
        case .custom: return "another Mac"
        case .apple: return "Apple Intelligence"
        case .online: return "Online"
        }
    }

    private func setThinking(_ id: UUID, _ on: Bool, token: Int) {
        guard token == applyToken, scheduler != nil else { return }
        if on { guard thinking.insert(id).inserted else { return } } else { guard thinking.remove(id) != nil else { return } }
        onThinking?(id, on)
    }

    // MARK: Inputs from the editor and the app

    /// Automatic checks are on (`LocalAISettings.automaticChecks`): the
    /// scheduler asks on its own. Off: only `checkNow` asks.
    public var isAutomatic: Bool { settings.automaticChecks }
    /// Whether automatic checks may send at all: a provider is running and
    /// automatic checks are on. The app gives this to `AutomaticSend` from
    /// `onStateChange`, which fires on every settings change.
    public var sendsAutomatically: Bool {
        isActive && isAutomatic && consentOK && (requested?.enabled ?? true) && (requested?.automaticChecks ?? true)
    }

    /// The newest settings the user asked for through `commitSettings`, possibly still waiting
    /// behind an engine switch. It can only close the automatic gate, never open it: an off is
    /// honoured at once, an on waits for the engine.
    private var requested: LocalAISettings?
    fileprivate func noteRequested(_ s: LocalAISettings) {
        requested = s
        onStateChange?()
    }

    /// An edit (new generation) or a scroll (new visible text). No-op while
    /// off or paused. With automatic checks off nothing is scheduled, and
    /// it is passed on only while an asked-for check is running for the
    /// document, so an edit cancels that (the scheduler arms no timer when
    /// not automatic); otherwise typing costs nothing here.
    public func contextChanged(_ context: OwlContext) {
        #if DEBUG
        var forwarded = false
        defer { debugContextDecisions.append(forwarded ? .forwarded : .declined) }
        #endif
        guard let s = scheduler, !paused, !largeDocuments.contains(context.documentID) else { return }
        askConsentIfNeeded()
        guard wantsContext(for: context.documentID) else { return }
        // Quiet: nothing is sent, except that an edit still cancels an asked-for check.
        guard !isQuiet() || isAsked(context.documentID) else { return }
        #if DEBUG
        forwarded = true
        debugForwardsPending += 1
        #endif
        Task {
            #if DEBUG
            defer { self.debugForwardsPending -= 1 }
            #endif
            await s.contextChanged(context)
        }
    }

    #if DEBUG
    /// Test seam (r1213-04): one entry per `contextChanged` call, recorded when the bridge has DECIDED
    /// whether to pass the context to the scheduler. A privacy test that asserts "nothing was sent" waits
    /// for this entry first, so a send task that has not run yet cannot make the assertion pass.
    public enum DebugContextDecision: Equatable { case forwarded, declined }
    public private(set) var debugContextDecisions: [DebugContextDecision] = []

    /// Test seam (r1213-06): schedulers `teardown` let go of, held weakly so the seam never keeps one alive
    /// (a scheduler with a timer armed must still be freed when the bridge drops it).
    final class DebugWeakScheduler {
        weak var scheduler: OwlScheduler?
        init(_ s: OwlScheduler) { scheduler = s }
    }
    private(set) var debugRetiredSchedulers: [DebugWeakScheduler] = []

    /// Test seam (r1213-06): edits passed to the scheduler whose forwarding task has not finished yet. Raised
    /// before the task is created, lowered by a `defer` at the top of its body (so a cancel cannot leave it
    /// above 0). Until it is back to 0 the scheduler may not have seen an edit, so nothing is settled.
    private(set) var debugForwardsPending = 0

    /// Test seam (r1213-06): the positive "nothing can still send" signal. True when the running scheduler
    /// and every torn-down one still alive have no timer armed and no request in flight, and no forwarded edit
    /// is still on its way to the scheduler (`debugForwardsPending`). A privacy test
    /// waits for this (bounded, failing on timeout) before it asserts that no POST went out, instead of
    /// sleeping a fixed time.
    func debugNothingPending() async -> Bool {
        if debugForwardsPending > 0 { return false }
        let all = [scheduler].compactMap { $0 } + debugRetiredSchedulers.compactMap { $0.scheduler }
        for s in all {
            if await !s.debugNothingPending { return false }
        }
        return true
    }

    /// What `debugNothingPending` saw, for a timeout message.
    func debugPendingSummary() async -> String {
        var parts: [String] = ["forwards pending \(debugForwardsPending)"]
        if let s = scheduler { parts.append("current: timers \(await s.debugArmedTimerCount), in flight \(await s.debugInFlightCount)") }
        for (i, w) in debugRetiredSchedulers.enumerated() {
            guard let s = w.scheduler else { continue }
            parts.append("retired #\(i): timers \(await s.debugArmedTimerCount), in flight \(await s.debugInFlightCount)")
        }
        if parts.count == 1 { parts.append("no scheduler alive") }
        return parts.joined(separator: "; ")
    }
    #endif

    /// Quiet began: the scheduler drops the contexts and timers it holds (`OwlScheduler.quietBegan`).
    public func quietBegan() {
        guard let s = scheduler else { return }
        Task { await s.quietBegan() }
    }

    /// Whether the editor should pass this document's edits and scrolls
    /// on: always with automatic checks, else only while an asked-for
    /// check runs for it. A document over the auto-review cap only while
    /// an asked-for check runs: opening, saving or leaving it idle never
    /// arms a check (or loads a model) for it.
    public func wantsContext(for id: UUID) -> Bool {
        if isAsked(id) { return true }
        return isAutomatic && !autoReviewCapped.contains(id)
    }

    /// Documents with an asked-for check started and not yet finished
    /// (set at once by `checkNow`, before the scheduler's onStart arrives),
    /// and how many: a second one ends the first, whose end comes later (hunt30-26).
    private var asked: [UUID: Int] = [:]

    private func askedEnded(_ id: UUID) {
        guard let n = asked[id] else { return }
        asked[id] = n > 1 ? n - 1 : nil
    }

    /// The hints being delivered (`onHints`) answer a check the user asked for.
    public func isAsked(_ id: UUID) -> Bool { asked[id] != nil }

    /// The AI can be asked right now (on, not paused).
    public var canCheckNow: Bool { scheduler != nil && !paused }

    /// The user asked: one request for `context` now (never for a large
    /// document, and never when the text is empty or under
    /// `HintPrompt.minimumHintCharacters` non-whitespace characters). A
    /// document over the auto-review cap may be asked: the app confirms
    /// with the user before calling this.
    /// False when nothing was started.
    @discardableResult
    public func checkNow(_ context: OwlContext) -> Bool {
        guard HintPrompt.hasEnoughText(context.text) else { return false }
        guard let s = scheduler, !paused, !largeDocuments.contains(context.documentID) else { return false }
        let id = context.documentID, token = applyToken
        asked[id, default: 0] += 1
        Task {
            // Not started (this very text is being checked already): no end comes for it.
            if await !s.checkNow(context), token == applyToken { askedEnded(id) }
        }
        return true
    }

    public func setAppActive(_ active: Bool) {
        appActive = active
        push()
    }

    /// The hint source went back to Rules, or the owl was hidden: stop
    /// asking (cancels anything in flight) until resumed.
    public func setPaused(_ p: Bool) {
        guard p != paused else { return }
        paused = p
        push()
    }

    public var isPaused: Bool { paused }

    /// Large mode on or off for a document: while on, the scheduler never
    /// sees it, so no engine is asked and no model is loaded for it.
    public func setLargeDocument(_ id: UUID, _ large: Bool) {
        if large { largeDocuments.insert(id) } else { largeDocuments.remove(id) }
        guard let s = scheduler else { return }
        Task { await s.setLargeDocument(id, large) }
    }

    /// Over the auto-review cap or back under it (`AutoReviewCap`): while
    /// over, nothing is checked on its own and contexts are not passed on
    /// (except during an asked-for check, so an edit cancels it).
    public func setAutoReviewCapped(_ id: UUID, _ capped: Bool) {
        if capped {
            guard autoReviewCapped.insert(id).inserted else { return }
        } else {
            guard autoReviewCapped.remove(id) != nil else { return }
        }
        guard let s = scheduler else { return }
        Task { await s.setAutoReviewCapped(id, capped) }
    }

    public func isAutoReviewCapped(_ id: UUID) -> Bool { autoReviewCapped.contains(id) }

    public func documentClosed(_ id: UUID) {
        largeDocuments.remove(id)
        autoReviewCapped.remove(id)
        guard let s = scheduler else { return }
        Task { await s.documentClosed(id) }
    }

    private func push() {
        guard let s = scheduler else { return }
        let a = appActive && !paused
        Task { await s.setAppActive(a) }
    }
}

// MARK: Settings commit

extension LocalAIOwlBridge {
    /// A Settings change, made now. `save` writes it to disk and the gate learns of it before
    /// this returns; only the engine switch (`runner`) is queued.
    public func commitSettings(_ s: LocalAISettings, save: @escaping (LocalAISettings) -> Void,
                               runner: LatestOnlyRunner<LocalAISettings>) {
        save(s)
        noteRequested(s)
        runner.submit(s)
    }
}

/// The consent answer the scheduler's send gate reads from its own actor.
final class ConsentFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var ok = true
    var value: Bool { lock.withLock { ok } }
    func set(_ v: Bool) { lock.withLock { ok = v } }
}
