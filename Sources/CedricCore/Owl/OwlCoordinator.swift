import Foundation

/// Where hints come from: the rules only, or the rules and an AI provider.
public enum OwlHintSource: String, Sendable, CaseIterable {
    case rules
    case rulesAndAI

    /// Rules + AI is selected only when the AI goes from off to on.
    /// A later change (the interval, the model, the address) leaves a
    /// Rules choice made in Cedric's Hints.
    public func afterAIApply(wasActive: Bool, isActive: Bool) -> OwlHintSource {
        isActive && !wasActive ? .rulesAndAI : self
    }
}

/// The providers the owl asks, in order. The rules register at launch; an
/// AI provider (the ai-owl branch) registers with `isAI: true`, which
/// enables the "Rules + AI" setting.
@MainActor
public final class OwlProviderRegistry {
    public private(set) var entries: [(provider: any OwlHintProvider, isAI: Bool)] = []
    /// Called after a provider registers or unregisters.
    public var onChange: (() -> Void)?

    public init() {}

    public func register(_ provider: any OwlHintProvider, isAI: Bool = false) {
        entries.removeAll { $0.provider.name == provider.name }
        entries.append((provider, isAI))
        onChange?()
    }

    public func unregister(name: String) {
        entries.removeAll { $0.provider.name == name }
        onChange?()
    }

    public var hasAIProvider: Bool { entries.contains { $0.isAI } }

    public func providers(for source: OwlHintSource) -> [any OwlHintProvider] {
        entries.filter { !$0.isAI || source == .rulesAndAI }.map(\.provider)
    }
}

/// Decides when to ask the providers and which hint to show.
///
/// - Asks at most once per `queryInterval` (30 s), and only once typing
///   has paused for `typingPause` (3 s) after some activity (an edit, an
///   open, a save, the app coming back).
/// - Shows each hint once per document (dedupe by `id`).
/// - "Not now" snoozes a hint id for `snoozeInterval` (1 h), after which it
///   may come back; "Don't show this again" is saved in UserDefaults.
/// - "Quiet for 1 hour" stops all queries until then.
///
/// No timers here: `nextDueDate` says when the app's single timer should
/// fire. The clock is injected so the tests run on a fake one.
@MainActor
public final class OwlCoordinator {
    public static let neverKey = "owlNeverShowHints"
    /// Quiet for 1 Hour, kept over a relaunch (`SavedQuiet`).
    public static let quietKey = "owlQuiet"
    /// Hints that are shown once ever (the letter easter egg).
    public static let onceEver: Set<String> = [RulesHintProvider.letterID]

    /// In-memory context for replay and bubble actions, never saved, logged or sent.
    /// Identical occurrences with identical surroundings cannot be distinguished by content.
    public struct Anchor: Equatable, Sendable {
        fileprivate static let sideLength = 32
        // Empty sides are ignored. Only document edges can leave a short, nonempty side.
        fileprivate let before: [UInt16]
        fileprivate let after: [UInt16]
        // The run starts at the document start, so the empty before side is a known edge.
        fileprivate let startsDocument: Bool
        // The run ends at the document end.
        fileprivate let endsDocument: Bool
        public static let empty = Anchor(before: [], after: [])

        init(before: [UInt16], after: [UInt16], startsDocument: Bool = false, endsDocument: Bool = false) {
            self.before = before
            self.after = after
            self.startsDocument = startsDocument
            self.endsDocument = endsDocument
        }

        /// Require the exact UTF-16 run. One matching informative side is enough.
        /// A full 32-unit side is informative. A shorter nonempty side must have
        /// reached a document edge and must still reach it to match. Ignore empty
        /// sides and sides clipped by a context window away from a document edge.
        /// With no informative side, including the default `.empty` anchor, check
        /// only the exact run. A purely repeating neighborhood makes identical
        /// runs indistinguishable.
        /// An edit within 32 units that changes the only informative side rules
        /// out the hint. A run at the document start counts the start as an informative edge:
        /// it stays valid while it starts there and its suffix is intact, even if text was appended.
        /// For Fix it, the owl says the text changed and checks again.
        /// An empty run (a fix that only inserts) has no text of its own to compare, so one side is not enough:
        /// both must match, and one captured at the document's start or end must still be there (astra-713).
        func matches(range: NSRange, expected: String, in text: NSString) -> Bool {
            func holds(_ units: some Collection<UInt16>, at start: Int) -> Bool {
                guard start >= 0, start <= text.length - units.count else { return false }
                return units.enumerated().allSatisfy { text.character(at: start + $0.offset) == $0.element }
            }
            guard range.length == expected.utf16.count, holds(expected.utf16, at: range.location) else { return false }
            let beforeStart = range.location - before.count
            let end = NSMaxRange(range)
            if expected.isEmpty {
                return (!startsDocument || range.location == 0) && (!endsDocument || end == text.length)
                    && (before.isEmpty || holds(before, at: beforeStart)) && (after.isEmpty || holds(after, at: end))
            }
            // A run captured at the document start stays valid while it still starts there
            // and the short suffix after it is untouched; text may have been added after it.
            // An edit inside the suffix or before the run rules it out.
            if startsDocument { return range.location == 0 && (after.isEmpty || holds(after, at: end)) }
            return (before.isEmpty && after.isEmpty)
                || (!before.isEmpty && (before.count == Self.sideLength || beforeStart == 0)
                    && holds(before, at: beforeStart))
                || (!after.isEmpty && (after.count == Self.sideLength || end == text.length - after.count)
                    && holds(after, at: end))
        }
    }

    /// Capture up to 32 UTF-16 units on each side within the provider's window.
    /// Keep raw units because a clip can split a surrogate pair.
    public static func capture(_ hint: OwlHint, context: OwlContext) -> (documentRange: NSRange, expected: String, anchor: Anchor)? {
        let text = context.text as NSString
        guard let r = hint.range, r.location >= 0, r.length >= 0, r.location <= text.length - r.length,
              let range = documentRange(hint, context: context) else { return nil }
        func side(_ indices: Range<Int>, edgeKnown: Bool) -> [UInt16] {
            guard indices.count == Anchor.sideLength || edgeKnown else { return [] }
            return indices.map { text.character(at: $0) }
        }
        let end = NSMaxRange(r)
        let before = side(max(0, r.location - Anchor.sideLength)..<r.location, edgeKnown: context.textStart == 0)
        let after = side(end..<min(text.length, end + Anchor.sideLength), edgeKnown: context.isWholeDocument)
        return (range, text.substring(with: r), Anchor(before: before, after: after,
                                                       startsDocument: context.textStart == 0 && r.location == 0,
                                                       endsDocument: context.isWholeDocument && end == text.length))
    }

    /// A hint the owl showed, kept for the popover's "Recent hints" so it
    /// can be shown again without asking any provider.
    public struct Shown: Equatable, Sendable {
        public let hint: OwlHint
        public let documentID: UUID
        public let date: Date
        /// The hint's range in the document when it was shown (nil: none,
        /// or no context was given).
        public let documentRange: NSRange?
        /// The text in `documentRange` when shown.
        public let expected: String?
        public let anchor: Anchor

        public init(hint: OwlHint, documentID: UUID, date: Date, documentRange: NSRange? = nil,
                    expected: String? = nil, anchor: Anchor = .empty) {
            self.hint = hint
            self.documentID = documentID
            self.date = date
            self.documentRange = documentRange
            self.expected = expected
            self.anchor = anchor
        }
    }

    /// What showing a recent hint again gives the bubble.
    public struct Replay: Equatable, Sendable {
        /// The stored hint; without its range and replacement when stale.
        public let hint: OwlHint
        /// Where it is in the document now (nil: no range, or stale).
        public let documentRange: NSRange?
        public let expected: String?
        public let anchor: Anchor
        /// The range or its surroundings no longer match, or the document
        /// is gone. Show only the title and detail.
        public let isStale: Bool
    }

    /// A recent hint, again. Never asks a provider and ignores `isEligible`
    /// (it was shown, so it is in `shownKeys`), the quiet hour and snoozes:
    /// the user asked for it. `document` is the document's text now (nil:
    /// it is closed). A ranged hint keeps its highlight and Fix it only
    /// while the expected text and anchor still match.
    public static func replay(_ shown: Shown, document: NSString?) -> Replay {
        let h = shown.hint
        guard h.range != nil else { return Replay(hint: h, documentRange: nil, expected: nil, anchor: .empty, isStale: false) }
        if let doc = document, let r = shown.documentRange, let expected = shown.expected,
           shown.anchor.matches(range: r, expected: expected, in: doc) {
            return Replay(hint: h, documentRange: r, expected: expected, anchor: shown.anchor, isStale: false)
        }
        let bare = OwlHint(id: h.id, kind: h.kind, title: h.title, detail: h.detail, source: h.source)
        return Replay(hint: bare, documentRange: nil, expected: nil, anchor: .empty, isStale: true)
    }

    public let registry: OwlProviderRegistry
    public var source: OwlHintSource = .rules
    public var queryInterval: TimeInterval = 30
    public var typingPause: TimeInterval = 3
    /// Brief pause before the first offline check of a freshly opened document.
    public var openPause: TimeInterval = 1
    public var snoozeInterval: TimeInterval = 3600
    public let clock: () -> Date
    /// Whether anything may be sent on its own now: Quiet, Never, "Not in
    /// This File" and automatic-off all feed it. Checked at send time.
    public let automaticSend: AutomaticSend
    private let defaults: UserDefaults
    private let uptime: () -> TimeInterval
    private let bootSession: String?

    public private(set) var lastActivity: Date?
    public private(set) var lastQuery: Date?
    public private(set) var pending = false
    /// Kept in `automaticSend`, the only copy of Quiet.
    public var quietUntil: Date? { automaticSend.quietUntil }
    public private(set) var never: Set<String>
    private var shownKeys = Set<String>()
    private var snoozedUntil: [String: Date] = [:]
    private var queriedDocuments = Set<UUID>()
    /// A freshly opened document awaiting its initial offline pass (bypasses queryInterval).
    public private(set) var openedDocumentID: UUID?
    /// Most recent first, at most `recentLimit`.
    public private(set) var recent: [Shown] = []
    public var recentLimit = 8
    /// How many times the providers were asked (tests, perf).
    public private(set) var queryCount = 0

    public init(registry: OwlProviderRegistry = OwlProviderRegistry(), defaults: UserDefaults = .standard,
                clock givenClock: (() -> Date)? = nil, uptime givenUptime: (() -> TimeInterval)? = nil,
                bootSession: String? = SavedQuiet.currentBootSession) {
        let clock = givenClock ?? { Date() }
        self.registry = registry
        self.defaults = defaults
        self.clock = clock
        self.bootSession = bootSession
        uptime = givenUptime ?? givenClock.map { c in { c().timeIntervalSinceReferenceDate } } ?? AutomaticSend.systemUptime
        automaticSend = AutomaticSend(clock: clock, uptime: uptime)
        // Quiet from before a relaunch (an update, say) goes on for what is left of it (astra-469).
        if let left = SavedQuiet(defaults.dictionary(forKey: Self.quietKey))?.remaining(now: clock(), uptime: uptime(), bootSession: bootSession) {
            automaticSend.setQuiet(until: clock().addingTimeInterval(left))
        }
        never = Set(defaults.stringArray(forKey: Self.neverKey) ?? [])
        automaticSend.setGrammarNever(never.contains(GrammarMap.globalID))
    }

    // MARK: When to ask

    /// Typing or a save: a query becomes due after the pause.
    public func noteActivity() {
        lastActivity = clock()
        pending = true
    }

    /// A document was opened: if it has not been checked yet, schedule an
    /// initial offline pass after openPause without waiting for queryInterval.
    public func noteOpen(documentID: UUID) {
        lastActivity = clock()
        pending = true
        if !queriedDocuments.contains(documentID) {
            openedDocumentID = documentID
        }
    }

    public func documentClosed(_ documentID: UUID) {
        queriedDocuments.remove(documentID)
        if openedDocumentID == documentID { openedDocumentID = nil }
    }

    /// When a query may run (nil: nothing pending).
    public var nextDueDate: Date? {
        guard pending, let act = lastActivity else { return nil }
        var due: Date
        if openedDocumentID != nil {
            due = act.addingTimeInterval(openPause)
        } else {
            due = act.addingTimeInterval(typingPause)
            if let q = lastQuery { due = max(due, q.addingTimeInterval(queryInterval)) }
        }
        if let quiet = quietUntil { due = max(due, quiet) }
        return due
    }

    public var isDue: Bool { nextDueDate.map { $0 <= clock() } ?? false }

    public var isQuiet: Bool { automaticSend.isQuiet() }

    public func quiet(for seconds: TimeInterval) {
        let end = clock().addingTimeInterval(seconds)
        automaticSend.setQuiet(until: end)
        defaults.set(SavedQuiet(end: end, length: seconds, deadline: uptime() + seconds, bootSession: bootSession).dictionary, forKey: Self.quietKey)
        watchQuiet()
    }
    public func endQuiet() {
        automaticSend.setQuiet(until: nil)
        defaults.removeObject(forKey: Self.quietKey)
        quietTimer?.cancel()
        quietTimer = nil
    }

    /// Called when Quiet's time is up, not when the user ends it (`endQuiet`). The app then ends it the same way,
    /// so open documents are checked again without waiting for an edit (astra-584).
    public var onQuietEnd: (@MainActor () -> Void)? { didSet { watchQuiet() } }
    private var quietTimer: DispatchWorkItem?

    private func watchQuiet() {
        quietTimer?.cancel()
        quietTimer = nil
        guard onQuietEnd != nil, let left = automaticSend.quietRemaining else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Early (the clock was set since): wait for the rest.
                if self.isQuiet { self.watchQuiet() } else { self.quietTimer = nil; self.onQuietEnd?() }
            }
        }
        quietTimer = item
        // The wall clock goes on while the Mac sleeps, as Quiet does.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(left, 0.05), execute: item)
    }

    // MARK: Asking

    /// Asks the providers if a query is due and returns the first hint not
    /// yet shown for this document (marked shown). Nil when not due or
    /// nothing new.
    /// `current` reports the document's length and edit generation once the
    /// providers have answered; a hint whose range (moved by `textStart`)
    /// falls outside the document, or that refers to text edited since the
    /// context was taken, is dropped.
    public func queryIfDue(_ window: OwlContextWindow, facts: OwlDocumentFacts,
                           current: () -> (length: Int, generation: Int)) async -> OwlHint? {
        guard isDue else { return nil }
        return await query(window, facts: facts, source: source, current: current)
    }

    /// Asked for (the owl clicked in a large document): the rules only,
    /// now, whatever the schedule; same filtering as a scheduled query.
    public func queryNow(_ window: OwlContextWindow, facts: OwlDocumentFacts,
                         current: () -> (length: Int, generation: Int)) async -> OwlHint? {
        await query(window, facts: facts, source: .rules, current: current)
    }

    private func query(_ window: OwlContextWindow, facts: OwlDocumentFacts, source: OwlHintSource,
                       current: () -> (length: Int, generation: Int)) async -> OwlHint? {
        lastQuery = clock()
        pending = false
        queriedDocuments.insert(window.context.documentID)
        openedDocumentID = nil
        queryCount += 1
        var hints: [OwlHint] = []
        for p in registry.providers(for: source) {
            if let f = p as? any OwlFactsAwareProvider {
                hints += await f.hints(for: window.context, facts: facts)
            } else {
                hints += await p.hints(for: window.context)
            }
        }
        // Only now: the window may have gone quiet while a provider ran.
        let now = current()
        return accept(hints, context: window.context, length: now.length, generation: now.generation)
    }

    /// Hints that arrive on their own (the AI scheduler's): the same
    /// filtering as a query — in the document, not edited since, not
    /// quiet, not shown/snoozed/never — then the first is marked shown and
    /// returned. `length`/`generation` describe the document now. Nil when
    /// the source is Rules or nothing is left.
    /// `userAsked`: the answer to Ask AI Now, which Quiet doesn't hold back (it was sent in spite of it).
    public func accept(_ hints: [OwlHint], context: OwlContext, length: Int, generation: Int, userAsked: Bool = false) -> OwlHint? {
        let ok = hints.filter { Self.matchesDocument($0, context: context, length: length, generation: generation) }
        guard userAsked || !isQuiet, let hint = ok.first(where: { isEligible($0, documentID: context.documentID) }) else { return nil }
        markShown(hint, documentID: context.documentID, context: context)
        return hint
    }

    /// `accept` for hints from an AI source: dropped unless "Rules + AI" is on. An answer is about the
    /// text it was asked about, so once the document has been edited (`generation` is the document's
    /// live one) every hint is dropped, a rangeless one too (astra-694): `matchesDocument` only tests
    /// the generation for a hint with a range. A scroll (same generation) drops nothing. Rules hints
    /// through `accept` keep their own rule: a rangeless one always matches.
    public func acceptAI(_ hints: [OwlHint], context: OwlContext, length: Int, generation: Int, userAsked: Bool = false) -> OwlHint? {
        guard source == .rulesAndAI, registry.hasAIProvider else { return nil }
        guard generation == context.editGeneration else { return nil }
        return accept(hints, context: context, length: length, generation: generation, userAsked: userAsked)
    }

    /// The hint's range, converted to the document (`location + textStart`).
    public static func documentRange(_ hint: OwlHint, context: OwlContext) -> NSRange? {
        hint.range.map { NSRange(location: $0.location + context.textStart, length: $0.length) }
    }

    /// A hint without a range always matches; one with a range must lie
    /// inside both the context text and the document, and the document
    /// must not have been edited since the context was taken.
    public static func matchesDocument(_ hint: OwlHint, context: OwlContext, length: Int, generation: Int) -> Bool {
        guard let r = hint.range else { return true }
        guard r.location >= 0, r.length >= 0, NSMaxRange(r) <= (context.text as NSString).length else { return false }
        guard let d = documentRange(hint, context: context), NSMaxRange(d) <= length else { return false }
        return generation == context.editGeneration
    }

    public func isEligible(_ hint: OwlHint, documentID: UUID) -> Bool {
        if never.contains(hint.id) { return false }
        if let until = snoozedUntil[hint.id], until > clock() { return false }
        return !shownKeys.contains(key(hint.id, documentID))
    }

    /// Remember the range, text and anchor from the provider's context for replay.
    public func markShown(_ hint: OwlHint, documentID: UUID, context: OwlContext? = nil) {
        shownKeys.insert(key(hint.id, documentID))
        recent.removeAll { $0.hint.id == hint.id && $0.documentID == documentID }
        let captured = context.flatMap { Self.capture(hint, context: $0) }
        recent.insert(Shown(hint: hint, documentID: documentID, date: clock(), documentRange: captured?.documentRange,
                            expected: captured?.expected, anchor: captured?.anchor ?? .empty), at: 0)
        if recent.count > recentLimit { recent.removeLast(recent.count - recentLimit) }
        if Self.onceEver.contains(hint.id) { neverShowAgain(hint.id) }
    }

    // MARK: Answers

    /// "Not now": not for `snoozeInterval`; then it may come back, in any document.
    public func snooze(_ id: String) {
        snoozedUntil[id] = clock().addingTimeInterval(snoozeInterval)
        shownKeys = shownKeys.filter { !$0.hasSuffix("|" + id) }
    }

    /// "Don't show this again" (saved).
    public func neverShowAgain(_ id: String) {
        guard never.insert(id).inserted else { return }
        defaults.set(never.sorted(), forKey: Self.neverKey)
        automaticSend.setGrammarNever(never.contains(GrammarMap.globalID))
    }

    public func resetNeverShown() {
        never = []
        defaults.removeObject(forKey: Self.neverKey)
        automaticSend.setGrammarNever(false)
    }

    private func key(_ id: String, _ doc: UUID) -> String { doc.uuidString + "|" + id }
}
