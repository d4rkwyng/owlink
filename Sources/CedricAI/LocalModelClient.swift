import Foundation
import CedricCore

/// One model as the server lists it, enriched where the backend says more.
public struct LocalModelInfo: Sendable, Equatable {
    public var id: String
    /// Bytes on disk, when the backend reports it (Ollama `/api/tags`).
    public var sizeBytes: Int64?
    /// Parameter count in billions: from the backend if it says, else parsed
    /// from the id ("qwen2.5-coder-1.5b-instruct" → 1.5).
    public var parametersB: Double?
    public var quantization: String?
    /// LM Studio `type`: "llm", "vlm", "embeddings".
    public var type: String?
    /// LM Studio `state`: "loaded" / "not-loaded"; "loaded" too when mlx-serve or Ollama has it in memory.
    public var state: String?
    public var isLoaded: Bool { state == "loaded" }

    public init(id: String, sizeBytes: Int64? = nil, parametersB: Double? = nil,
                quantization: String? = nil, type: String? = nil, state: String? = nil) {
        self.id = id
        self.sizeBytes = sizeBytes
        self.parametersB = parametersB ?? ModelPicker.parameterCount(fromID: id)
        self.quantization = quantization
        self.type = type
        self.state = state
    }

    /// "1.5B · 4bit · 0.9 GB" — whatever is known.
    public var sizeLabel: String {
        var bits: [String] = []
        if let p = parametersB { bits.append(p < 10 ? String(format: "%.1fB", p) : String(format: "%.0fB", p)) }
        if let q = quantization { bits.append(q) }
        if let s = sizeBytes { bits.append(String(format: "%.1f GB", Double(s) / 1_000_000_000)) }
        return bits.joined(separator: " · ")
    }

    public var isEmbedding: Bool {
        type == "embeddings" || id.lowercased().contains("embed")
    }
}

public enum LocalAIError: Error, Sendable, Equatable {
    case endpointNotLocal(String)
    case http(Int)
    /// The server redirected to an address the text isn't sent on to; `insecure`: the same server, from https to http.
    case redirectRefused(insecure: Bool)
    case badResponse
    case timedOut
    case cancelled
    case transport(String)
    /// A streamed answer ended without its finish marker (astra-ai-mediums F1): what arrived is a part, never an answer.
    case cutOff
    /// The stream said it stopped at the server's token limit (`finish_reason: "length"`): a part of an answer.
    case cutAtLimit
    /// The server reported an error in the stream or in a 200 body; the text is `OpenAIStreamAccumulator.safeMessage`d.
    case serverError(String)
    /// A tool call whose arguments are not valid JSON: it is not run (an empty object would run it with no arguments).
    case badToolCall
}

public struct ChatMessage: Sendable, Equatable, Encodable {
    public var role: String
    public var content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

public struct ChatResult: Sendable, Equatable {
    public var content: String
    public var promptTokens: Int?
    public var completionTokens: Int?
    public var latency: TimeInterval
}

public struct ConnectionReport: Sendable {
    public var models: [LocalModelInfo]
    public var latency: TimeInterval
    public var suggested: LocalModelInfo?
    public var error: LocalAIError?
}

/// A minimal OpenAI-compatible client (chat completions + model list) for
/// LM Studio and Ollama. URLSession only. Refuses non-local endpoints.
public struct LocalModelClient: Sendable {
    public let baseURL: URL
    let session: URLSession
    private(set) var timeout: TimeInterval
    /// This client (its session, resolver, deadline and request-timeout
    /// seams, stream limits) with only the overall deadline changed.
    func with(timeout: TimeInterval) -> LocalModelClient {
        var copy = self
        copy.timeout = timeout
        return copy
    }
    /// Name lookup for `checkLocal`; tests put a slow one in.
    var resolver: @Sendable (String) async -> [String] = { await LocalEndpointPolicy.resolve($0) }

    /// Whether nothing listens at one of this device's own addresses (`checkLocal`); tests put their own in.
    var refusesConnection: @Sendable (_ address: String, _ port: Int) -> Bool = LocalEndpointPolicy.refusesConnection

    /// Streams only: after the first byte of the answer, the longest wait
    /// for the next one.
    public var streamIdleLimit: TimeInterval = 30
    /// Streams only: a safety cap on one whole answer.
    public var streamCap: TimeInterval = 15 * 60
    /// Streams only: the clock the first-byte, idle and cap deadlines are
    /// measured on (monotonic seconds). Tests put a virtual one in, so a
    /// stalled CI runner can't make a dribble look like a stall.
    var streamClock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Streams only, tests only (nil in the app): told after each touch of
    /// the watch has been stored, with the time stored and the bytes read
    /// so far, so a virtual-time stub moves on only once the client has
    /// both read a chunk and reset its idle deadline on it.
    var streamTouched: (@Sendable (_ at: TimeInterval, _ bytesRead: Int) -> Void)? = nil
    /// `withDeadline`'s wait for `timeout` seconds. Tests whose point isn't
    /// the deadline put in one that never ends on its own, so a stalled CI
    /// runner can't make an answer in time look late.
    var deadlineSleep: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000))
    }
    /// What every request gives URLSession as its own timeout (the wait
    /// between packets); nil: each request's usual one (`timeout`, or 2 s
    /// for `enrich`'s best-effort lookups). Tests that take the overall
    /// deadline off the wall clock take this one off too.
    var requestTimeout: TimeInterval? = nil

    public init(baseURL: URL, timeout: TimeInterval = 20, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.timeout = timeout
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral   // no cookies, no cache on disk
            cfg.timeoutIntervalForRequest = timeout
            // A streamed answer may run long; every request has its own
            // deadline (`withDeadline`, or the stream's watch) inside this.
            cfg.timeoutIntervalForResource = max(timeout, 15 * 60)
            cfg.connectionProxyDictionary = [:]           // never route through a proxy
            cfg.waitsForConnectivity = false
            self.session = URLSession(configuration: cfg)
        }
    }

    /// The server root without the trailing `/v1`, for backend-native
    /// endpoints (LM Studio `/api/v0/models`, Ollama `/api/tags`).
    var serverRoot: URL {
        baseURL.lastPathComponent == "v1" ? baseURL.deletingLastPathComponent() : baseURL
    }

    /// The name must pass the policy and, unless it is an address, every
    /// address it resolves to must be private (a `.local`, bare or
    /// `.ts.net` name can resolve to a public host). Returns the address
    /// the request must then go to (`Pin`): the connection uses the checked
    /// address itself, not a second lookup that a DNS server could answer
    /// differently (rebinding).
    @discardableResult
    func checkLocal() async throws -> Pin {
        guard LocalEndpointPolicy.isAllowed(baseURL) else {
            throw LocalAIError.endpointNotLocal(baseURL.host ?? baseURL.absoluteString)
        }
        guard let host = baseURL.host else { throw LocalAIError.endpointNotLocal(baseURL.absoluteString) }
        // getaddrinfo can't be cancelled: when the deadline passes, the
        // lookup is left to finish on its own and its answer is dropped.
        let resolver = self.resolver
        let addrs = try await Self.abandoningOnCancel { await resolver(host) }
        guard !addrs.isEmpty, addrs.allSatisfy(LocalEndpointPolicy.isPrivateAddress) else {
            throw LocalAIError.endpointNotLocal(host)
        }
        // `localhost` is 127.0.0.1 and ::1. A server may listen on ::1 only, and the pin takes one address.
        if baseURL.scheme?.lowercased() == "http", LocalEndpointPolicy.isLoopbackName(host),
           let six = addrs.first(where: { $0.contains(":") }), let four = addrs.first(where: { !$0.contains(":") }) {
            let port = baseURL.port ?? 80, refuses = refusesConnection
            if refuses(four, port), !refuses(six, port) { return Pin(host: host, addresses: [six]) }
        }
        return Pin(host: host, addresses: addrs)
    }

    /// Where a request goes once `checkLocal` has passed: for a plain-http
    /// server named by a host name, the checked address, with the name
    /// kept in the `Host` header (so Ollama's and LM Studio's host checks
    /// and virtual hosts still see it). An address in the URL stays as it
    /// is, and so does https: URLSession sends the URL's host as the TLS
    /// server name (SNI) and has no way to connect to one address while
    /// naming another, and LAN servers behind Caddy or `tailscale serve`
    /// pick their certificate by that name. For https the certificate,
    /// which must match the name, and the peer check after the request
    /// (`RedirectGuard.checkPeers`) stand in for the pin.
    struct Pin: Sendable, Equatable {
        /// The address to connect to; nil: the URL is left alone. An IPv6
        /// link-local one carries its zone ("fe80::1%en0").
        let address: String?

        init(host: String, addresses: [String]) {
            let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            if LocalEndpointPolicy.isAddress(bare) {
                address = nil
            } else {
                // IPv4 first, then IPv6; a link-local IPv6 one only with
                // the zone (interface) the lookup gave, which it needs.
                let usable = addresses.filter { LocalEndpointPolicy.isAddress($0) }
                address = usable.first { !$0.contains(":") }
                    ?? usable.first { $0.contains(":") && !LocalEndpointPolicy.isLinkLocalV6($0) }
                    ?? usable.first { LocalEndpointPolicy.isLinkLocalV6($0) && $0.contains("%") }
            }
        }

        static func isAddress(_ s: String) -> Bool { LocalEndpointPolicy.isAddress(s) }

        /// The address as a URL host: IPv6 bracketed, a zone as "%25"
        /// (RFC 6874), so "fe80::1%en0" → "[fe80::1%25en0]".
        static func urlHost(_ address: String) -> String? {
            guard let (addr, zone) = LocalEndpointPolicy.splitZone(address) else { return nil }
            guard addr.contains(":") else { return zone == nil ? addr : nil }
            return "[" + addr + (zone.map { "%25" + $0 } ?? "") + "]"
        }

        func apply(_ request: URLRequest) -> URLRequest {
            guard let address, let url = request.url, url.scheme?.lowercased() == "http", let host = url.host,
                  let urlHost = Self.urlHost(address),
                  var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return request }
            c.percentEncodedHost = urlHost
            guard let pinned = c.url else { return request }
            var r = request
            r.url = pinned
            r.setValue(url.port.map { "\(host):\($0)" } ?? host, forHTTPHeaderField: "Host")
            return r
        }
    }

    /// Runs `work` under one overall deadline of `timeout` seconds: the name
    /// check, the request and reading the whole body. URLRequest's
    /// `timeoutInterval` only limits the wait between packets and doesn't
    /// cover the lookup; this does. At the deadline the work is cancelled
    /// (which cancels its URLSession task) and `.timedOut` is thrown.
    func withDeadline<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let seconds = timeout, sleep = deadlineSleep
        do {
            return try await withThrowingTaskGroup(of: T?.self) { group in
                group.addTask { try await work() }
                group.addTask {
                    try await sleep(seconds)
                    return nil
                }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let value = first else { throw LocalAIError.timedOut }
                return value
            }
        } catch is CancellationError {
            throw LocalAIError.cancelled
        }
    }

    /// Awaits `op`, but returns (throwing CancellationError) as soon as the
    /// calling task is cancelled, without waiting for `op` to finish.
    static func abandoningOnCancel<T: Sendable>(_ op: @escaping @Sendable () async -> T) async throws -> T {
        let state = Locked<(c: CheckedContinuation<T, Error>?, done: Bool)>((nil, false))
        @Sendable func finish(_ r: Result<T, Error>) {
            let c: CheckedContinuation<T, Error>? = state.mutate { s in
                guard !s.done, let c = s.c else { return nil }
                s.done = true
                return c
            }
            c?.resume(with: r)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
                state.mutate { $0.c = c }
                if Task.isCancelled { finish(.failure(CancellationError())); return }
                Task.detached { finish(.success(await op())) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    /// The most a response may be (a chat reply or a model list is far less).
    public static let maxResponseBytes = 2 * 1024 * 1024

    /// Redirects only to the same host (and only one the policy allows), so
    /// a "local" server can't forward the document text anywhere else; and
    /// where the request's connections actually went, from URLSession's
    /// metrics, for `checkPeers`.
    final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        /// The connections' peer addresses, once URLSession has reported them.
        private let peers = Locked<[String]?>(nil)
        private let refused = Locked<LocalAIError?>(nil)
        /// The request's own gates: the session asks this delegate outside the request's task.
        private let gate = SendGate.current, sameQuiet = SendGate.sameQuiet

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let from = task.originalRequest?.url, let to = request.url,
                  LocalEndpointPolicy.allowsRedirect(from: from, to: to) else {
                let from = task.originalRequest?.url, to = request.url
                let insecure = from?.scheme?.lowercased() == "https" && to?.scheme?.lowercased() == "http"
                    && from?.host?.lowercased() == to?.host?.lowercased()
                refused.mutate { $0 = .redirectRefused(insecure: insecure) }
                return nil
            }
            // Followed, a 307 or 308 sends the text once more: Quiet, or Cedric turned off, since the first time counts.
            guard gate?.ask() ?? true, sameQuiet?.ask() ?? true else {
                refused.mutate { $0 = .cancelled }
                return nil
            }
            return request
        }

        /// The redirect that was not followed, if any.
        var refusal: LocalAIError? { refused.mutate { $0 } }
        /// The error for an answer outside 200–299: the redirect that was refused, or the status.
        func failure(status: Int) -> LocalAIError { refusal ?? .http(status) }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            record(metrics.transactionMetrics.compactMap(\.remoteAddress))
        }

        func record(_ addresses: [String]) { peers.mutate { $0 = addresses } }

        /// What URLSession reported (nil: nothing yet).
        var connectedAddresses: [String]? { peers.mutate { $0 } }

        /// After the response: every address the request connected to must
        /// be private, else `.endpointNotLocal`. This catches what the name
        /// check before the request can't for https (not pinned, so the
        /// connection does its own lookup): a DNS answer that changed to a
        /// public address in between. The request has been sent by then;
        /// the answer is dropped and the error shown. URLSession reports the
        /// addresses with the last bytes or a moment later: waits up to
        /// `wait` seconds for them, and passes when it hasn't (no
        /// connection was made, or a test's stub protocol).
        /// The wait is measured on `clock`, not counted in polls: a poll
        /// that oversleeps (a busy machine) doesn't stretch it.
        func checkPeers(wait: TimeInterval = 1, clock: any OwlClock = SystemClock()) async throws {
            let deadline = clock.now + wait
            var seen = peers.mutate { $0 }
            while seen == nil, clock.now < deadline, !Task.isCancelled {
                try? await clock.sleep(seconds: min(0.01, max(0, deadline - clock.now)))
                seen = peers.mutate { $0 }
            }
            if let bad = seen?.first(where: { !LocalEndpointPolicy.isPrivateAddress($0) }) {
                throw LocalAIError.endpointNotLocal(bad)
            }
        }
    }

    /// GET or POST with the redirect guard and the size cap.
    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let guardian = RedirectGuard()
        let (bytes, response) = try await session.bytes(for: request, delegate: guardian)
        if response.expectedContentLength > Int64(Self.maxResponseBytes) {
            bytes.task.cancel()
            throw LocalAIError.transport("response too large")
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            bytes.task.cancel()
            if let refusal = guardian.refusal { throw refusal }
            return (Data(), response)
        }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > Self.maxResponseBytes {
                bytes.task.cancel()
                throw LocalAIError.transport("response too large")
            }
        }
        try await guardian.checkPeers()
        return (data, response)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        var request = request
        request.timeoutInterval = requestTimeout ?? timeout
        do {
            let (data, response) = try await fetch(request)
            guard let http = response as? HTTPURLResponse else { throw LocalAIError.badResponse }
            guard (200..<300).contains(http.statusCode) else { throw LocalAIError.http(http.statusCode) }
            return data
        } catch let e as LocalAIError {
            throw e
        } catch is CancellationError {
            throw LocalAIError.cancelled
        } catch let e as URLError {
            switch e.code {
            case .cancelled: throw LocalAIError.cancelled
            case .timedOut: throw LocalAIError.timedOut
            default: throw LocalAIError.transport(e.localizedDescription)
            }
        }
    }

    // MARK: Discovery

    public func listModels() async throws -> [LocalModelInfo] {
        try await withDeadline {
            let pin = try await checkLocal()
            let data = try await send(pin.apply(URLRequest(url: baseURL.appendingPathComponent("models"))))
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["data"] as? [[String: Any]] else { throw LocalAIError.badResponse }
            var models = list.compactMap { entry in
                (entry["id"] as? String).map { LocalModelInfo(id: $0, state: Self.inMemory(entry) ? "loaded" : nil) }
            }
            await enrich(&models, pin: pin)
            return models
        }
    }

    /// mlx-serve says in `/v1/models` which models are in memory, and what each can do.
    private static func inMemory(_ entry: [String: Any]) -> Bool {
        entry["loaded"] as? Bool == true && (entry["capabilities"] as? [String])?.contains("chat") != false
    }

    /// Best effort, short timeout: LM Studio's native list adds type,
    /// quantization and load state; Ollama's adds bytes and parameter size,
    /// and its `/api/ps` what is in memory.
    private func enrich(_ models: inout [LocalModelInfo], pin: Pin) async {
        var quick = pin.apply(URLRequest(url: serverRoot.appendingPathComponent("api/v0/models")))
        quick.timeoutInterval = requestTimeout ?? 2
        if let data = try? await fetch(quick).0,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = obj["data"] as? [[String: Any]] {
            for entry in list {
                guard let id = entry["id"] as? String, let i = models.firstIndex(where: { $0.id == id }) else { continue }
                models[i].type = entry["type"] as? String
                models[i].quantization = entry["quantization"] as? String
                models[i].state = entry["state"] as? String
            }
            return
        }
        var tags = pin.apply(URLRequest(url: serverRoot.appendingPathComponent("api/tags")))
        tags.timeoutInterval = requestTimeout ?? 2
        if let data = try? await fetch(tags).0,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = obj["models"] as? [[String: Any]] {
            for entry in list {
                guard let id = (entry["model"] as? String) ?? (entry["name"] as? String),
                      let i = models.firstIndex(where: { $0.id == id }) else { continue }
                if let size = entry["size"] as? NSNumber { models[i].sizeBytes = size.int64Value }
                if let details = entry["details"] as? [String: Any] {
                    if let q = details["quantization_level"] as? String { models[i].quantization = q }
                    if let p = details["parameter_size"] as? String,
                       let v = Double(p.trimmingCharacters(in: CharacterSet(charactersIn: "Bb "))) {
                        models[i].parametersB = v
                    }
                }
            }
            guard !models.contains(where: \.isLoaded) else { return }
            var ps = pin.apply(URLRequest(url: serverRoot.appendingPathComponent("api/ps")))
            ps.timeoutInterval = requestTimeout ?? 2
            guard let data = try? await fetch(ps).0,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["models"] as? [[String: Any]] else { return }
            for entry in list {
                // An embedding model is of a BERT family, whatever its name.
                guard let id = (entry["model"] as? String) ?? (entry["name"] as? String),
                      let i = models.firstIndex(where: { $0.id == id || $0.id + ":latest" == id }),
                      ((entry["details"] as? [String: Any])?["family"] as? String)?.contains("bert") != true else { continue }
                models[i].state = "loaded"
            }
        }
    }

    /// "Test connection": the model list, the round-trip latency and the
    /// model the picker would choose.
    public func testConnection(clock: any OwlClock = SystemClock()) async -> ConnectionReport {
        let start = clock.now
        do {
            let models = try await listModels()
            return ConnectionReport(models: models, latency: clock.now - start,
                                    suggested: ModelPicker.pick(models), error: nil)
        } catch {
            return ConnectionReport(models: [], latency: clock.now - start, suggested: nil,
                                    error: (error as? LocalAIError) ?? .transport("\(error)"))
        }
    }

    // MARK: Chat

    /// One non-streaming chat completion. `jsonSchema`, when given, is sent
    /// as `response_format` (LM Studio and Ollama both honour json_schema);
    /// a 400 from a server that doesn't is retried once without it, unless
    /// `SendGate` (an automatic request's gate) now says no; then the 400 is thrown.
    public func chat(model: String, messages: [ChatMessage], maxTokens: Int,
                     temperature: Double = 0, jsonSchema: [String: Any]? = nil,
                     clock: any OwlClock = SystemClock()) async throws -> ChatResult {
        // Text the secret rule flags goes out as a placeholder, the same one in both bodies; what comes back has them put back.
        let secrets = SecretMask.Session()
        // What to send, and what to send after a 400: without the thinking switch, then without the schema.
        let off = Self.thinkingOff(model)
        var tries: [(extra: [String: Any], schema: [String: Any]?)] = [(off, jsonSchema)]
        if !off.isEmpty { tries.append(([:], jsonSchema)) }
        if jsonSchema != nil { tries.append(([:], nil)) }
        let requests = try tries.map {
            try chatRequest(model: model, messages: messages, maxTokens: maxTokens, temperature: temperature,
                            jsonSchema: $0.schema, extra: $0.extra, secrets: secrets)
        }
        var result = try await withDeadline {
            let pin = try await checkLocal()
            // The name lookup is a wait: asked again right before the POST, as before a retry: the gate says yes now and
            // no Quiet began since the request started (one that began and ended meanwhile may have had text deleted).
            guard SendGate.mayPost(to: baseURL) else { throw LocalAIError.cancelled }
            let start = clock.now
            for request in requests.dropLast() {
                do {
                    return try await chatOnce(pin.apply(request), start: start, clock: clock)
                } catch LocalAIError.http(400) where SendGate.mayPost(to: baseURL) {
                    // Asked again: Quiet, Never or automatic-off may have begun since the last POST, and Quiet may have begun and ended.
                }
            }
            return try await chatOnce(pin.apply(requests.last!), start: start, clock: clock)
        }
        result.content = secrets.restore(result.content)
        return result
    }

    /// Asks a Qwen model from 3 on not to think first: thinking counts against the answer's few hundred tokens, and could
    /// leave none for the answer. `/no_think` in the prompt only works on Qwen3. mlx-serve, vLLM and llama.cpp read
    /// `chat_template_kwargs`; Ollama reads `reasoning_effort`. A server that knows neither ignores them or answers 400.
    static func thinkingOff(_ model: String) -> [String: Any] {
        guard model.range(of: #"qwen-?([3-9]|[1-9][0-9])"#, options: [.regularExpression, .caseInsensitive]) != nil else { return [:] }
        return ["chat_template_kwargs": ["enable_thinking": false], "reasoning_effort": "none"]
    }

    private func chatRequest(model: String, messages: [ChatMessage], maxTokens: Int,
                             temperature: Double, jsonSchema: [String: Any]?, extra: [String: Any] = [:],
                             secrets: SecretMask.Session) throws -> URLRequest {
        var body: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": secrets.mask($0.content)] },
            "max_tokens": maxTokens,
            "temperature": temperature,
            "stream": false,
        ]
        body.merge(extra) { mine, _ in mine }
        if let jsonSchema {
            body["response_format"] = [
                "type": "json_schema",
                "json_schema": ["name": "owl_hints", "strict": true, "schema": jsonSchema],
            ]
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func chatOnce(_ request: URLRequest, start: TimeInterval, clock: any OwlClock) async throws -> ChatResult {
        let data = try await send(request)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { throw LocalAIError.badResponse }
        let usage = obj["usage"] as? [String: Any]
        return ChatResult(content: content,
                          promptTokens: (usage?["prompt_tokens"] as? NSNumber)?.intValue,
                          completionTokens: (usage?["completion_tokens"] as? NSNumber)?.intValue,
                          latency: clock.now - start)
    }
}

/// Chooses a small Qwen model automatically; never a large one, so a
/// default setup can't make LM Studio JIT-load a 35B model.
public enum ModelPicker {
    /// Billions of parameters from an id such as "qwen2.5-coder-1.5b-instruct",
    /// "qwen3:1.7b" or "Qwen3-4B-MLX-4bit". Ignores MoE active counts ("a3b")
    /// and quant suffixes ("4bit").
    public static func parameterCount(fromID id: String) -> Double? {
        let s = id.lowercased()
        let pattern = #"(?:^|[-_/:@\s])(\d+(?:\.\d+)?)b(?=$|[-_/:@.\s])"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return Double(s[r])
    }

    /// The automatic choice never goes above `maxAutoParametersB`, so a
    /// default setup can't make LM Studio JIT-load a big model:
    ///
    /// 1. a Qwen coder/instruct model of 2.5–4B (coder first, closest to 3B):
    ///    1.5B gives noticeably weaker hints;
    /// 2. else a Qwen of 1–2B (coder first, closest to 1.5B);
    /// 3. else a Qwen of 0.5–1B;
    /// 4. else nil: the user picks.
    public static func pickSmallQwen(_ models: [LocalModelInfo]) -> LocalModelInfo? {
        let candidates = models.filter {
            let id = $0.id.lowercased()
            return !$0.isEmbedding && id.contains("qwen")
                && (id.contains("coder") || id.contains("instruct") || id.contains("qwen3"))
        }
        let tiers: [(ClosedRange<Double>, Double)] = [(2.5...maxAutoParametersB, 3), (1...2, 1.5), (0.5...0.99, 0.5)]
        for (range, target) in tiers {
            let tier = candidates.filter { $0.parametersB.map(range.contains) ?? false }
            if let best = tier.min(by: { rank($0, target: target) < rank($1, target: target) }) { return best }
        }
        return nil
    }

    /// The automatic choice on a server: a model it already has in memory, whatever its size (a small Qwen first, then
    /// any Qwen, then the first listed), since naming another makes the server load it and maybe drop the one in use.
    /// Nothing loaded, or a server that doesn't say: `pickSmallQwen`.
    public static func pick(_ models: [LocalModelInfo]) -> LocalModelInfo? {
        let loaded = models.filter { $0.isLoaded && !$0.isEmbedding }
        return pickSmallQwen(loaded) ?? loaded.first { $0.id.lowercased().contains("qwen") } ?? loaded.first ?? pickSmallQwen(models)
    }

    /// The largest model the automatic choice will take.
    public static let maxAutoParametersB = 4.0

    /// ≤ 2B: Settings › Cedric says "Small models give weaker hints."
    public static func isWeak(_ m: LocalModelInfo) -> Bool { (m.parametersB ?? 99) <= 2 }

    private static func rank(_ m: LocalModelInfo, target: Double) -> Double {
        let id = m.id.lowercased()
        let coderBonus = id.contains("coder") ? 0 : 10
        let instructBonus = id.contains("instruct") ? 0 : 0.01
        return Double(coderBonus) + abs((m.parametersB ?? 99) - target) + instructBonus
    }
}
