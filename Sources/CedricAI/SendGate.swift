import Foundation

/// The "may this automatic request still go out?" question, carried with the
/// request instead of threaded through every call. `OwlScheduler.start` sets it
/// (the document's `AutomaticSend.allowed`) around an automatic request;
/// `LocalModelClient.chat` asks it again before its one retry, so a Quiet that
/// began after the first POST stops the second. nil: nothing to ask (a request
/// the user asked for, or a test with no gate).
public enum SendGate {
    @TaskLocal public static var current: (@Sendable () -> Bool)?

    /// True when there is no gate, or the gate says yes right now.
    public static func allowed() -> Bool { current?() ?? true }
}
