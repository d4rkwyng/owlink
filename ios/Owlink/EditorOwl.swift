import Foundation
import CedricCore
import CedricAI
import UIKit

/// Cedric's hints for one document: the offline rules after every pause in
/// typing (on by default), and the optional AI engine (Apple Intelligence,
/// the built-in model on a device, or a LAN server) only when Cedric AI is
/// turned on in Settings, or when asked with "Check with Cedric". Ranges
/// come back relative to the context's text; `apply` converts them and
/// checks the text there is still what the provider saw.
@MainActor
final class EditorOwl {
    struct Shown: Equatable {
        var hint: OwlHint
        /// Where `hint.range` starts in the document.
        var offset: Int
        var generation: Int
        var seen: String?
        /// The text around it then, as on the Mac.
        var anchor: OwlCoordinator.Anchor = .empty
    }

    let documentID = UUID()

    /// Whether the document is in large mode (the owl paused for speed). Read by an automatic request's
    /// gate off the main actor, right before its POST and before a retry, so it is lock-protected.
    final class LargeModeFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isOn: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
    }
    let largeMode = LargeModeFlag()
    /// Whether an input method is composing: its text isn't the document's yet, so an automatic check waits (astra-728).
    var isComposing: () -> Bool = { false }
    private let rules = RulesHintProvider()
    private(set) var hints: [Shown] = []
    private(set) var current = 0
    private var dismissed = Set<String>()
    private var task: Task<Void, Never>?
    private var aiTask: Task<Void, Never>?
    /// The AI check under way, or the last one, was an automatic one.
    private(set) var aiTaskIsAutomatic = false
    private var lastAICheck = Date.distantPast
    var onChange: (() -> Void)?
    /// For the "Check with Cedric" result when nothing was found.
    /// A check the person asked for has an engine and is on its way.
    var onLooking: (() -> Void)?
    var onNote: ((String) -> Void)?
    /// An automatic check on a server that was on under the old notice would
    /// send now: the editor shows the one-time re-consent prompt (once).
    var onReconsentNeeded: (() -> Void)?
    /// Where the saved AI settings and consent live (a test passes a suite).
    var defaults: UserDefaults = .standard
    /// A test supplies the provider instead of the engine registry.
    var providerOverride: (@MainActor (LocalAISettings) async -> (any OwlHintProvider)?)?
    /// No automatic AI check in Low Power Mode or under 20% battery, as on the Mac. The next edit asks again.
    var power: () -> PowerState = EditorOwl.devicePower
    private var reconsentAsked = false

    static func devicePower() -> PowerState {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        return PowerState(onBattery: device.batteryState == .unplugged,
                          batteryPercent: device.batteryLevel < 0 ? nil : Int((device.batteryLevel * 100).rounded()),
                          lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// Asks the editor for the re-consent prompt if it is due, and says
    /// whether it did. Nothing is sent meanwhile: `AIStore.load` holds the
    /// automatic checks off until the notice is confirmed.
    @discardableResult
    func askReconsentIfNeeded(capped: Bool) -> Bool {
        guard !capped, !reconsentAsked, LocalAISettings.reconsentPromptNeeded(in: defaults) else { return false }
        reconsentAsked = true
        onReconsentNeeded?()
        return true
    }

    /// The prompt was answered (Confirm or Not now): it may be asked again
    /// only if `reconsentPromptNeeded` still says so.
    func reconsentAnswered() { reconsentAsked = false }

    var visible: Shown? { hints.indices.contains(current) ? hints[current] : nil }

    struct Snapshot {
        var text: NSString
        var visible: NSRange
        var selection: NSRange
        var fileName: String?
        var language: Language
        var generation: Int
        var facts: OwlDocumentFacts
        /// Over the auto-review cap (100 KB or 2,000 lines, `AutoReviewCap`):
        /// no automatic AI check; the offline rules (a window only) carry on.
        var autoReviewCapped = false
    }

    /// The offline rules, 0.8 s after the last edit; then the AI, if it is
    /// on and automatic, no more often than its interval.
    func schedule(_ snap: @escaping () -> Snapshot) {
        largeMode.isOn = false
        task?.cancel()
        cancelAutomaticIfNotAllowed()   // every settings change and edit comes through here
        guard AppSettings.owlHints else { if !hints.isEmpty { hints = []; onChange?() }; return }
        task = Task { [weak self] in
            // Ending a composition isn't always an edit, so nothing else would start the check: it waits here.
            repeat {
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled, self != nil else { return }
            } while self?.isComposing() == true
            guard let self else { return }
            let s = snap()
            // Grown past the auto-review cap: a check already under way stops too (astra-769).
            if s.autoReviewCapped { self.cancelAutomatic() }
            let window = Self.window(s, documentID: self.documentID)
            let found = self.rules.check(window.context, facts: s.facts)
            self.merge(found, window: window, generation: s.generation, source: "rules")
            let ai = AIStore.load(from: self.defaults)
            if ai.isUsable, ai.automaticChecks, !s.autoReviewCapped, Date().timeIntervalSince(self.lastAICheck) >= ai.minInterval {
                if self.power().allowsChecks() { self.askAI(snap, quiet: true) }
            } else if ai.isUsable, !ai.automaticChecks {
                self.askReconsentIfNeeded(capped: s.autoReviewCapped)
            }
        }
    }

    /// The document is large (very long line or size) and the owl is paused for speed: the pending rules
    /// pass, an automatic AI request under way and the hints already shown are dropped, and nothing new is
    /// scheduled. A request the user asked for is not cancelled.
    func pauseForLargeDocument() {
        largeMode.isOn = true
        task?.cancel()
        task = nil
        cancelAutomatic()
        if !hints.isEmpty { hints = []; current = 0; onChange?() }
    }

    /// "Check with Cedric": the AI engine now, whatever the interval. `snap`: nil once the editor has gone.
    func askAI(_ snap: @escaping () -> Snapshot?, quiet: Bool = false) {
        aiTask?.cancel()
        aiTaskIsAutomatic = quiet
        // An automatic request carries its gate: asked again before its POST and before a retry.
        let defaults = self.defaults
        let largeMode = self.largeMode
        let gate: SendGate.Check? = quiet ? SendGate.Check { !largeMode.isOn && Self.automaticAllowed(defaults: defaults) } : nil
        // Asked for (Check with Cedric) may load the built-in model; the
        // automatic check only uses one already in memory (0.5.3).
        // And whether the server it is about to POST to is confirmed and still the saved one (the same rule as the Mac):
        // the editor's gate above reads the SAVED server, which may no longer be the one this request's engine talks to.
        let consent: SendGate.Consent? = quiet ? SendGate.Consent { LocalAISettings.mayPostAutomatically(to: $0, in: defaults) } : nil
        aiTask = SendGate.$consent.withValue(consent) { SendGate.$current.withValue(gate) { BuiltInLoad.$intent.withValue(quiet ? .automatic : .userAsked) { Task { [weak self] in
            guard !Task.isCancelled, let self, let s = snap() else { return }
            if quiet && s.autoReviewCapped { return }
            let window = Self.window(s, documentID: self.documentID, sent: true)
            guard HintPrompt.hasEnoughText(window.context.text) else {
                if !quiet { self.onNote?(String(localized: "Type a little more and Cedric will take a look.")) }
                return
            }
            self.lastAICheck = Date()
            let saved = AIStore.load(from: self.defaults)
            var settings = saved
            if quiet && (!settings.isUsable || !settings.automaticChecks) { return }
            if !settings.isUsable {
                // Asked for: use whatever is ready, as Ask Cedric does.
                guard let ready = OwlChatSetup.chatSettings(settings, appleAvailable: AppleFoundationModelsProvider.isAvailable,
                                                        builtInInstalled: !BuiltInEngine().installedModels.isEmpty) else {
                    if !quiet { self.onNote?(String(localized: "No AI engine is ready. Set one up in Settings › Cedric AI.")) }
                    return
                }
                settings = ready
            }
            // It answers only what is asked in Ask Cedric.
            if settings.backend == .online {
                if !quiet { self.onNote?(String(localized: "An online service answers only what you ask in Ask Cedric.")) }
                return
            }
            let provider: any OwlHintProvider
            if let make = self.providerOverride {
                guard let p = await make(settings) else { return }
                provider = p
            } else {
                let engine = AIEngines.engine(for: settings)
                guard engine.isAvailable, let p = await engine.makeProvider(model: settings.model) else {
                    if !quiet { self.onNote?(engine.unavailableReason ?? String(localized: "The AI engine isn’t ready.")) }
                    return
                }
                provider = p
            }
            if quiet && AIStore.load(from: self.defaults) != settings { return }
            if !quiet { self.onLooking?() }
            let found: [OwlHint]
            do { found = try await provider.checkedHints(for: window.context) } catch {
                // Not "nothing to point out": nobody looked (astra-819). An automatic check stays silent.
                if !Task.isCancelled, !quiet { self.onNote?(String(localized: "Cedric couldn’t finish the check: the AI didn’t answer.")) }
                return
            }
            guard !Task.isCancelled else { return }
            // Another engine, model or server was chosen while it was away: this answer isn't from it (astra-766).
            if AIStore.load(from: self.defaults) != saved {
                if !quiet { self.onNote?(String(localized: "Your AI settings changed while Cedric was looking. Check again.")) }
                return
            }
            // The answer is about the text the owl was sent. If the document was edited while it was away, a range in it
            // may now hold other text, so Fix it would edit the wrong place: drop it (astra-765; the Mac's acceptAI rule).
            guard let now = snap() else { return }
            if now.generation != s.generation {
                // Asked for: say why nothing showed. An automatic check stays silent.
                if !quiet { self.onNote?(String(localized: "The text changed while Cedric was looking. Check again.")) }
                return
            }
            if found.isEmpty, !quiet { self.onNote?(String(localized: "Cedric found nothing to point out.")) }
            self.merge(found, window: window, generation: s.generation, source: provider.name)
        } } } }
    }

    /// `sent`: for an AI, which is sent 8 KB at most.
    static func window(_ s: Snapshot, documentID: UUID, sent: Bool = false) -> OwlContextWindow {
        OwlContextWindow(text: s.text, visible: s.visible, selection: s.selection, fileName: s.fileName,
                         language: s.language.rawValue, documentID: documentID, editGeneration: s.generation,
                         maxUTF8: sent ? OwlContextWindow.byteCap : nil)
    }

    private func merge(_ found: [OwlHint], window: OwlContextWindow, generation: Int, source: String) {
        let isRules = source == "rules"
        // Rules replace the rules' hints, an AI check the AI's.
        let kept = hints.filter { ($0.hint.source == "rules") != isRules }
        var fresh: [Shown] = []
        for h in found where !dismissed.contains(h.id) {
            let captured = OwlCoordinator.capture(h, context: window.context)
            if h.range != nil, captured == nil { continue }
            fresh.append(Shown(hint: h, offset: window.offset, generation: generation, seen: captured?.expected,
                               anchor: captured?.anchor ?? .empty))
        }
        // The rules' hints first, then the AI's; at most 4 in all.
        let list = Array((isRules ? fresh + kept : kept + fresh).prefix(4))
        if list != hints {
            let keep = visible?.hint.id
            hints = list
            current = list.firstIndex { $0.hint.id == keep } ?? 0
            onChange?()
        }
    }

    func dismissCurrent() {
        guard let v = visible else { return }
        dismissed.insert(v.hint.id)
        hints.remove(at: current)
        if current >= hints.count { current = 0 }
        onChange?()
    }

    func showNext() {
        guard !hints.isEmpty else { return }
        current = (current + 1) % hints.count
        onChange?()
    }

    /// Where `shown` is in the document, if the text there and around it
    /// is still what the provider saw (the Mac's check: `stillApplies`).
    static func range(of shown: Shown, in text: NSString) -> NSRange? {
        guard let r = shown.hint.range, let seen = shown.seen else { return nil }
        let abs = NSRange(location: r.location + shown.offset, length: r.length)
        return RulesHintProvider.stillApplies(shown.hint, range: abs, expected: seen, in: text, anchor: shown.anchor) ? abs : nil
    }

    /// The fix's document range and replacement, if it still applies.
    func fix(in text: NSString) -> (range: NSRange, replacement: String)? {
        guard let v = visible, let rep = v.hint.replacement, let range = Self.range(of: v, in: text) else { return nil }
        return (range, rep)
    }

    /// Automatic checks were turned off (or the owl's hints were): an automatic AI request already
    /// under way is cancelled (a request the user asked for is not).
    func cancelAutomaticIfNotAllowed() {
        if !Self.automaticAllowed(defaults: defaults) { cancelAutomatic() }
    }

    /// Stops an automatic AI request under way; one the user asked for goes on.
    func cancelAutomatic() {
        guard aiTaskIsAutomatic else { return }
        aiTask?.cancel()
        aiTask = nil
        aiTaskIsAutomatic = false
    }

    /// Whether an automatic AI request may go out right now: the owl's hints are on, and Cedric AI is on
    /// and set to automatic checks (with the server notice acknowledged). Read live: also asked by the
    /// request's gate right before its POST and before a retry.
    nonisolated static func automaticAllowed(defaults: UserDefaults) -> Bool {
        let ai = AIStore.load(from: defaults)
        return AppSettings.owlHints && ai.isUsable && ai.automaticChecks
    }

    func cancel() { task?.cancel(); aiTask?.cancel() }

    // MARK: Recent hints (Mac 0.5.3)

    /// Hints shown in his bubble, most recent first, at most `recentLimit`
    /// (the shared `OwlCoordinator.Shown`, so a replay checks the text the
    /// same way the Mac's does).
    private(set) var recent: [OwlCoordinator.Shown] = []
    static let recentLimit = 8

    /// `s` was shown in the bubble.
    func markShown(_ s: Shown, now: Date = Date()) {
        let range = s.hint.range.map { NSRange(location: $0.location + s.offset, length: $0.length) }
        let entry = OwlCoordinator.Shown(hint: s.hint, documentID: documentID, date: now, documentRange: range, expected: s.seen,
                                         anchor: s.anchor)
        if recent.first?.hint == entry.hint, recent.first?.documentRange == range { return }
        recent.removeAll { $0.hint.id == s.hint.id }
        recent.insert(entry, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
    }

    /// A recent hint, again, as the current one (even one dismissed). With
    /// the text at its range unchanged it keeps its highlight and Fix it;
    /// otherwise title and detail only. True when it was stale.
    @discardableResult
    func showAgain(_ entry: OwlCoordinator.Shown, text: NSString, generation: Int) -> Bool {
        let r = OwlCoordinator.replay(entry, document: text)
        let h = r.hint
        let hint = OwlHint(id: h.id, kind: h.kind, title: h.title, detail: h.detail, range: r.documentRange,
                           replacement: r.isStale ? nil : h.replacement, source: h.source)
        dismissed.remove(hint.id)
        hints.removeAll { $0.hint.id == hint.id }
        hints.insert(Shown(hint: hint, offset: 0, generation: generation, seen: r.expected, anchor: r.anchor), at: 0)
        if hints.count > 4 { hints.removeLast(hints.count - 4) }
        current = 0
        onChange?()
        return r.isStale
    }
}
