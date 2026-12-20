import Foundation
import CedricCore

/// A result that arrives after its request is kept only while it is still about what the user has now
/// (astra-783, astra-820): the same engine and server the request was made for, and an answer that really
/// finished. Pure decisions, so the Mac panels and the iOS views share one rule and a test can drive it.
public enum AIResultCurrency {
    /// Numbers a series of runs of one kind (Test Connection): only the newest may write its result.
    public struct Latest: Sendable {
        private var n = 0
        public init() {}
        public mutating func begin() -> Int { n += 1; return n }
        public func isLatest(_ run: Int) -> Bool { run == n }
    }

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
        // The model list comes from this address: a proxy may serve other models at another path or query on one host.
        func route(_ u: URL) -> String { u.path.hasSuffix("/") ? String(u.path.dropLast()) : u.path }
        return LocalEndpointPolicy.destinationKey(a.baseURL) == LocalEndpointPolicy.destinationKey(b.baseURL)
            && route(a.baseURL) == route(b.baseURL) && a.baseURL.query == b.baseURL.query
    }

    /// An error that ended a turn after part of the answer arrived, where that part is kept (marked by the error): a stream
    /// that was cut off, stopped at the server's limit, or broke with a server error. Other failures show the error alone.
    public static func keepsPartial(for error: Error) -> Bool {
        switch error as? LocalAIError {
        case .cutOff?, .cutAtLimit?, .serverError?: return true
        default: return false
        }
    }

    /// What the transcript's note says for an Ask turn that ended with `error`. `streamed` is the text that
    /// arrived first. A user Stop and an answer cut off mid-stream keep it (followed by the error, in brackets); any other failure does not.
    public static func failedTurnText(streamed: String, error: String, keepsPartial: Bool,
                                      guard mode: ScriptVerdict.Guard?, forced: ScriptVerdict.Reason?) -> String {
        guard keepsPartial, !streamed.isEmpty else { return error }
        let partial = OwlChatRunner.storedText(answer: "", streamed: streamed, guard: mode, forced: forced)
        return partial.isEmpty ? error : partial + " (" + error + ")"
    }
}
