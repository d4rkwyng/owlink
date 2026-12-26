import Foundation

/// What an LM Studio or Ollama server says about a model's context window,
/// so a long prompt isn't cut off silently by a server running a small one
/// (both default to a 4096-token context). An OpenAI-compatible server
/// that says nothing keeps the 32 000-unit cap (`ContextWindow.serverBudget`).
public struct ServerContextReport: Sendable, Equatable {
    public enum Source: String, Sendable {
        /// The model is loaded with this context (LM Studio
        /// `loaded_context_length`, Ollama `/api/ps` `context_length`).
        case loaded
        /// What the server is set to give the model: Ollama's `num_ctx` (its Modelfile), or the context in `/v1/models`.
        case configured
        /// Not loaded: what the server loads it with by default (4096),
        /// never more than the model's own maximum.
        case serverDefault
    }

    public var tokens: Int
    public var source: Source

    public init(tokens: Int, source: Source) { self.tokens = tokens; self.source = source }

    /// LM Studio's and Ollama's default context for a model they load
    /// without a setting of their own.
    public static let defaultLoadTokens = 4_096

    /// Below this a number is not a context window (a parse slip): ignored.
    static let minimumTokens = 512

    /// At least `minimumTokens`; a larger number than any window
    /// (`ContextWindow.maximumWindowTokens`, up to Int.max from a server)
    /// counts as that, so nothing downstream does arithmetic on it.
    static func plausible(_ n: Int?) -> Int? {
        n.flatMap { $0 >= minimumTokens ? min($0, ContextWindow.maximumWindowTokens) : nil }
    }

    private static func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: Parsing (fixtures in tests; never throws)

    /// LM Studio `GET /api/v0/models`: the entry for `model`. Loaded:
    /// `loaded_context_length`; else the default load, capped by
    /// `max_context_length`. nil when the model isn't listed.
    public static func lmStudio(_ data: Data, model: String) -> ServerContextReport? {
        guard let list = object(data)?["data"] as? [[String: Any]],
              let entry = list.first(where: { ($0["id"] as? String) == model }) else { return nil }
        if (entry["state"] as? String) == "loaded", let n = plausible(int(entry["loaded_context_length"])) {
            return ServerContextReport(tokens: n, source: .loaded)
        }
        let maximum = plausible(int(entry["max_context_length"]))
        return ServerContextReport(tokens: min(defaultLoadTokens, maximum ?? .max), source: .serverDefault)
    }

    /// `GET /v1/models` of a server that lists each model's context there: mlx-serve (`context_length`), vLLM
    /// (`max_model_len`); the smaller when both. nil when the model isn't listed or has neither (Ollama, OpenAI).
    public static func openAIList(_ data: Data, model: String) -> ServerContextReport? {
        guard let list = object(data)?["data"] as? [[String: Any]],
              let entry = list.first(where: { ($0["id"] as? String) == model }),
              let n = ["context_length", "max_model_len"].compactMap({ plausible(int(entry[$0])) }).min() else { return nil }
        return ServerContextReport(tokens: n, source: .configured)
    }

    /// Ollama `GET /api/ps`: the loaded context of `model`, if it is loaded.
    public static func ollamaLoaded(_ data: Data, model: String) -> Int? {
        guard let list = object(data)?["models"] as? [[String: Any]] else { return nil }
        let entry = list.first { e in
            [e["model"], e["name"]].compactMap { $0 as? String }.contains { ollamaSameModel($0, model) }
        }
        return plausible(int(entry?["context_length"]))
    }

    /// Ollama `POST /api/show`: the Modelfile's `num_ctx` and the model's
    /// own maximum (`model_info["<arch>.context_length"]`). nil when the
    /// body isn't a show response.
    public static func ollamaShow(_ data: Data) -> (configured: Int?, maximum: Int?)? {
        guard let obj = object(data), obj["model_info"] != nil || obj["parameters"] != nil || obj["details"] != nil
        else { return nil }
        var configured: Int?
        for line in ((obj["parameters"] as? String) ?? "").split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count == 2, parts[0] == "num_ctx" { configured = plausible(Int(parts[1])) }
        }
        return (configured, modelMaximum(obj["model_info"] as? [String: Any] ?? [:]))
    }

    /// The model's own maximum from `model_info`: the key of its
    /// `general.architecture` (`qwen3` → `qwen3.context_length`) when that
    /// is plausible; else the smallest plausible `*.context_length` (a
    /// dictionary's order isn't stable, and the smaller cap never
    /// overflows the model). Implausible values are skipped, not fatal.
    static func modelMaximum(_ info: [String: Any]) -> Int? {
        if let arch = info["general.architecture"] as? String,
           let n = plausible(int(info[arch + ".context_length"])) { return n }
        return info.filter { $0.key.hasSuffix(".context_length") }.compactMap { plausible(int($0.value)) }.min()
    }

    /// Ollama's answer from `/api/ps` (loaded) and `/api/show`: loaded wins;
    /// else `num_ctx`; else Ollama's default load. Each capped by the
    /// model's maximum when known. nil when neither endpoint answered.
    public static func ollama(loaded: Int?, show: (configured: Int?, maximum: Int?)?) -> ServerContextReport? {
        if let loaded { return ServerContextReport(tokens: loaded, source: .loaded) }
        guard let show else { return nil }
        let cap = show.maximum ?? .max
        if let n = show.configured { return ServerContextReport(tokens: min(n, cap), source: .configured) }
        return ServerContextReport(tokens: min(defaultLoadTokens, cap), source: .serverDefault)
    }

    /// "qwen3" and "qwen3:latest" are the same Ollama model.
    static func ollamaSameModel(_ a: String, _ b: String) -> Bool {
        func full(_ s: String) -> String { s.contains(":") ? s : s + ":latest" }
        return full(a) == full(b)
    }
}

enum ServerContextProbeResult: Sendable, Equatable {
    case report(ServerContextReport), absent, error
}

extension LocalModelClient {
    /// Asks the server for `model`'s context window: LM Studio's native
    /// list, Ollama's `/api/ps` and `/api/show` (which one by `kind`; a
    /// custom server is tried as LM Studio, then by its `/v1/models`, then
    /// as Ollama: mlx-serve answers `/api/show` too, without its context). The same rules
    /// as every request (`checkLocal`, the redirect guard, the size cap),
    /// all under this client's one deadline. nil for anything else: a
    /// server that doesn't say, an error, a timeout. Never throws.
    public func contextReport(model: String, kind: LocalAISettings.Backend) async -> ServerContextReport? {
        guard case let .report(report) = await contextProbe(model: model, kind: kind) else { return nil }
        return report
    }

    private static let unreadableLogged = Locked<Set<String>>([])

    /// Logs the first unreadable 2xx answer from a server, once per server
    /// for the life of the process (host and port only, never a body or a
    /// header). True when this call logged it.
    @discardableResult
    static func noteUnreadableAnswer(from root: URL) -> Bool {
        let server = "\(root.host ?? "?"):\(root.port ?? 0)"
        guard unreadableLogged.mutate({ $0.insert(server).inserted }) else { return false }
        ContextWindow.logger.info(
            "server context: \(server, privacy: .private) answered a probe with a 2xx body that is not a context document; treating it as a failed probe (the last known window is kept unless another endpoint answers)")
        return true
    }

    func contextProbe(model: String, kind: LocalAISettings.Backend) async -> ServerContextProbeResult {
        (try? await withDeadline { () async throws -> ServerContextProbeResult in
            let pin = try await checkLocal()
            // Keep trying the same endpoints after a failure. Any report wins.
            var fallback: ServerContextProbeResult = .absent
            // `readable` says whether a 2xx body has the shape this endpoint
            // answers with. One that doesn't (a portal's HTML, an empty body,
            // other JSON) is an error like a failed request, not "the model
            // isn't there": the last known window is kept unless a later
            // endpoint answers with a report.
            func body(_ request: URLRequest, readable: ([String: Any]) -> Bool) async -> Data? {
                guard let (data, response) = try? await fetch(request),
                      let status = (response as? HTTPURLResponse)?.statusCode,
                      (200..<300).contains(status) || (400..<500).contains(status),
                      status != 408, status != 429 else {
                    fallback = .error
                    return nil
                }
                guard (200..<300).contains(status) else { return nil }
                guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      readable(object) else {
                    fallback = .error
                    Self.noteUnreadableAnswer(from: serverRoot)
                    return nil
                }
                return data
            }
            func hasList(_ key: String) -> ([String: Any]) -> Bool { { $0[key] is [[String: Any]] } }

            if kind != .ollama {
                let list = pin.apply(URLRequest(url: serverRoot.appendingPathComponent("api/v0/models")))
                if let data = await body(list, readable: hasList("data")), let r = ServerContextReport.lmStudio(data, model: model) {
                    return .report(r)
                }
                if kind == .lmStudio { return fallback }
                let models = pin.apply(URLRequest(url: baseURL.appendingPathComponent("models")))
                if let data = await body(models, readable: hasList("data")), let r = ServerContextReport.openAIList(data, model: model) {
                    return .report(r)
                }
            }
            let ps = pin.apply(URLRequest(url: serverRoot.appendingPathComponent("api/ps")))
            if let data = await body(ps, readable: hasList("models")), let loaded = ServerContextReport.ollamaLoaded(data, model: model) {
                return .report(ServerContextReport(tokens: loaded, source: .loaded))
            }
            var show = URLRequest(url: serverRoot.appendingPathComponent("api/show"))
            show.httpMethod = "POST"
            show.setValue("application/json", forHTTPHeaderField: "Content-Type")
            show.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "name": model])
            let shown = (await body(pin.apply(show)) { $0["model_info"] is [String: Any] || $0["parameters"] is String || $0["details"] is [String: Any] })
                .flatMap(ServerContextReport.ollamaShow)
            if let report = ServerContextReport.ollama(loaded: nil, show: shown) { return .report(report) }
            return fallback
        }) ?? .error
    }
}

/// The context reports, per server and model, for a while: a loaded
/// model's for 5 minutes, a guess, no answer or a failed probe for 30 s,
/// so a model loaded later with another context is seen soon. Reading is a
/// lock, never a request: `current` starts a refresh in the background
/// when the entry is stale and returns what it has.
public final class ServerContextCache: @unchecked Sendable {
    public static let shared = ServerContextCache()

    static let loadedLifetime: TimeInterval = 300
    static let guessLifetime: TimeInterval = 30
    static let maxKeptAge: TimeInterval = 24 * 3600
    /// The probe's whole deadline (name check and every request).
    public static let probeTimeout: TimeInterval = 3

    /// Seconds of wall-clock time. Freshness and the 24 h age use this and
    /// not `systemUptime`, which stops while the Mac sleeps (a Mac asleep
    /// for two days would still hold the full window). A clock set back
    /// gives a negative age, which counts as expired.
    public static let wallClock: @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }

    private struct Entry {
        let known: (report: ServerContextReport, knownAt: TimeInterval)?
        let at: TimeInterval
        var failed = false

        var lifetime: TimeInterval {
            !failed && known?.report.source == .loaded ? ServerContextCache.loadedLifetime : ServerContextCache.guessLifetime
        }

        // The age limit can pass between retries, even while the entry is fresh.
        func report(at time: TimeInterval) -> ServerContextReport? {
            guard let known else { return nil }
            let age = time - known.knownAt
            guard failed, age > ServerContextCache.maxKeptAge || age < 0 else { return known.report }
            return ServerContextReport(tokens: min(ServerContextReport.defaultLoadTokens, known.report.tokens),
                                       source: .serverDefault)
        }
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var running: [String: Task<ServerContextReport?, Never>] = [:]
    let now: @Sendable () -> TimeInterval
    private let probe: @Sendable (LocalModelClient, String, LocalAISettings.Backend) async -> ServerContextProbeResult
    /// How long `refresh` waits when not told (tests: long, so only the
    /// probe decides).
    private let defaultWait: TimeInterval
    /// Monotonic clock for `refresh`'s wait only (not entry freshness:
    /// that uses `now`, which tests often freeze). Defaults match
    /// ContinuousClock; tests put a FakeClock in so a slow probe's wait
    /// and a stalled lookup don't depend on wall-clock speed.
    private let waitNow: @Sendable () -> TimeInterval
    private let waitSleep: @Sendable (TimeInterval) async -> Void

    init(now: @escaping @Sendable () -> TimeInterval = ServerContextCache.wallClock,
         defaultWait: TimeInterval = probeTimeout,
         waitNow: (@Sendable () -> TimeInterval)? = nil,
         waitSleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
             // Continuous, as before the seam: the wait keeps counting while
             // the Mac sleeps, so a probe waiting across a sleep times out on
             // wake instead of waiting out its whole budget again.
             guard seconds > 0 else { return }
             try? await Task.sleep(for: .seconds(seconds), clock: .continuous)
         },
         probe: @escaping @Sendable (LocalModelClient, String, LocalAISettings.Backend) async -> ServerContextProbeResult = {
             client, model, kind in
             await ServerContextCache.probeClient(from: client).contextProbe(model: model, kind: kind)
         }) {
        self.now = now; self.probe = probe; self.defaultWait = defaultWait
        if let waitNow {
            self.waitNow = waitNow
        } else {
            // ContinuousClock from a fixed origin: it counts during sleep.
            // (Entry freshness and the 24 h age use `now`, the wall clock.)
            let origin = ContinuousClock.now
            self.waitNow = {
                let d = origin.duration(to: .now).components
                return Double(d.seconds) + Double(d.attoseconds) * 1e-18
            }
        }
        self.waitSleep = waitSleep
    }

    /// The client the default probe asks with: the one it was given, with only
    /// the overall deadline set to `probeTimeout`. Not a fresh client: that
    /// would drop the given one's resolver, deadline and request-timeout
    /// seams (tests built on `withoutRealDeadline` got a real 3 s deadline
    /// back, CI run 49534443363). A client without overrides is unchanged.
    static func probeClient(from client: LocalModelClient) -> LocalModelClient {
        client.with(timeout: probeTimeout)
    }

    static func key(_ client: LocalModelClient, _ model: String, _ kind: LocalAISettings.Backend) -> String {
        "\(kind.rawValue) \(client.baseURL.absoluteString) \(model)"
    }

    /// Returns the cached window or nil if nothing is known yet or the
    /// server doesn't say. Refreshes in the background when stale.
    /// After a failed probe, returns the last known window if it is at
    /// most 24 hours old. For older windows, the cache generates a
    /// `.serverDefault` report using the smaller of the default load and
    /// the last known window. The server did not send this report.
    public func current(client: LocalModelClient, model: String, kind: LocalAISettings.Backend) -> ServerContextReport? {
        lookup(Self.key(client, model, kind), client, model, kind).report
    }

    /// Waits up to `wait` seconds (default `probeTimeout`) for a fresh
    /// report. A failed probe uses the same fallback as `current`.
    /// If the wait expires first, returns nil and the probe finishes
    /// in the background.
    public func refresh(client: LocalModelClient, model: String, kind: LocalAISettings.Backend,
                        wait: TimeInterval? = nil) async -> ServerContextReport? {
        // The deadline counts from this call (taken before the lookup), not
        // from when the lookup ends or the timer task first runs, so neither
        // a busy pool nor a caller descheduled after the lookup can stretch
        // the wait. `waitNow` / `waitSleep` are the injectable seam for that
        // monotonic wait (freshness still uses `now`).
        let start = waitNow()
        let found = lookup(Self.key(client, model, kind), client, model, kind)
        guard let task = found.probe else { return found.report }
        let budget = max(0, wait ?? defaultWait)
        let deadline = start + budget
        // Whichever ends first: the probe, or the wait (nil; the probe
        // goes on and stores its answer for the next read). Not a task
        // group: leaving one waits for every child, the probe included.
        let pending = Locked<CheckedContinuation<ServerContextReport?, Never>?>(nil)
        @Sendable func finish(_ r: ServerContextReport?) {
            pending.mutate { c in defer { c = nil }; return c }?.resume(returning: r)
        }
        let sleep = waitSleep
        let clockNow = waitNow
        return await withCheckedContinuation { (c: CheckedContinuation<ServerContextReport?, Never>) in
            pending.mutate { $0 = c }
            let timer = Task {
                // Remaining budget after the lookup (time spent there counts).
                await sleep(max(0, deadline - clockNow()))
                if !Task.isCancelled { finish(nil) }
            }
            Task {
                let report = await task.value
                // An answer after the deadline is late even when the timer
                // hasn't run yet: nil, as the wait promised (it is stored).
                finish(clockNow() < deadline ? report : nil)
                timer.cancel()
            }
        }
    }

    /// The effective report and the probe to wait for when stale (the one
    /// running, or a new one), in one hold of the lock: checked apart, a
    /// probe ending between the check and the start would be asked again.
    private func lookup(_ key: String, _ client: LocalModelClient, _ model: String,
                        _ kind: LocalAISettings.Backend) -> (report: ServerContextReport?, probe: Task<ServerContextReport?, Never>?) {
        lock.withLock {
            let entry = entries[key]
            let time = now()
            let report = entry?.report(at: time)
            // An entry stamped in the future (the clock was set back) is stale.
            if let entry, time >= entry.at, time - entry.at < entry.lifetime { return (report, nil) }
            if let t = running[key] { return (report, t) }
            let probe = self.probe
            let t = Task.detached(priority: .utility) { [weak self] () -> ServerContextReport? in
                let result = await probe(client, model, kind)
                return self?.store(key, result)
            }
            running[key] = t
            return (report, t)
        }
    }

    private func store(_ key: String, _ result: ServerContextProbeResult) -> ServerContextReport? {
        let (previous, report) = lock.withLock {
            let old = entries[key]
            let time = now()
            let entry: Entry
            switch result {
            case .report(let report):
                entry = Entry(known: (report, time), at: time)
            case .absent:
                entry = Entry(known: nil, at: time)
            case .error:
                entry = Entry(known: old?.known, at: time, failed: true)
            }
            entries[key] = entry
            running[key] = nil
            return (old.flatMap { $0.report(at: $0.at) }, entry.report(at: time))
        }
        guard let report, previous != report else { return report }
        let budget = ContextWindow.serverBudget(contextTokens: report.tokens)
        let source = report.source.rawValue
        ContextWindow.logger.info(
            "server context \(report.tokens, privacy: .public) tokens (\(source, privacy: .public)): budget \(budget, privacy: .public) units")
        return report
    }
}
