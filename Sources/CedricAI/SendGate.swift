import Foundation

/// The "may this automatic request still go out?" question, carried with the
/// request instead of threaded through every call. `OwlScheduler.start` sets it
/// (the document's `AutomaticSend.allowed`) around an automatic request;
/// `LocalModelClient` asks it again right before the first POST (after the name lookup) and before its one
/// retry, so a Quiet that began meanwhile (and may have ended) stops the send. nil: nothing to ask (a request
/// the user asked for, or a test with no gate).
public enum SendGate {
    /// A yes/no question asked when the answer is needed. The task-locals hold this
    /// struct, never a bare closure. The 0.7.2 candidate, whose task-locals here were
    /// typed `(@Sendable () -> Bool)?`, crashed on macOS 14 and 15 with EXC_BAD_ACCESS in
    /// `swift::TaskLocal::Storage::pushValue` <- `OwlScheduler.start`; with this struct it
    /// did not. A standalone repro did not crash, so the cause is seen with, not proven.
    /// Keep task-local values nominal types (TaskLocalTypeLintTests).
    public struct Check: Sendable {
        public let ask: @Sendable () -> Bool
        public init(_ ask: @escaping @Sendable () -> Bool) { self.ask = ask }
    }

    @TaskLocal public static var current: Check?

    /// True while Quiet has not begun again since the request started (`AutomaticSend.quietEpoch`
    /// unchanged). nil: nothing to compare.
    @TaskLocal public static var sameQuiet: Check?

    /// True when there is no gate, or the gate says yes right now.
    public static func allowed() -> Bool { current?.ask() ?? true }

    /// The POST (the first, or the schema-less retry) may go out: the gate says yes now AND no Quiet
    /// began since the request started (Quiet that began and ended meanwhile may have had text deleted).
    public static func mayRetry() -> Bool { allowed() && (sameQuiet?.ask() ?? true) }
}
