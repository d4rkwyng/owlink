import Foundation
import Testing
@testable import CedricAI

/// What LM Studio and Ollama say about a model's context window: parsing
/// (fixtures), the probe (the in-process stub server; no real server) and
/// the cache behind `ServerChatEngine.contextBudget`.
@Suite struct ServerContextParseTests {
    func data(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }

    @Test func lmStudioLoadedModelReportsItsLoadedContext() {
        let body = data(["data": [
            ["id": "other", "state": "loaded", "loaded_context_length": 32_768, "max_context_length": 32_768],
            ["id": "qwen3-4b", "type": "llm", "state": "loaded", "loaded_context_length": 4_096, "max_context_length": 262_144],
        ]])
        #expect(ServerContextReport.lmStudio(body, model: "qwen3-4b") == ServerContextReport(tokens: 4_096, source: .loaded))
        #expect(ServerContextReport.lmStudio(body, model: "other") == ServerContextReport(tokens: 32_768, source: .loaded))
    }

    @Test func lmStudioUnloadedModelGetsTheDefaultLoadCappedByItsMaximum() {
        let body = data(["data": [
            ["id": "big", "state": "not-loaded", "max_context_length": 131_072],
            ["id": "tiny", "state": "not-loaded", "max_context_length": 2_048],
            ["id": "bare", "state": "not-loaded"],
        ]])
        #expect(ServerContextReport.lmStudio(body, model: "big") == ServerContextReport(tokens: 4_096, source: .serverDefault))
        #expect(ServerContextReport.lmStudio(body, model: "tiny") == ServerContextReport(tokens: 2_048, source: .serverDefault))
        #expect(ServerContextReport.lmStudio(body, model: "bare") == ServerContextReport(tokens: 4_096, source: .serverDefault))
    }

    @Test func lmStudioWithoutTheModelOrNotJSONSaysNothing() {
        #expect(ServerContextReport.lmStudio(data(["data": [["id": "x"]]]), model: "y") == nil)
        #expect(ServerContextReport.lmStudio(Data("<html>".utf8), model: "y") == nil)
        #expect(ServerContextReport.lmStudio(data(["object": "list"]), model: "y") == nil)
        // A loaded model with a nonsense length falls back to the default load.
        let odd = data(["data": [["id": "m", "state": "loaded", "loaded_context_length": 0]]])
        #expect(ServerContextReport.lmStudio(odd, model: "m") == ServerContextReport(tokens: 4_096, source: .serverDefault))
    }

    @Test func ollamaPSFindsTheLoadedModelByNameOrLatestTag() {
        let body = data(["models": [
            ["name": "llama3.2:latest", "model": "llama3.2:latest", "context_length": 8_192],
            ["name": "qwen3:4b", "model": "qwen3:4b", "size_vram": 5_000_000_000, "context_length": 16_384],
        ]])
        #expect(ServerContextReport.ollamaLoaded(body, model: "qwen3:4b") == 16_384)
        #expect(ServerContextReport.ollamaLoaded(body, model: "llama3.2") == 8_192)
        #expect(ServerContextReport.ollamaLoaded(body, model: "qwen3:8b") == nil)
        #expect(ServerContextReport.ollamaLoaded(data(["models": [["name": "qwen3:4b"]]]), model: "qwen3:4b") == nil,
                "an older Ollama without context_length")
    }

    @Test func ollamaShowReadsNumCtxAndTheModelMaximum() throws {
        let show = data([
            "parameters": "stop                           \"<|im_end|>\"\nnum_ctx                        12288\ntemperature 0.6",
            "model_info": ["general.architecture": "qwen3", "qwen3.context_length": 40_960, "qwen3.block_count": 36],
            "details": ["family": "qwen3"],
        ])
        let parsed = try #require(ServerContextReport.ollamaShow(show))
        #expect(parsed.configured == 12_288)
        #expect(parsed.maximum == 40_960)
        #expect(ServerContextReport.ollama(loaded: nil, show: parsed) == ServerContextReport(tokens: 12_288, source: .configured))
        #expect(ServerContextReport.ollama(loaded: 8_192, show: parsed) == ServerContextReport(tokens: 8_192, source: .loaded))
    }

    /// A server reporting an absurd window (up to Int.max): parsed as the
    /// largest window, and its budget is the cap, without trapping.
    @Test func aHugeReportedWindowIsClampedAndBudgetsToTheCap() throws {
        let big = Int.max, maxWindow = ContextWindow.maximumWindowTokens
        let lm = data(["data": [["id": "m", "state": "loaded", "loaded_context_length": big, "max_context_length": big]]])
        let report = try #require(ServerContextReport.lmStudio(lm, model: "m"))
        #expect(report == ServerContextReport(tokens: maxWindow, source: .loaded))
        #expect(ContextWindow.serverBudget(contextTokens: report.tokens) == 32_000)
        let ps = data(["models": [["name": "m:latest", "model": "m:latest", "context_length": big]]])
        #expect(ServerContextReport.ollamaLoaded(ps, model: "m") == maxWindow)
        let show = try #require(ServerContextReport.ollamaShow(data([
            "parameters": "num_ctx \(big)", "model_info": ["general.architecture": "x", "x.context_length": big]])))
        #expect(show.configured == maxWindow && show.maximum == maxWindow)
        let configured = try #require(ServerContextReport.ollama(loaded: nil, show: show))
        #expect(ContextWindow.serverBudget(contextTokens: configured.tokens) == 32_000)
        // A report built directly with Int.max (not through the parser) is safe too.
        #expect(ContextWindow.serverBudget(contextTokens: ServerContextReport(tokens: big, source: .loaded).tokens) == 32_000)
    }

    @Test func ollamaWithoutNumCtxUsesItsDefaultLoad() throws {
        let plain = try #require(ServerContextReport.ollamaShow(data(["model_info": ["llama.context_length": 131_072]])))
        #expect(ServerContextReport.ollama(loaded: nil, show: plain) == ServerContextReport(tokens: 4_096, source: .serverDefault))
        let small = try #require(ServerContextReport.ollamaShow(data(["model_info": ["gemma.context_length": 2_048],
                                                                      "parameters": "num_ctx 8192"])))
        #expect(ServerContextReport.ollama(loaded: nil, show: small) == ServerContextReport(tokens: 2_048, source: .configured),
                "num_ctx above the model's maximum is capped")
        #expect(ServerContextReport.ollamaShow(data(["error": "model not found"])) == nil)
        #expect(ServerContextReport.ollama(loaded: nil, show: nil) == nil)
    }

    @Test func modelMaximumPrefersTheArchitectureKeyElseTheSmallestPlausible() {
        let info: [String: Any] = ["general.architecture": "qwen3", "clip.context_length": 2_048,
                                   "qwen3.context_length": 40_960, "zeta.context_length": 8_192]
        #expect(ServerContextReport.modelMaximum(info) == 40_960, "the architecture's own key, whatever the order")
        #expect(ServerContextReport.modelMaximum(["b.context_length": 32_768, "a.context_length": 8_192]) == 8_192,
                "no architecture: the smallest")
        #expect(ServerContextReport.modelMaximum(["general.architecture": "llama", "llama.context_length": 0,
                                                  "x.context_length": 16_384, "y.context_length": 1]) == 16_384,
                "an implausible key is skipped, not fatal")
        #expect(ServerContextReport.modelMaximum(["general.architecture": "llama", "llama.block_count": 32]) == nil)
        // Every order of the same keys gives the same answer.
        let keys = ["a.context_length", "b.context_length", "c.context_length"]
        let values = [65_536, 4_096, 131_072]
        for _ in 0..<20 {
            let shuffled = Dictionary(uniqueKeysWithValues: zip(keys.shuffled(), values.shuffled()))
            #expect(ServerContextReport.modelMaximum(shuffled) == 4_096)
        }
        let show = data(["model_info": info, "parameters": "num_ctx 65536"])
        #expect(ServerContextReport.ollamaShow(show)?.maximum == 40_960)
    }
}

/// The requests and answers, not the deadline: a client deadline that
/// never passes on its own (`withoutRealDeadline`), except for the one
/// whose point is the deadline (0.2 s against an hour's stall).
@Suite(.timely, .timeLimit(.minutes(1))) struct ServerContextProbeTests {
    @Test func lmStudioServerIsAskedOnItsNativeList() async {
        let server = StubServer()
        server.json("/api/v0/models", ["data": [["id": "qwen3-4b", "state": "loaded", "loaded_context_length": 8_192]]])
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session).withoutRealDeadline()
        #expect(await client.contextReport(model: "qwen3-4b", kind: .lmStudio) == ServerContextReport(tokens: 8_192, source: .loaded))
        #expect(!server.recorded.contains { $0.path.hasPrefix("/api/ps") || $0.path.hasPrefix("/api/show") })
    }

    @Test func ollamaServerIsAskedPSThenShow() async throws {
        let server = StubServer()
        server.json("/api/ps", ["models": []])
        server.json("/api/show", ["parameters": "num_ctx 6144", "model_info": ["qwen3.context_length": 40_960]])
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session).withoutRealDeadline()
        #expect(await client.contextReport(model: "qwen3:4b", kind: .ollama) == ServerContextReport(tokens: 6_144, source: .configured))
        let show = try #require(server.recorded.first { $0.path == "/api/show" }?.body)
        let sent = try #require(try JSONSerialization.jsonObject(with: show) as? [String: String])
        #expect(sent["model"] == "qwen3:4b")
        #expect(!server.recorded.contains { $0.path == "/api/v0/models" }, "Ollama isn't asked LM Studio's list")
    }

    @Test func customServerTriesLMStudioThenOllama() async {
        let server = StubServer()
        server.json("/api/ps", ["models": [["model": "m:latest", "context_length": 32_768]]])
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session).withoutRealDeadline()
        #expect(await client.contextReport(model: "m", kind: .custom) == ServerContextReport(tokens: 32_768, source: .loaded))
    }

    /// mlx-serve and vLLM say it in `/v1/models`; mlx-serve also answers Ollama's `/api/show`, without a context.
    @Test func customServerThatListsItsContextIsBelieved() async {
        for (entry, tokens) in [(["id": "m", "context_length": 673_792, "max_model_len": 673_792] as [String: Any], 673_792),
                                (["id": "m", "max_model_len": 16_384], 16_384),
                                (["id": "m", "context_length": 40_960, "max_model_len": 8_192], 8_192)] {
            let server = StubServer()
            server.json("/v1/models", ["data": [["id": "other", "context_length": 2_048], entry]])
            server.json("/api/ps", ["models": []])
            server.json("/api/show", ["details": ["format": "safetensors"]])
            let client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session).withoutRealDeadline()
            #expect(await client.contextReport(model: "m", kind: .custom) == ServerContextReport(tokens: tokens, source: .configured))
        }
        // A list without a context (Ollama's) says nothing: Ollama's own answers count.
        let server = StubServer()
        server.json("/v1/models", ["data": [["id": "m"]]])
        server.json("/api/ps", ["models": [["model": "m:latest", "context_length": 32_768]]])
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session).withoutRealDeadline()
        #expect(await client.contextReport(model: "m", kind: .custom) == ServerContextReport(tokens: 32_768, source: .loaded))
    }

    @Test func aServerThatSaysNothingOrFailsGivesNil() async {
        let server = StubServer()   // every path 404
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session).withoutRealDeadline()
        #expect(await client.contextReport(model: "m", kind: .custom) == nil)
        #expect(await client.contextReport(model: "m", kind: .lmStudio) == nil)
        let slow = StubServer()
        slow.json("/api/v0/models", ["data": [["id": "m", "state": "loaded", "loaded_context_length": 8_192]]], delay: 3_600)
        let quick = LocalModelClient(baseURL: slow.baseURL, timeout: 0.2, session: slow.session)
        #expect(await quick.contextReport(model: "m", kind: .lmStudio) == nil, "past the deadline")
        let public_ = LocalModelClient(baseURL: URL(string: "http://example.com/v1")!, timeout: 1, session: server.session).withoutRealDeadline()
        #expect(await public_.contextReport(model: "m", kind: .lmStudio) == nil, "not a local server: never asked")
    }
}

@Suite(.timely, .timeLimit(.minutes(1))) struct ServerContextProbeResultTests {
    @Test func failedRequestsAndMissingModelsAreDistinct() async {
        let server = StubServer()
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        for status in [500, 503, 408, 429] {
            server.json("/api/v0/models", ["data": []], status: status)
            #expect(await client.contextProbe(model: "m", kind: .lmStudio) == .error)
            #expect(await client.contextReport(model: "m", kind: .lmStudio) == nil)
        }
        server.json("/api/v0/models", ["data": []], status: 302)
        #expect(await client.contextProbe(model: "m", kind: .lmStudio) == .error)
        #expect(await client.contextProbe(model: "m", kind: .custom) == .error, "later 404s cannot clear a redirect failure")
        for status in [401, 403] {
            server.json("/api/v0/models", ["data": []], status: status)
            #expect(await client.contextProbe(model: "m", kind: .lmStudio) == .absent)
        }
        server.json("/api/v0/models", ["data": [["id": "other"]]])
        #expect(await client.contextProbe(model: "m", kind: .lmStudio) == .absent)
        #expect(await client.contextReport(model: "m", kind: .lmStudio) == nil)
    }

    @Test func aReportWinsOverAnEarlierFailure() async {
        let server = StubServer()
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        server.json("/api/v0/models", ["data": []], status: 500)
        #expect(await client.contextProbe(model: "m", kind: .custom) == .error, "later 404s cannot clear a failure")
        server.json("/api/ps", ["models": [["model": "m", "context_length": 8_192]]])
        let result = await client.contextProbe(model: "m", kind: .custom)
        #expect(result == .report(ServerContextReport(tokens: 8_192, source: .loaded)))
        #expect(server.recorded.map { $0.path } == ["/api/v0/models", "/v1/models", "/api/ps", "/api/show", "/api/v0/models", "/v1/models", "/api/ps"])
    }

    /// A 2xx answer that is not the endpoint's document (a captive portal's
    /// HTML, an empty body, other JSON) is an error, never "the model isn't there".
    @Test func anUnreadable2xxAnswerIsAnError() async {
        let bodies: [(String, Data)] = [
            ("html", Data("<html><body>Sign in</body></html>".utf8)),
            ("empty", Data()),
            ("other json", Data(#"{"hello": 1}"#.utf8)),
            ("json array", Data("[1, 2]".utf8)),
            ("wrong type", Data(#"{"data": "x", "models": 3}"#.utf8)),
        ]
        for (label, body) in bodies {
            for kind in [LocalAISettings.Backend.lmStudio, .ollama, .custom] {
                let server = StubServer()
                for path in ["/api/v0/models", "/api/ps", "/api/show"] {
                    server.route(path) { _, _ in StubServer.Response(status: 200, body: body) }
                }
                let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
                #expect(await client.contextProbe(model: "m", kind: kind) == .error, "\(label) \(kind)")
                #expect(await client.contextReport(model: "m", kind: kind) == nil)
            }
        }
        // Only the last endpoint is unreadable: later 404s cannot clear it.
        let server = StubServer()
        server.json("/api/ps", ["models": []])
        server.route("/api/show") { _, _ in StubServer.Response(status: 200, body: Data("<html>".utf8)) }
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        #expect(await client.contextProbe(model: "m", kind: .ollama) == .error)
    }

    /// Each endpoint is validated on its own: an unreadable /api/ps must not
    /// pass just because /api/show also fails, and a list of non-objects or
    /// an error document with a "details" string is not a context document.
    @Test func eachEndpointIsCheckedOnItsOwnAndByShape() async {
        let bad: [(String, Data)] = [
            ("html", Data("<html>".utf8)),
            ("non-object list", Data(#"{"data": [1, 2], "models": [1, 2]}"#.utf8)),
            ("null entries", Data(#"{"data": [null], "models": [null]}"#.utf8)),
        ]
        for (label, body) in bad {
            for kind in [LocalAISettings.Backend.ollama, .custom] {
                let server = StubServer()   // /api/show and the others 404
                server.route("/api/ps") { _, _ in StubServer.Response(status: 200, body: body) }
                let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
                #expect(await client.contextProbe(model: "m", kind: kind) == .error, "ps \(label) \(kind)")
            }
            let lm = StubServer()
            lm.route("/api/v0/models") { _, _ in StubServer.Response(status: 200, body: body) }
            let client = LocalModelClient(baseURL: lm.baseURL, session: lm.session).withoutRealDeadline()
            #expect(await client.contextProbe(model: "m", kind: .lmStudio) == .error, "list \(label)")
        }
        for shown in [#"{"details": "authentication required"}"#, #"{"parameters": {"x": 1}}"#, #"{"model_info": null}"#, #"{"error": "x"}"#] {
            let server = StubServer()
            server.json("/api/ps", ["models": []])
            server.route("/api/show") { _, _ in StubServer.Response(status: 200, body: Data(shown.utf8)) }
            let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
            #expect(await client.contextProbe(model: "m", kind: .ollama) == .error, "show \(shown)")
        }
    }

    @Test func aReadableAnswerWithoutTheModelIsStillAbsent() async {
        let server = StubServer()
        server.json("/api/v0/models", ["data": []])
        server.json("/api/ps", ["models": []])
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        #expect(await client.contextProbe(model: "m", kind: .lmStudio) == .absent)
        #expect(await client.contextProbe(model: "m", kind: .custom) == .absent)
        let empty = StubServer()
        empty.json("/api/ps", ["models": []])
        empty.json("/api/show", ["details": [String: String]()])
        let ollama = LocalModelClient(baseURL: empty.baseURL, session: empty.session).withoutRealDeadline()
        #expect(await ollama.contextProbe(model: "m", kind: .ollama) == .report(ServerContextReport(tokens: 4_096, source: .serverDefault)))
    }

    @Test func anUnreadableAnswerIsLoggedOncePerServerAndNeverSendsMore() async {
        let server = StubServer()
        server.route("/api/v0/models") { _, _ in StubServer.Response(status: 200, body: Data("<html>".utf8)) }
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        _ = await client.contextProbe(model: "m", kind: .lmStudio)
        #expect(!LocalModelClient.noteUnreadableAnswer(from: server.baseURL), "the probe already logged this server")
        _ = await client.contextProbe(model: "m", kind: .lmStudio)
        #expect(!LocalModelClient.noteUnreadableAnswer(from: server.baseURL))
        #expect(server.recorded.map { $0.path } == ["/api/v0/models", "/api/v0/models"], "no extra request")
        let other = StubServer()
        #expect(LocalModelClient.noteUnreadableAnswer(from: other.baseURL), "a new server logs its first")
        #expect(!LocalModelClient.noteUnreadableAnswer(from: other.baseURL))
    }

    @Test func aDeadlineIsAnError() async {
        let server = StubServer()
        server.json("/api/v0/models", ["data": [["id": "m"]]], delay: 3_600)
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 0.2, session: server.session)
        #expect(await client.contextProbe(model: "m", kind: .lmStudio) == .error)
    }

    @Test func transportAndLocalCheckFailuresAreErrors() async {
        let server = StubServer()
        // The stub protocol rejects ports without a registered server.
        let url = URL(string: "http://localhost:9999/v1")!
        let client = LocalModelClient(baseURL: url, session: server.session).withoutRealDeadline()
        #expect(await client.contextProbe(model: "m", kind: .ollama) == .error)
        var unresolved = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        unresolved.resolver = { _ in [] }
        #expect(await unresolved.contextProbe(model: "m", kind: .lmStudio) == .error)
        #expect(server.recorded.isEmpty)
    }

    @Test func eachBackendSendsOnlyItsOriginalRequestsOn404() async throws {
        let cases: [(LocalAISettings.Backend, [String])] = [
            (.lmStudio, ["/api/v0/models"]),
            (.ollama, ["/api/ps", "/api/show"]),
            (.custom, ["/api/v0/models", "/v1/models", "/api/ps", "/api/show"]),
        ]
        for (kind, paths) in cases {
            let server = StubServer()
            let requests = Locked<[URLRequest]>([])
            for path in paths {
                server.route(path) { request, _ in
                    requests.mutate { $0.append(request) }
                    return StubServer.Response(status: 404, body: Data())
                }
            }
            let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
            #expect(await client.contextProbe(model: "m", kind: kind) == .absent)
            let recorded = server.recorded
            #expect(recorded.map { $0.path } == paths)
            let received = requests.mutate { $0 }
            #expect(received.count == paths.count)
            for (request, sent) in zip(received, recorded) {
                #expect(request.url?.absoluteString == "http://127.0.0.1:\(server.port)\(sent.path)")
                #expect(request.value(forHTTPHeaderField: "Host") == "localhost:\(server.port)")
                if sent.path == "/api/show" {
                    #expect(request.httpMethod == "POST")
                    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                    let data = try #require(sent.body)
                    let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
                    #expect(fields == ["model": "m", "name": "m"])
                } else {
                    #expect(request.httpMethod == "GET")
                    #expect(sent.body == nil)
                }
            }
        }
    }
}

// `.timely`: under a busy ios-test simulator these cache tests sat behind
// other suites and hit the 1-minute suite limit without finishing (run
// 46566398574). The 5-minute limit is the CI-runner budget for scheduling;
// the wait itself is driven by FakeClock where a real sleep used to be.
@Suite(.timely, .timeLimit(.minutes(5))) struct ServerContextCacheTests {
    final class Fake: @unchecked Sendable {
        let lock = NSLock()
        var time: TimeInterval = 1_000
        var calls = 0
        private var answer: ServerContextProbeResult = .report(ServerContextReport(tokens: 4_096, source: .loaded))
        var now: TimeInterval { lock.withLock { time } }
        func probe() -> ServerContextProbeResult { lock.withLock { answer } }
        func called() { lock.withLock { calls += 1 } }
        func advance(_ s: TimeInterval) { lock.withLock { time += s } }
        var count: Int { lock.withLock { calls } }
        func set(_ r: ServerContextReport?) {
            lock.withLock { answer = r.map(ServerContextProbeResult.report) ?? .absent }
        }
        func fail() { lock.withLock { answer = .error } }
    }

    let client = LocalModelClient(baseURL: URL(string: "http://localhost:1234/v1")!)

    /// A probe that answers only once opened: no real time decides who
    /// ends first.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let now: Bool = lock.withLock { if open { return true }; waiting.append(c); return false }
                if now { c.resume() }
            }
        }
        func release() {
            let all: [CheckedContinuation<Void, Never>] = lock.withLock { open = true; defer { waiting = [] }; return waiting }
            all.forEach { $0.resume() }
        }
    }

    /// `refresh` waits an hour unless told otherwise, so only the probe
    /// (instant, or held by `gate`) decides what it returns. Optional
    /// `waitClock` drives the refresh deadline without wall-clock sleep.
    func cache(_ fake: Fake, gate: Gate? = nil, waitClock: FakeClock? = nil) -> ServerContextCache {
        let wait = waitClock
        return ServerContextCache(
            now: { fake.now },
            defaultWait: 3_600,
            waitNow: { wait?.now ?? ProcessInfo.processInfo.systemUptime },
            waitSleep: { seconds in
                if let wait { try? await wait.sleep(seconds: seconds) }
                else if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            },
            probe: { _, _, _ in
                fake.called()
                await gate?.wait()
                return fake.probe()
            })
    }

    @Test func engineBudgetFollowsTheServersContext() async {
        let fake = Fake()
        let contexts = cache(fake)
        let engine = ServerChatEngine(client: client, model: "m", kind: .lmStudio, contexts: contexts)
        #expect(engine.contextBudget == 32_000 || engine.contextBudget == 4_608, "nothing known yet, or the probe was quick")
        await engine.discoverContext()
        #expect(engine.contextBudget == 4_608)
        fake.set(nil)
        fake.advance(301)
        await engine.discoverContext()
        #expect(engine.contextBudget == 32_000, "the server stopped saying: the cap again")
    }

    @Test func aFailedProbeKeepsTheLastKnownWindow() async {
        let fake = Fake()
        let contexts = cache(fake)
        let engine = ServerChatEngine(client: client, model: "m", kind: .lmStudio, contexts: contexts)
        let known = ServerContextReport(tokens: 4_096, source: .loaded)
        await engine.discoverContext()
        #expect(engine.contextBudget == 4_608)
        fake.fail()
        fake.advance(301)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
        #expect(contexts.current(client: client, model: "m", kind: .lmStudio) == known)
        #expect(engine.contextBudget == 4_608)
        #expect(fake.count == 2)
        fake.advance(29)
        await engine.discoverContext()
        #expect(fake.count == 2)
        fake.advance(1)
        await engine.discoverContext()
        #expect(fake.count == 3)
        #expect(engine.contextBudget == 4_608)
    }

    @Test func aWindowKeptThroughErrorsIsCappedAfter24Hours() async {
        for (tokens, limit) in [(32_768, ServerContextReport.defaultLoadTokens), (2_048, 2_048)] {
            let fake = Fake()
            let contexts = cache(fake)
            let known = ServerContextReport(tokens: tokens, source: .loaded)
            let capped = ServerContextReport(tokens: limit, source: .serverDefault)
            fake.set(known)
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
            fake.fail()
            fake.advance(301)
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
            fake.advance(86_399 - 301)
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
            fake.advance(1)
            #expect(contexts.current(client: client, model: "m", kind: .lmStudio) == known)
            fake.advance(1)
            #expect(contexts.current(client: client, model: "m", kind: .lmStudio) == capped)
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == capped)
            #expect(fake.count == 3, "the window aged out between retries")
            fake.advance(30)
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == capped)
            #expect(fake.count == 4)
        }
    }

    @Test func anUnreadableAnswerKeepsTheKnownWindowNotTheCap() async {
        let bodies: [(String, Data)] = [
            ("html", Data("<html><body>Sign in</body></html>".utf8)),
            ("empty", Data()),
            ("other json", Data(#"{"hello": 1}"#.utf8)),
        ]
        for (label, body) in bodies {
            let server = StubServer()
            server.json("/api/v0/models", ["data": [["id": "m", "state": "loaded", "loaded_context_length": 8_192]]])
            let real = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
            let fake = Fake()
            let contexts = ServerContextCache(now: { fake.now }, defaultWait: 3_600)
            let known = ServerContextReport(tokens: 8_192, source: .loaded)
            #expect(await contexts.refresh(client: real, model: "m", kind: .lmStudio) == known, "\(label)")
            server.route("/api/v0/models") { _, _ in StubServer.Response(status: 200, body: body) }
            fake.advance(301)
            #expect(await contexts.refresh(client: real, model: "m", kind: .lmStudio) == known, "\(label): kept, not the cap")
            #expect(ServerChatEngine(client: real, model: "m", kind: .lmStudio, contexts: contexts).contextBudget
                    == ContextWindow.serverBudget(contextTokens: 8_192), "\(label)")
            // A real "not listed" answer still clears it.
            server.json("/api/v0/models", ["data": []])
            fake.advance(31)
            #expect(await contexts.refresh(client: real, model: "m", kind: .lmStudio) == nil, "\(label)")
        }
    }

    /// The default probe asks with the client it is given (its resolver, its
    /// deadline, its request timeout), not a fresh one: a fresh client put a
    /// real 3 s wall-clock deadline and the system resolver back into tests
    /// built on `withoutRealDeadline` (CI run 49534443363: a stalled runner
    /// made `anUnreadableAnswerKeepsTheKnownWindowNotTheCap` fail). The
    /// resolver here names a public address, so the name check refuses it
    /// and the probe is an error; a fresh client would resolve `localhost`
    /// itself and report 8192.
    @Test func theDefaultProbeHonoursTheClientItIsGiven() async {
        let server = StubServer()
        server.json("/api/v0/models", ["data": [["id": "m", "state": "loaded", "loaded_context_length": 8_192]]])
        var client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        client.resolver = { _ in ["8.8.8.8"] }
        let contexts = ServerContextCache(now: { 1_000 }, defaultWait: 3_600)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == nil)
    }

    /// B must not quietly lengthen the probe: a client as the app makes it
    /// (no overrides, the usual 20 s) is asked with exactly probeTimeout.
    @Test func theDefaultProbeUsesExactlyTheProbeTimeout() {
        let app = LocalModelClient(baseURL: URL(string: "http://localhost:1234/v1")!, timeout: 20)
        let probe = ServerContextCache.probeClient(from: app)
        #expect(probe.timeout == ServerContextCache.probeTimeout)
        #expect(ServerContextCache.probeTimeout == 3)
        #expect(probe.baseURL == app.baseURL)
        #expect(probe.requestTimeout == nil, "an app client's own request timeout (the deadline) is unchanged")
    }

    @Test func theDefaultClockIsTheWallClockSoSleepCounts() {
        let wall = ServerContextCache.wallClock()
        #expect(abs(wall - Date().timeIntervalSince1970) < 5)
        #expect(wall > 1_000_000_000, "seconds since 1970, not systemUptime (which stops during sleep)")
    }

    @Test func aCacheMadeWithoutAClockUsesTheWallClock() {
        let contexts = ServerContextCache(probe: { _, _, _ in .absent })
        #expect(abs(contexts.now() - Date().timeIntervalSince1970) < 5, "the initializer's default, not systemUptime")
    }

    @Test func theAgeLimitIsCountedOnTheInjectedClock() async {
        // Over 24 h expired; exactly 24 h stays; a clock set back is expired.
        for (jump, expired) in [(86_401.0, true), (86_400.0, false), (86_399.0, false), (-1.0, true), (-100_000.0, true)] {
            let fake = Fake()
            let contexts = cache(fake)
            let known = ServerContextReport(tokens: 32_768, source: .loaded)
            let capped = ServerContextReport(tokens: ServerContextReport.defaultLoadTokens, source: .serverDefault)
            fake.set(known)
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
            fake.fail()
            fake.advance(301)
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
            fake.advance(jump - 301)
            #expect(contexts.current(client: client, model: "m", kind: .lmStudio) == (expired ? capped : known), "age \(jump)")
        }
    }

    @Test func anEntryFromTheFutureIsStaleAndAsksAgain() async {
        let fake = Fake()
        let contexts = cache(fake)
        let known = ServerContextReport(tokens: 4_096, source: .loaded)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
        #expect(fake.count == 1)
        fake.advance(-3_600)   // the clock was set back an hour
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == known)
        #expect(fake.count == 2, "not fresh for another hour")
    }

    @Test func anAbsentAnswerStillFallsBackToTheCap() async {
        let fake = Fake()
        let contexts = cache(fake)
        let engine = ServerChatEngine(client: client, model: "m", kind: .lmStudio, contexts: contexts)
        await engine.discoverContext()
        fake.fail()
        fake.advance(301)
        await engine.discoverContext()
        #expect(engine.contextBudget == 4_608)
        fake.set(nil)
        fake.advance(30)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == nil)
        #expect(engine.contextBudget == 32_000)
        fake.fail()
        fake.advance(30)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == nil)
        #expect(engine.contextBudget == 32_000, "a later failure cannot restore a cleared report")
    }

    @Test func aSuccessAfterErrorsResetsTheKnownWindow() async {
        let fake = Fake()
        let contexts = cache(fake)
        _ = await contexts.refresh(client: client, model: "m", kind: .lmStudio)
        fake.fail()
        fake.advance(86_401)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio)?.source == .serverDefault)
        let replacement = ServerContextReport(tokens: 8_192, source: .loaded)
        fake.set(replacement)
        fake.advance(30)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == replacement)
        fake.fail()
        fake.advance(299)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == replacement)
        #expect(fake.count == 3, "a success restores the loaded lifetime")
        fake.advance(2)
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio) == replacement)
        #expect(fake.count == 4, "the new window has its own age")
    }

    @Test func aLoadedReportIsKeptFiveMinutesAGuessThirtySeconds() async {
        let fake = Fake()
        let contexts = cache(fake)
        _ = await contexts.refresh(client: client, model: "m", kind: .lmStudio)
        #expect(fake.count == 1)
        fake.advance(299)
        _ = await contexts.refresh(client: client, model: "m", kind: .lmStudio)
        #expect(contexts.current(client: client, model: "m", kind: .lmStudio)?.tokens == 4_096)
        #expect(fake.count == 1, "fresh: not asked again")
        fake.set(ServerContextReport(tokens: 4_096, source: .serverDefault))
        fake.advance(2)
        _ = await contexts.refresh(client: client, model: "m", kind: .lmStudio)
        #expect(fake.count == 2)
        fake.advance(29)
        _ = await contexts.refresh(client: client, model: "m", kind: .lmStudio)
        #expect(fake.count == 2)
        fake.advance(2)
        _ = await contexts.refresh(client: client, model: "m", kind: .lmStudio)
        #expect(fake.count == 3, "a guess is checked again after 30 s")
        _ = await contexts.refresh(client: client, model: "other", kind: .lmStudio)
        #expect(fake.count == 4, "per model")
    }

    @Test func aSlowProbeDoesNotHoldTheEngineAndIsAskedOnce() async {
        let fake = Fake()
        let gate = Gate()
        let waitClock = FakeClock()
        let contexts = cache(fake, gate: gate, waitClock: waitClock)
        // The probe can't answer until the gate opens: advance the wait
        // clock so the short budget ends first (no wall-clock 0.01 s).
        let first = Task { await contexts.refresh(client: client, model: "m", kind: .ollama, wait: 0.01) }
        #expect(await eventually { waitClock.pendingSleepers >= 1 })
        waitClock.advance(0.01)
        #expect(await first.value == nil, "the wait ends first")
        #expect(contexts.current(client: client, model: "m", kind: .ollama) == nil)
        // A second wait joins the same probe (still held), then the probe answers.
        let second = Task { await contexts.refresh(client: client, model: "m", kind: .ollama, wait: 3_600) }
        gate.release()
        #expect(await second.value?.tokens == 4_096)
        #expect(fake.count == 1, "one probe in flight, shared")
        #expect(contexts.current(client: client, model: "m", kind: .ollama)?.tokens == 4_096)
    }

    /// The clock stands still, so the first answer stays fresh: however
    /// many callers race (one ending as the next looks), the server is
    /// asked once per model. Checking the entry and starting the probe in
    /// separate holds of the lock asked again when the probe ended between.
    @Test func callersRacingAProbeThatEndsAskItOnce() async {
        for round in 0..<2_000 {
            let fake = Fake()
            let contexts = cache(fake)
            let client = self.client
            await withTaskGroup(of: Void.self) { group in
                for i in 0..<8 {
                    group.addTask {
                        if i.isMultiple(of: 2) {
                            _ = await contexts.refresh(client: client, model: "m", kind: .lmStudio)
                        } else {
                            _ = contexts.current(client: client, model: "m", kind: .lmStudio)
                        }
                    }
                }
            }
            #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio)?.tokens == 4_096)
            #expect(fake.count == 1, "round \(round): asked once")
            if fake.count != 1 { return }
        }
    }

    /// The wait counts from the call, not from the end of the lookup: a
    /// caller held up inside the lookup (here the clock read that checks
    /// freshness advances the wait clock past the whole wait) has no
    /// budget left, so even an instant answer is late. Counted from the
    /// lookup's end, it would get a fresh full wait and take the answer.
    @Test func aCallerHeldUpInTheLookupGetsNoFreshWait() async {
        let fake = Fake()
        let waitClock = FakeClock()
        let stall = Locked<TimeInterval>(0)
        let contexts = ServerContextCache(
            now: {
                let s = stall.mutate { v in defer { v = 0 }; return v }
                // Advance the wait clock (no Thread.sleep): the lookup
                // spends the caller's budget the same way a wall stall did.
                if s > 0 { waitClock.advance(s); fake.advance(s) }
                return fake.now
            },
            defaultWait: 3_600,
            waitNow: { waitClock.now },
            waitSleep: { try? await waitClock.sleep(seconds: $0) },
            probe: { _, _, _ in fake.called(); return fake.probe() })
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio)?.tokens == 4_096)
        fake.advance(301)
        // The next freshness clock read is the stale check in the lookup:
        // it advances the wait clock 1 s against a 0.5 s wait, so the
        // deadline has passed before the probe starts.
        stall.mutate { $0 = 1 }
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio, wait: 0.5) == nil, "the wait was spent in the lookup")
        // The late answer is still stored for the next read.
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio)?.tokens == 4_096)
        #expect(fake.count == 2)
    }

    @Test func anAnswerAfterTheDeadlineIsLateEvenWhenItArrivesFirst() async {
        let fake = Fake()
        let contexts = cache(fake)
        // wait 0: the deadline has passed before the probe can answer, so
        // the instant answer is late, whichever task the pool runs first.
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio, wait: 0) == nil)
        // It is still stored: the next read has it, without a second probe.
        #expect(await contexts.refresh(client: client, model: "m", kind: .lmStudio)?.tokens == 4_096)
        #expect(fake.count == 1)
    }
}
