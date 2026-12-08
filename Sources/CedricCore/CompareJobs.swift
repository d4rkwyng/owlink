import Foundation

/// The running Compare With > Choose File jobs, one per tab, and the subtitle
/// each tab showed before "Reading…" replaced it.
///
/// A new compare in a tab cancels only that tab's earlier compare. The
/// subtitle is stashed once per tab, while a compare is pending, so a second
/// compare in the same tab does not take the first one's "Reading…" text as
/// the subtitle to put back. A cancelled job never calls its completion, so
/// `cancel(key:)` hands the stashed subtitle back.
public final class CompareJobs<Key: Hashable & Sendable>: @unchecked Sendable {
    public struct Ticket: Sendable { public let key: Key; public let generation: Int }
    private struct Entry { var job: FileCompare.Job?; let original: String; let reading: String; let generation: Int }
    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var counter = 0
    public init() {}

    /// Call before the tab's subtitle changes to `reading` (the text this
    /// compare shows while it works). Cancels this tab's pending job (if any)
    /// and keeps that compare's original subtitle.
    public func begin(key: Key, subtitle: String, reading: String) -> Ticket {
        lock.lock(); defer { lock.unlock() }
        let old = entries[key]
        old?.job?.cancel()
        counter += 1
        entries[key] = Entry(job: nil, original: old?.original ?? subtitle, reading: reading, generation: counter)
        return Ticket(key: key, generation: counter)
    }

    /// Records the job that `begin` made room for.
    public func attach(_ job: FileCompare.Job, to ticket: Ticket) {
        lock.lock(); defer { lock.unlock() }
        guard entries[ticket.key]?.generation == ticket.generation else { job.cancel(); return }
        entries[ticket.key]?.job = job
    }

    /// The compare finished; `current` is what the tab's subtitle reads now.
    /// The subtitle to put back, or nil to leave it alone: a newer compare in
    /// the same tab has taken over, or something else (Follow) has replaced
    /// this compare's "Reading…" text since.
    public func finish(_ ticket: Ticket, current: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[ticket.key], e.generation == ticket.generation else { return nil }
        entries[ticket.key] = nil
        return current == e.reading ? e.original : nil
    }

    /// Cancels the tab's pending compare; returns the subtitle to put back.
    public func cancel(key: Key) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries.removeValue(forKey: key) else { return nil }
        e.job?.cancel()
        return e.original
    }
}
