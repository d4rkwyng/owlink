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

    /// The Mac's gate (OwlChatPanel.askGate): `saved` reads the saved AI settings as they are now, unforced.
    /// What "turned off" means depends on the engine the turn began with:
    /// - a server (LM Studio, Ollama, another Mac): Ask Cedric unticked, or the AI switch (`enabled`) off: a server is
    ///   never used while that switch is off (OwlChatSetup.chatSettings). A moved or unconfirmed server stops it too.
    /// - Apple Intelligence or the built-in engine: Ask Cedric unticked, or no on-device engine ready any more. The AI
    ///   switch is not part of it: Ask runs on these with the switch off (chatSettings forces `enabled`), which is the default.
    public static func forSaved(started: LocalAISettings, askAllowed: @escaping @Sendable () -> Bool,
                                saved: @escaping @Sendable () -> LocalAISettings,
                                appleAvailable: @escaping @Sendable () -> Bool,
                                builtInInstalled: @escaping @Sendable () -> Bool,
                                hasConsent: @escaping @Sendable (URL) -> Bool) -> OwlAskTurnGate {
        let server = started.backend.usesServer
        return forAsk(started: started, askAllowed: askAllowed,
                      current: {
                          let s = saved()
                          if server { return s.enabled ? s : nil }   // the AI switch off: no server may be sent to
                          return OwlChatSetup.chatSettings(s, appleAvailable: appleAvailable(), builtInInstalled: builtInInstalled())
                      },
                      hasConsent: hasConsent)
    }

    /// Builds the engine for an Ask and returns it with the settings the turn started with (the gate's baseline).
    /// `settings` is read BEFORE the engine is made (`make` may wait on the server for its model list; a server saved
    /// meanwhile must be seen by the gate, not become its baseline).
    public static func makeEngine<E: Sendable>(settings read: () -> LocalAISettings?,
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
