import Foundation

/// A turn that stopped because it may no longer send (astra-833): Ask Cedric was turned off, or the server
/// it was talking to is no longer the saved one. `reason` is plain words for the transcript.
public struct OwlAskStopped: Error, Equatable, Sendable {
    public let reason: String
    public init(reason: String) { self.reason = reason }
}

/// "May this Ask turn still send?", asked before every POST of the turn: each tool round, the
/// correction round, the absence retry, the retry without tools. nil: nothing to ask.
public struct OwlAskTurnGate: Sendable {
    /// nil: it may send. Otherwise why it must not, in words fit for the transcript.
    public let stopReason: @Sendable () -> String?
    public init(_ stopReason: @escaping @Sendable () -> String?) { self.stopReason = stopReason }

    /// The gate for a turn that started with `started`: stops when Ask is no longer allowed, when the saved
    /// engine is now a different server, or when that server was never confirmed.
    public static func forAsk(started: LocalAISettings, askAllowed: @escaping @Sendable () -> Bool,
                              current: @escaping @Sendable () -> LocalAISettings?,
                              hasConsent: @escaping @Sendable (URL) -> Bool) -> OwlAskTurnGate {
        OwlAskTurnGate {
            guard askAllowed(), let now = current() else { return String(localized: "Stopped: Ask Cedric was turned off.") }
            guard started.backend.usesServer else { return nil }
            guard now.backend.usesServer else { return String(localized: "Stopped: the AI engine was changed.") }
            if LocalEndpointPolicy.destinationKey(now.baseURL) == LocalEndpointPolicy.destinationKey(started.baseURL) { return nil }
            // A different server than the one this turn began with: no more of the document goes to the old one, and none to the new
            // one until it was confirmed (astra-465's destinationKey).
            if hasConsent(now.baseURL) { return String(localized: "Stopped: the AI server was changed.") }
            let host = now.baseURL.host ?? String(localized: "the new server")
            return String(localized: "Stopped: waiting for you to allow \(host).")
        }
    }

    /// Builds the engine for an Ask and returns it with the settings the turn started with (the gate's baseline).
    /// `settings` is read BEFORE the engine is made (`make` may wait on the server for its model list; a server saved
    /// meanwhile must be seen by the gate, not become its baseline).
    public static func makeEngine<E>(settings read: () -> LocalAISettings?,
                                     make: () async -> E?,
                                     isolation: isolated (any Actor)? = #isolation) async -> (engine: E?, started: LocalAISettings?) {
        let started = read()
        let engine = await make()
        return (engine, started)
    }

    /// Runs `body` (one engine turn) if the gate allows it now; the client asks the gate again after its name lookup,
    /// right before the POST, and before its retry without tools.
    static func guarded<T>(_ gate: OwlAskTurnGate?, _ body: () async throws -> T) async throws -> T {
        guard let gate else { return try await body() }
        if let why = gate.stopReason() { throw OwlAskStopped(reason: why) }
        let check = SendGate.Check { gate.stopReason() == nil }
        do {
            return try await SendGate.$current.withValue(check) { try await body() }
        } catch LocalAIError.cancelled {
            // The client's own look, after its name lookup or before the retry without tools, said no.
            if let why = gate.stopReason() { throw OwlAskStopped(reason: why) }
            throw LocalAIError.cancelled
        }
    }
}
