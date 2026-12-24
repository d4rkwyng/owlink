import Foundation
import os

/// The one answer to "may Cedric send text to an AI on its own right now?".
///
/// Every automatic send (the scheduler's hints, the Mac's automatic AI
/// grammar) asks `allowed(for:now:)` at the moment the request is about to
/// go out, not when it was queued, so a choice made in between holds:
///
/// - Quiet for 1 Hour (and until it is ended or runs out),
/// - automatic checks off (`automaticOn`),
/// - "Not in This File" for that document.
///
/// "Don't show this again" for grammar hints (`grammarNever`) is NOT part of
/// `allowed`: it and "Check grammar in prose" concern the grammar pass only
/// (`grammarAllowed`), not the scheduler's other hints.
///
/// A request the user asked for (Ask AI Now, Check Grammar with Cedric,
/// Ask) does not consult it. Thread-safe: the scheduler's actor reads it
/// while the main actor changes it.
public final class AutomaticSend: @unchecked Sendable {
    private let lock = NSLock()
    private let clock: () -> Date
    /// Seconds that only go forward, asleep or awake: Quiet ends by these, so setting the Mac's clock forward
    /// doesn't end it early (astra-646). `quietEnd` is only what is shown and compared with other dates.
    private let uptime: () -> TimeInterval
    private var quietEnd: Date?
    private var quietDeadline: TimeInterval?
    private var epoch = 0
    private var grammarNever = false
    private var hintsOff = Set<UUID>()
    private var automaticOn = true
    // Fail-closed: an owner must wire setGrammarProseOn; OwlHub does so in its init.
    private var grammarProseOn: @Sendable () -> Bool = { false }

    /// `clock` and no `uptime` (tests): the clock's own time is what passes.
    public init(clock: (() -> Date)? = nil, uptime: (() -> TimeInterval)? = nil) {
        self.clock = clock ?? { Date() }
        self.uptime = uptime ?? clock.map { c in { c().timeIntervalSinceReferenceDate } } ?? Self.systemUptime
    }

    /// Seconds since the Mac started, with the time it slept.
    public static func systemUptime() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    /// Why an automatic grammar send was refused. Only the reason is kept or logged, never any text (astra-662).
    public enum Refusal: String, Sendable, CaseIterable {
        case automaticOff = "automatic checks are off"
        case quiet = "Quiet for 1 Hour is on"
        case notInThisFile = "Not in This File is on"
        case grammarNever = "grammar hint turned off"
        case grammarOff = "Check grammar in prose is off"
        case quietBeganSinceStart = "Quiet began since the check started"
        case fileNotChecked = "the file's language or name is not checked for grammar"
    }
    private var refusals: [Refusal: Int] = [:]
    private static let log = Logger(subsystem: "CedricCore", category: "AutomaticSend")

    /// How often the grammar send gate has refused for `reason`, so a test (or a VM gate) can show "no POST" was the gate.
    public func refusalCount(_ reason: Refusal) -> Int { lock.withLock { refusals[reason, default: 0] } }

    private func noteRefused(_ reason: Refusal) {
        lock.withLock { refusals[reason, default: 0] += 1 }
        Self.log.debug("grammar send refused (\(reason.rawValue, privacy: .public))")
    }

    public func setQuiet(until date: Date?) {
        let deadline = date.map { uptime() + $0.timeIntervalSince(clock()) }
        lock.withLock {
            quietEnd = date
            quietDeadline = deadline
            if date != nil { epoch += 1 }
        }
    }

    /// Counts the times Quiet began. A request captures it when it starts; a later retry that sees
    /// a different value knows Quiet began (and may have ended again) in between, so the gate
    /// answering yes right now is not enough: text may have been deleted during that Quiet.
    public var quietEpoch: Int { lock.withLock { epoch } }

    /// When Quiet ends (nil: not set). The one place Quiet is kept.
    public var quietUntil: Date? {
        let (end, deadline) = lock.withLock { (quietEnd, quietDeadline) }
        guard let end, let deadline else { return nil }
        // The clock was set since: when it will say, by its time now.
        let now = clock().addingTimeInterval(deadline - uptime())
        return abs(now.timeIntervalSince(end)) < 1 ? end : now
    }
    /// How long Quiet still lasts (nil: it is off or over).
    public var quietRemaining: TimeInterval? {
        guard let deadline = lock.withLock({ quietDeadline }) else { return nil }
        let left = deadline - uptime()
        return left > 0 ? left : nil
    }

    /// Quiet is on now. Not the other reasons: the context feed uses this,
    /// since it must still pass an asked-for check's edits on.
    public func isQuiet(now: Date? = nil) -> Bool {
        guard let now else { return quietRemaining != nil }
        return quietUntil.map { $0 > now } ?? false
    }
    /// "Don't show this again" on the grammar hint: stops the automatic grammar pass only.
    public func setGrammarNever(_ on: Bool) { lock.withLock { grammarNever = on } }
    public func setHintsOff(_ document: UUID, _ off: Bool) {
        lock.withLock { if off { hintsOff.insert(document) } else { hintsOff.remove(document) } }
    }
    public func setAutomaticOn(_ on: Bool) { lock.withLock { automaticOn = on } }
    /// Where "Check grammar in prose" is read from (default: off until wired). The app wires it once,
    /// to the live setting; `grammarAllowed` calls it when the request is about to go out, so
    /// no copy of the value can go stale. Must be safe to call from any thread.
    public func setGrammarProseOn(_ read: @escaping @Sendable () -> Bool) { lock.withLock { grammarProseOn = read } }

    /// For an automatic pass about to start: the user asking always may.
    public func mayStart(userAsked: Bool, document: UUID) -> Bool {
        if userAsked { return true }
        guard let why = grammarRefusal(for: document) else { return true }
        noteRefused(why)
        return false
    }

    /// What an automatic request asks again right before it goes out; nil
    /// for one the user asked for (never gated). The Mac's grammar pass
    /// (`Grammar.checkWithAI`) builds its closure here, so a test can run it.
    /// `fileAllows`: read each time the gate is asked, not once at the start: false when the file's
    /// language or name is now one the grammar pass must not check (Language changed to JSON, Save As .log).
    /// `askAllows`: Ask Cedric is still on; the only thing a pass the user asked for is held to (astra-626).
    public func sendGate(userAsked: Bool, document: UUID, fileAllows: (@Sendable () -> Bool)? = nil,
                         askAllows: (@Sendable () -> Bool)? = nil) -> (@Sendable () -> Bool)? {
        if userAsked { return askAllows }
        // The pass awaits masking and model discovery after this; a Quiet that began (and may have
        // ended again) since the gate was built could have had the captured text deleted.
        let began = quietEpoch
        let gate: @Sendable () -> Bool = { [self] in
            if quietEpoch != began { noteRefused(.quietBeganSinceStart); return false }
            if let why = grammarRefusal(for: document) { noteRefused(why); return false }
            if !(fileAllows?() ?? true) { noteRefused(.fileNotChecked); return false }
            return true
        }
        return gate
    }

    /// True when nothing above says no. `document` nil: only the
    /// document-independent reasons are looked at.
    public func allowed(for document: UUID? = nil, now: Date? = nil) -> Bool {
        refusal(for: document, now: now) == nil
    }

    private func refusal(for document: UUID?, now: Date?) -> Refusal? {
        let quiet = isQuiet(now: now)
        return lock.withLock {
            if !automaticOn { return .automaticOff }
            if quiet { return .quiet }
            if let d = document, hintsOff.contains(d) { return .notInThisFile }
            return nil
        }
    }

    /// `allowed`, "Check grammar in prose" is on, and the grammar hint's own
    /// "Don't show this again" is not on. Only the automatic grammar pass asks
    /// this; the scheduler asks `allowed`.
    public func grammarAllowed(for document: UUID? = nil, now: Date? = nil) -> Bool {
        grammarRefusal(for: document, now: now) == nil
    }

    private func grammarRefusal(for document: UUID? = nil, now: Date? = nil) -> Refusal? {
        if let why = refusal(for: document, now: now) { return why }
        let (never, read) = lock.withLock { (grammarNever, grammarProseOn) }
        if never { return .grammarNever }
        return read() ? nil : .grammarOff
    }
}
