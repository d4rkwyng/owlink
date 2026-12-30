import Foundation
import os
import CedricCore

/// Budget/latency log. Counts only — no document text, no file names, no
/// model output ever reaches the log. A server's model name is private: it can be the path of a file (astra-503).
enum AILog {
    static let logger = Logger(subsystem: "net.mindtricks.cedric", category: "owl-ai")
}

/// The owl's local-AI provider: sends the capped context (visible range +
/// margin, ≤ 8 KB), the language and the file name to a local or LAN
/// OpenAI-compatible server and turns the answer into ≤ 2 hints.
///
/// Ranges in the returned hints are UTF-16 offsets into `context.text`
/// (the text the provider was given), not document offsets.
public struct LocalModelHintProvider: OwlHintProvider, OwlAutomaticGate {
    private let presence = ServerModelPresence()

    /// Not while the server says it doesn't have the model: the text would be sent for nothing (astra-778). The server's
    /// list (no text) is asked now and then whether it is back.
    public var allowsAutomaticRequests: Bool {
        guard presence.missing else { return true }
        if presence.mayLook(now: clock.now) {
            let (client, model, automatic, presence) = (client, model, automatic, presence)
            Task.detached(priority: .utility) {
                guard let models = try? await client.listModels() else { return }
                // On Automatic the next check asks whichever model is picked then.
                if automatic ? ModelPicker.pick(models) != nil : models.contains(where: { $0.id == model }) { presence.set(missing: false) }
            }
        }
        return false
    }
    public var isUnhealthy: Bool { false }

    public let client: LocalModelClient
    public let model: String
    /// The model was picked, not chosen: each request asks again what the server has in memory, which may have changed
    /// (Ollama drops an idle model after 5 minutes), so a check never brings a big one back.
    let automatic: Bool
    public let maxTokens: Int
    let clock: any OwlClock

    public var name: String { "local:\(model)" }

    public init(client: LocalModelClient, model: String, maxTokens: Int = 320, automatic: Bool = false,
                clock: any OwlClock = SystemClock()) {
        self.client = client
        self.model = model
        self.maxTokens = maxTokens
        self.automatic = automatic
        self.clock = clock
    }

    public func hints(for context: OwlContext) async -> [OwlHint] {
        (try? await requestHints(for: context)) ?? []
    }

    public func checkedHints(for context: OwlContext) async throws -> [OwlHint] { try await requestHints(for: context) }

    /// The throwing variant, for "Test" buttons and the real check.
    public func requestHints(for context: OwlContext) async throws -> [OwlHint] {
        guard HintPrompt.hasEnoughText(context.text) else { return [] }
        var model = model
        if automatic {
            // Nothing this server could answer with unless it loads a big one: no text is sent.
            guard let now = ModelPicker.pick(try await client.listModels()) else { throw LocalAIError.http(404) }
            model = now.id
        }
        let text = HintPrompt.capped(context.text)
        let messages = HintPrompt.messages(for: context, text: text, model: model, server: true)
        let sentBytes = messages.reduce(0) { $0 + $1.content.utf8.count }
        do {
            let result = try await client.chat(model: model, messages: messages, maxTokens: maxTokens,
                                               jsonSchema: HintPrompt.schema, clock: clock)
            presence.set(missing: false)
            try Task.checkCancellation()
            let hints = HintPrompt.parse(result.content, text: text, source: "local:\(model)", language: context.language,
                                     wholeDocument: HintPrompt.sentIsWhole(context, text: text))
            AILog.logger.info("""
                owl-ai ok model=\(model, privacy: .private(mask: .hash)) gen=\(context.editGeneration) \
                sentBytes=\(sentBytes) promptTokens=\(result.promptTokens ?? -1) \
                completionTokens=\(result.completionTokens ?? -1) \
                latencyMs=\(Int(result.latency * 1000)) hints=\(hints.count)
                """)
            return hints
        } catch {
            let kind: String
            switch error {
            case LocalAIError.cancelled, is CancellationError: kind = "cancelled"
            case LocalAIError.timedOut: kind = "timeout"
            case LocalAIError.http(let code):
                kind = "http\(code)"
                if code == 404 { presence.set(missing: true) }
            case LocalAIError.endpointNotLocal: kind = "refused-nonlocal"
            default: kind = "error"
            }
            AILog.logger.info("owl-ai \(kind, privacy: .public) model=\(model, privacy: .private(mask: .hash)) gen=\(context.editGeneration) sentBytes=\(sentBytes)")
            throw error
        }
    }
}

/// Whether the server still has the model a provider was made for.
final class ServerModelPresence: @unchecked Sendable {
    static let lookEvery: TimeInterval = 60
    private let lock = NSLock()
    private var _missing = false
    private var looked: TimeInterval?

    var missing: Bool { lock.withLock { _missing } }
    func set(missing: Bool) { lock.withLock { _missing = missing; if !missing { looked = nil } } }
    func mayLook(now: TimeInterval) -> Bool {
        lock.withLock {
            if let looked, now - looked < Self.lookEvery { return false }
            looked = now
            return true
        }
    }
}

/// The provider-registry hook. The owl UI (branch owl-ui) owns the registry;
/// it asks this factory for a provider and gets nil while the feature is off.
public enum LocalAIOwl {
    /// nil when disabled, when the engine isn't available, when a server
    /// endpoint isn't local/LAN, or when no model is configured and none is
    /// loaded or small enough to pick. Goes through the settings' `AIEngine`.
    public static func makeProvider(settings: LocalAISettings,
                                    session: URLSession? = nil) async -> (any OwlHintProvider)? {
        await makeProvider(settings: settings, session: session, configureClient: { _ in })
    }

    /// The same, with a say over a server engine's client
    /// (`AIEngines.engine(for:session:configureClient:)`). Tests only.
    static func makeProvider(settings: LocalAISettings, session: URLSession?,
                             configureClient: (inout LocalModelClient) -> Void) async -> (any OwlHintProvider)? {
        guard settings.enabled else { return nil }
        let engine = AIEngines.engine(for: settings, session: session, configureClient: configureClient)
        guard engine.isAvailable else { return nil }
        return await engine.makeProvider(model: settings.model)
    }
}
