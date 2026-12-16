import Foundation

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
        return report
    }

    /// What the transcript's note says for an Ask turn that ended with `error`. `streamed` is the text that
    /// arrived first. A user Stop keeps it (and says "Stopped."); a failure does not.
    public static func failedTurnText(streamed: String, error: String, stopped: Bool,
                                      guard mode: ScriptVerdict.Guard?, forced: ScriptVerdict.Reason?) -> String {
        let partial = !streamed.isEmpty
            ? OwlChatRunner.storedText(answer: "", streamed: streamed, guard: mode, forced: forced) : streamed
        return partial.isEmpty ? error : partial + " (" + error + ")"
    }
}
