import Foundation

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
    private var quietEnd: Date?
    private var epoch = 0
    private var grammarNever = false
    private var hintsOff = Set<UUID>()
    private var automaticOn = true
    // Fail-closed: an owner must wire setGrammarProseOn; OwlHub does so in its init.
    private var grammarProseOn: @Sendable () -> Bool = { false }

    public init(clock: @escaping () -> Date = { Date() }) {
        self.clock = clock
    }

    public func setQuiet(until date: Date?) {
        lock.withLock {
            quietEnd = date
            if date != nil { epoch += 1 }
        }
    }

    /// Counts the times Quiet began. A request captures it when it starts; a later retry that sees
    /// a different value knows Quiet began (and may have ended again) in between, so the gate
    /// answering yes right now is not enough: text may have been deleted during that Quiet.
    public var quietEpoch: Int { lock.withLock { epoch } }

    /// When Quiet ends (nil: not set). The one place Quiet is kept.
    public var quietUntil: Date? { lock.withLock { quietEnd } }

    /// Quiet is on now. Not the other reasons: the context feed uses this,
    /// since it must still pass an asked-for check's edits on.
    public func isQuiet(now: Date? = nil) -> Bool {
        let at = now ?? clock()
        return lock.withLock { quietEnd.map { $0 > at } ?? false }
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
        userAsked || grammarAllowed(for: document)
    }

    /// What an automatic request asks again right before it goes out; nil
    /// for one the user asked for (never gated). The Mac's grammar pass
    /// (`Grammar.checkWithAI`) builds its closure here, so a test can run it.
    /// `fileAllows`: read each time the gate is asked, not once at the start: false when the file's
    /// language or name is now one the grammar pass must not check (Language changed to JSON, Save As .log).
    public func sendGate(userAsked: Bool, document: UUID, fileAllows: (@Sendable () -> Bool)? = nil) -> (@Sendable () -> Bool)? {
        if userAsked { return nil }
        // The pass awaits masking and model discovery after this; a Quiet that began (and may have
        // ended again) since the gate was built could have had the captured text deleted.
        let began = quietEpoch
        let gate: @Sendable () -> Bool = { [self] in
            quietEpoch == began && grammarAllowed(for: document) && (fileAllows?() ?? true)
        }
        return gate
    }

    /// True when nothing above says no. `document` nil: only the
    /// document-independent reasons are looked at.
    public func allowed(for document: UUID? = nil, now: Date? = nil) -> Bool {
        let at = now ?? clock()
        return lock.withLock {
            if !automaticOn { return false }
            if let q = quietEnd, q > at { return false }
            if let d = document, hintsOff.contains(d) { return false }
            return true
        }
    }

    /// `allowed`, "Check grammar in prose" is on, and the grammar hint's own
    /// "Don't show this again" is not on. Only the automatic grammar pass asks
    /// this; the scheduler asks `allowed`.
    public func grammarAllowed(for document: UUID? = nil, now: Date? = nil) -> Bool {
        guard allowed(for: document, now: now) else { return false }
        let (never, read) = lock.withLock { (grammarNever, grammarProseOn) }
        return !never && read()
    }
}
