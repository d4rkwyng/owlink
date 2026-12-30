import Foundation

/// What Ask Cedric works out about the document before its first model call: the part to send, the offline checks,
/// the lookups, and the plan for reading a long document in parts. Each reads the whole document, so they stay off
/// the main thread: on a long log they held up typing (fable-08).
public enum OwlAskPrep {
    /// Runs `work` off the main thread, with the caller's task-local values and priority. It always runs to its
    /// end: the caller checks afterwards that its question is still the one being asked.
    public nonisolated static func offMain<T: Sendable>(_ work: @Sendable () -> T) async -> T { work() }
}
