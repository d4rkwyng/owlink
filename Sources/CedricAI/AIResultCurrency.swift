import Foundation
import CedricCore

/// A result that arrives after its request is kept only while it is still about what the user has now
/// (astra-783, astra-820): the same engine and server the request was made for, and an answer that really
/// finished. Pure decisions, so the Mac panels and the iOS views share one rule and a test can drive it.
public enum AIResultCurrency {
    /// Test Connection's report for `started`: nil when the saved settings (`now`, read after the wait) name a
    /// different engine or server, because its model list is the old server's and must not be stored or offered.
    public static func connectionReport(started: LocalAISettings, now: () -> LocalAISettings,
                                        test: () async -> ConnectionReport,
                                        isolation: isolated (any Actor)? = #isolation) async -> ConnectionReport? {
        let report = await test()
        return sameEngine(started, now()) ? report : nil
    }

    /// Both name the same engine and, for a server engine, the same server (`LocalEndpointPolicy.destinationKey`:
    /// scheme, host and port; addresses with no host by their text). The model, interval and switches do not
    /// matter: they do not change what a server answers to "which models do you have".
    public static func sameEngine(_ a: LocalAISettings, _ b: LocalAISettings) -> Bool {
        guard a.backend == b.backend else { return false }
        guard a.backend.usesServer else { return true }
        // An address with no host has one `destinationKey` whatever it says: compare what was typed instead.
        if a.baseURL.host?.isEmpty ?? true || b.baseURL.host?.isEmpty ?? true {
            return a.baseURL.absoluteString == b.baseURL.absoluteString
        }
        return LocalEndpointPolicy.destinationKey(a.baseURL) == LocalEndpointPolicy.destinationKey(b.baseURL)
    }

    /// What the transcript's note says for an Ask turn that ended with `error`. `streamed` is the text that
    /// arrived first. A user Stop keeps it (and says "Stopped."); a failure does not.
    public static func failedTurnText(streamed: String, error: String, stopped: Bool,
                                      guard mode: ScriptVerdict.Guard?, forced: ScriptVerdict.Reason?) -> String {
        guard stopped, !streamed.isEmpty else { return error }
        let partial = OwlChatRunner.storedText(answer: "", streamed: streamed, guard: mode, forced: forced)
        return partial.isEmpty ? error : partial + " (" + error + ")"
    }
}
