import Foundation
import CedricCore

/// Ask Cedric on an online service. Everything it sends has passed the
/// person's `OnlineAsk`; with none there, it sends nothing.
public struct OnlineChatEngine: OwlChatEngine {
    public let client: OnlineClient
    public let model: String

    public init(client: OnlineClient, model: String) {
        self.client = client
        self.model = model
    }

    public var title: String { "\(client.service.company(at: client.baseURL)) · \(HintSource.shortModelName(model))" }
    public var scoreKey: String { Self.scoreKey(client.service, model) }
    static func scoreKey(_ service: OnlineService, _ model: String) -> String { "online:\(service.rawValue):\(model)" }
    /// These services' models read far more; what goes out for one question stays bounded.
    public var contextBudget: Int { client.service == .other ? ContextWindow.serverBudget(contextTokens: nil) : 100_000 }
    public var usesServer: Bool { true }
    public var destination: String { OwlChatDestination.server(client.baseURL) }
    public var serverBaseURL: URL? { client.baseURL }

    public func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                     onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        guard let ask = OnlineAsk.current else {
            throw OnlineAIError(message: String(localized: "An online service answers only what you ask in Ask Cedric."))
        }
        try client.check()
        // Owlink's own instructions (`.system`) hold nothing of the document's.
        var pieces: [String] = []
        for m in messages {
            switch m {
            case .system: break
            case .user(let s), .assistant(let s), .toolResult(_, _, let s): pieces.append(s)
            case .toolCalls(let calls): pieces += calls.flatMap(\.arguments.strings)
            }
        }
        let safe = try await ask.outgoing(pieces, to: destination, company: client.service.company(at: client.baseURL))
        let sent = Dictionary(zip(pieces, safe), uniquingKeysWith: { a, _ in a })
        let text: @Sendable (String) -> String = { sent[$0] ?? "" }
        return client.service == .claude
            ? try await claude(messages, tools: tools, ask: ask, maxTokens: maxTokens, text: text, onText: onText)
            : try await openAI(messages, tools: tools, ask: ask, maxTokens: maxTokens, text: text, onText: onText)
    }

    // MARK: Claude

    private func claude(_ messages: [OwlChatMessage], tools: [OwlToolSpec], ask: OnlineAsk, maxTokens: Int,
                        text: @Sendable (String) -> String, onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        var turns: [String: ClaudeTurn] = [:]
        for case .toolCalls(let calls) in messages {
            for c in calls { turns[c.id] = await ask.turn(for: c.id) }
        }
        let wire = ClaudeMessages.render(messages, text: text, turn: { turns[$0] })
        // The same tools all the way through one question: Claude's thinking is tied to them. "none" keeps it from using them.
        let offered = await ask.offer(tools)
        // Thinking counts as well, so the limit is well above the answer's own.
        var body: [String: Any] = ["model": model, "system": wire.system, "messages": wire.messages,
                                   "max_tokens": max(maxTokens, 16_000), "stream": true]
        if !offered.isEmpty {
            body["tools"] = offered.map(ClaudeMessages.tool)
            body["tool_choice"] = ["type": tools.isEmpty ? "none" : "auto"]
        }
        let acc = Locked(ClaudeStreamAccumulator())
        try await client.stream("messages", body: body) { payload in
            let t = acc.mutate { $0.add(payload) }
            if !t.isEmpty { onText(t) }
            return acc.mutate { $0.finished || $0.error != nil }
        }
        let got = acc.mutate { $0 }
        if let e = got.error { throw LocalAIError.serverError(e) }
        guard got.finished else { throw LocalAIError.cutOff }
        switch got.stopReason {
        case "refusal": throw OnlineAIError(message: String(localized: "Claude declined to answer this."))
        case "max_tokens", "model_context_window_exceeded": throw LocalAIError.cutAtLimit
        default: break
        }
        guard let turn = got.turn() else { throw LocalAIError.badToolCall }
        let calls = got.stopReason == "tool_use" ? got.calls(in: turn) : []
        guard !calls.isEmpty, !tools.isEmpty else { return .answer(ask.restored(got.text)) }
        for c in calls { await ask.remember(turn, for: c.id) }
        return .toolCalls(calls.map { OwlToolCall(id: $0.id, name: $0.name, arguments: ask.restored($0.arguments)) })
    }

    // MARK: OpenAI and servers like it

    private func openAI(_ messages: [OwlChatMessage], tools: [OwlToolSpec], ask: OnlineAsk, maxTokens: Int,
                        text: @Sendable (String) -> String, onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        let wire = messages.map { m -> OwlChatMessage in
            switch m {
            case .system: return m
            case .user(let s): return .user(text(s))
            case .assistant(let s): return .assistant(text(s))
            case .toolCalls(let calls): return .toolCalls(calls.map { .init(id: $0.id, name: $0.name, arguments: $0.arguments.mapStrings(text)) })
            case .toolResult(let id, let name, let s): return .toolResult(callID: id, name: name, content: text(s))
            }
        }
        var body: [String: Any] = ["model": model, "messages": ServerChatEngine.render(wire), "stream": true]
        if client.service == .openAI {
            // Its newer models think first, which counts as well; they refuse `max_tokens`.
            body["max_completion_tokens"] = max(maxTokens, 16_000)
            body["store"] = false
        } else {
            body["max_tokens"] = maxTokens
        }
        if !tools.isEmpty { body["tools"] = tools.map(ServerChatEngine.toolJSON) }
        let acc = Locked(OpenAIStreamAccumulator())
        try await client.stream("chat/completions", body: body) { payload in
            let t = acc.mutate { $0.add(payload) }
            if !t.isEmpty { onText(t) }
            return payload == "[DONE]"
        }
        let got = acc.mutate { $0 }
        switch got.problem {
        case .serverError(let m)?: throw LocalAIError.serverError(m)
        case .lengthLimit?: throw LocalAIError.cutAtLimit
        case .badToolCall?: throw got.finished ? LocalAIError.badToolCall : LocalAIError.cutOff
        case nil: break
        }
        guard got.finished else { throw LocalAIError.cutOff }
        if got.finishReason == "content_filter" {
            throw OnlineAIError(message: String(localized: "\(client.service.company(at: client.baseURL)) declined to answer this."))
        }
        guard !got.toolCalls.isEmpty, !tools.isEmpty else { return .answer(ask.restored(got.content)) }
        return .toolCalls(got.toolCalls.map { OwlToolCall(id: $0.id, name: $0.name, arguments: ask.restored($0.arguments)) })
    }
}

/// Settings' side of an online service: its models and a connection test. It makes no hint provider.
public struct OnlineEngine: AIEngine {
    public let client: OnlineClient?
    public var kind: LocalAISettings.Backend { .online }
    public var isAvailable: Bool { true }
    public var unavailableReason: String? { nil }
    public var needsAddress: Bool { false }
    public func models() async throws -> [LocalModelInfo] {
        guard let client else { throw LocalAIError.badResponse }
        return try await client.models()
    }
    public func test() async -> ConnectionReport {
        let start = Date()
        do { return ConnectionReport(models: try await models(), latency: Date().timeIntervalSince(start), suggested: nil, error: nil) } catch {
            let e = (error as? LocalAIError) ?? .serverError((error as? OnlineAIError)?.message ?? error.localizedDescription)
            return ConnectionReport(models: [], latency: Date().timeIntervalSince(start), suggested: nil, error: e)
        }
    }
    /// The person chooses: these cost money.
    public func suggestedModel(in models: [LocalModelInfo]) -> LocalModelInfo? { nil }
    public func makeProvider(model: String?) async -> (any OwlHintProvider)? { nil }
}
