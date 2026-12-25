import Foundation
import Testing
@testable import CedricAI
import CedricCore

@Suite(.userAsked) struct DiscoveryTests {
    @Test func parameterCountFromIDs() {
        #expect(ModelPicker.parameterCount(fromID: "qwen2.5-coder-1.5b-instruct") == 1.5)
        #expect(ModelPicker.parameterCount(fromID: "qwen/qwen3.6-35b-a3b") == 35)
        #expect(ModelPicker.parameterCount(fromID: "qwen3:1.7b") == 1.7)
        #expect(ModelPicker.parameterCount(fromID: "Qwen3-4B-MLX-4bit") == 4)
        #expect(ModelPicker.parameterCount(fromID: "qwen2.5-coder-1.5b-instruct-mlx") == 1.5)
        #expect(ModelPicker.parameterCount(fromID: "text-embedding-nomic-embed-text-v1.5") == nil)
    }

    /// flake-06: the stub servers' clients never ask the system resolver for
    /// `localhost` (no deadline gives up on a stalled getaddrinfo), and still
    /// ask it for any other name.
    @Test(.timeLimit(.minutes(1))) func stubClientsResolveLocalhostWithoutTheSystemResolver() async {
        let server = StubServer()
        let asked = Locked<[String]>([])
        var base = LocalModelClient(baseURL: server.baseURL, session: server.session)
        base.resolver = { host in asked.mutate { $0.append(host) }; return ["10.9.8.7"] }
        let client = base.withoutRealDeadline()
        #expect(await client.resolver("localhost") == ["127.0.0.1"])
        #expect(asked.mutate { $0 }.isEmpty)
        #expect(await client.resolver("other.local") == ["10.9.8.7"])
        #expect(asked.mutate { $0 } == ["other.local"])
    }

    @Test(.timeLimit(.minutes(1))) func discoveryPicksTheSmallCoderQwen() async throws {
        let server = StubServer()
        server.json("/v1/models", ["data": [
            ["id": "qwen/qwen3.6-35b-a3b"], ["id": "qwen/qwen3.8-27b"],
            ["id": "qwen2.5-coder-7b-instruct"], ["id": "qwen3-1.7b"],
            ["id": "qwen2.5-coder-1.5b-instruct"], ["id": "text-embedding-nomic-embed-text-v1.5"],
        ]])
        server.json("/api/v0/models", ["data": [
            ["id": "qwen2.5-coder-1.5b-instruct", "type": "llm", "quantization": "4bit", "state": "not-loaded"],
            ["id": "text-embedding-nomic-embed-text-v1.5", "type": "embeddings"],
        ]])
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let report = await client.testConnection()
        #expect(report.error == nil)
        #expect(report.models.count == 6)
        #expect(report.suggested?.id == "qwen2.5-coder-1.5b-instruct")
        #expect(report.suggested?.sizeLabel == "1.5B · 4bit")
        #expect(report.latency >= 0)
    }

    /// astra-271: the reported latency is the clock's time between the start
    /// and the end of the check, not merely non-negative (a constant 0 or a
    /// reversed subtraction would pass `>= 0`).
    @Test(.timeLimit(.minutes(1))) func testConnectionReportsTheClocksElapsedTime() async throws {
        let server = StubServer()
        server.json("/v1/models", ["data": [["id": "qwen2.5-coder-1.5b-instruct"]]])
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let ok = await client.testConnection(clock: TickingClock(step: 0.25))
        #expect(ok.error == nil)
        #expect(ok.latency == 0.25, "success: latency \(ok.latency)")

        let down = StubServer()
        down.route("/v1/models") { _, _ in StubServer.Response(status: 500, body: Data()) }
        let failing = LocalModelClient(baseURL: down.baseURL, session: down.session).withoutRealDeadline()
        let bad = await failing.testConnection(clock: TickingClock(step: 0.5))
        #expect(bad.error != nil)
        #expect(bad.latency == 0.5, "failure: latency \(bad.latency)")
    }

    @Test func prefersThreeToFourBThenOnePointFiveThenNothing() {
        let q3 = [LocalModelInfo(id: "qwen/qwen3.6-35b-a3b"), LocalModelInfo(id: "qwen3-4b"),
                  LocalModelInfo(id: "qwen3-1.7b"), LocalModelInfo(id: "qwen3-8b")]
        #expect(ModelPicker.pickSmallQwen(q3)?.id == "qwen3-4b")
        let mixed = [LocalModelInfo(id: "qwen3-4b"), LocalModelInfo(id: "qwen2.5-coder-3b-instruct"),
                     LocalModelInfo(id: "qwen2.5-coder-1.5b-instruct"), LocalModelInfo(id: "qwen2.5-coder-7b-instruct")]
        #expect(ModelPicker.pickSmallQwen(mixed)?.id == "qwen2.5-coder-3b-instruct")
        let small = [LocalModelInfo(id: "qwen2.5-coder-1.5b-instruct-mlx"), LocalModelInfo(id: "qwen2.5-coder-0.5b-instruct"),
                     LocalModelInfo(id: "qwen/qwen3.8-27b")]
        let pick = ModelPicker.pickSmallQwen(small)
        #expect(pick?.id == "qwen2.5-coder-1.5b-instruct-mlx")
        #expect(pick.map(ModelPicker.isWeak) == true)
        #expect(ModelPicker.isWeak(LocalModelInfo(id: "qwen3-4b")) == false)
        // Never a big one, whatever else is there.
        #expect(ModelPicker.pickSmallQwen([LocalModelInfo(id: "qwen2.5-coder-7b-instruct"),
                                           LocalModelInfo(id: "qwen2.5-coder-14b-instruct")]) == nil)
        let big = [LocalModelInfo(id: "qwen/qwen3.6-35b-a3b"), LocalModelInfo(id: "qwen/qwen3.8-27b"),
                   LocalModelInfo(id: "llama-3.2-1b")]
        #expect(ModelPicker.pickSmallQwen(big) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func ollamaTagsGiveSizes() async throws {
        let server = StubServer()
        server.json("/v1/models", ["data": [["id": "qwen2.5-coder:1.5b"]]])
        server.json("/api/tags", ["models": [[
            "name": "qwen2.5-coder:1.5b", "model": "qwen2.5-coder:1.5b", "size": 986_000_000,
            "details": ["parameter_size": "1.5B", "quantization_level": "Q4_K_M"],
        ]]])
        let models = try await LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline().listModels()
        #expect(models.first?.sizeBytes == 986_000_000)
        #expect(models.first?.sizeLabel == "1.5B · Q4_K_M · 1.0 GB")
    }

    @Test(.timeLimit(.minutes(2))) func providerFactoryIsOffByDefaultAndLocalOnly() async {
        #expect(LocalAISettings().enabled == false)
        #expect(await LocalAIOwl.makeProvider(settings: LocalAISettings()) == nil)
        let cloud = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "https://api.openai.com/v1"), model: "x")
        #expect(await LocalAIOwl.makeProvider(settings: cloud) == nil)

        let server = StubServer()
        server.json("/v1/models", ["data": [["id": "qwen/qwen3.6-35b-a3b"], ["id": "qwen2.5-coder-1.5b-instruct"]]])
        let on = LocalAISettings(enabled: true, backend: .custom, baseURL: server.baseURL)
        // `.withoutRealDeadline()` on the client the factory builds: with the
        // real 20 s deadline, other tests' CPU (the deep-JSON one above all)
        // made `try? await models()` come back nil after ~47 s on CI job
        // 141519716945, so no provider. The time limit bounds a hang instead.
        let p = await LocalAIOwl.makeProvider(settings: on, session: server.session,
                                              configureClient: { $0 = $0.withoutRealDeadline() })
        #expect((p as? LocalModelHintProvider)?.model == "qwen2.5-coder-1.5b-instruct")
        #expect(p?.name == "local:qwen2.5-coder-1.5b-instruct")
    }

    @Test func endpointPolicy() {
        let ok = ["http://localhost:1234/v1", "http://127.0.0.1:11434/v1", "http://studio.local:1234/v1",
                  "http://192.168.2.50:1234/v1", "http://10.0.0.5/v1", "http://172.20.1.1/v1",
                  "http://100.64.0.1:1234/v1", "http://studio:1234/v1", "http://[::1]:1234/v1",
                  "http://mac.tail0000.ts.net:1234/v1"]
        let bad = ["https://api.openai.com/v1", "http://8.8.8.8/v1", "http://172.32.0.1/v1",
                   "http://example.com:1234/v1", "ftp://localhost/v1", "http://100.128.0.1/v1"]
        for s in ok { #expect(LocalEndpointPolicy.isAllowed(URL(string: s)!), "\(s)") }
        for s in bad { #expect(!LocalEndpointPolicy.isAllowed(URL(string: s)!), "\(s)") }
    }

    @Test func redirectsStayOnTheHost() {
        let base = URL(string: "http://studio.local:1234/v1/chat/completions")!
        #expect(LocalEndpointPolicy.allowsRedirect(from: base, to: URL(string: "http://studio.local:1234/v1/other")!))
        #expect(!LocalEndpointPolicy.allowsRedirect(from: base, to: URL(string: "https://evil.example.com/collect")!))
        #expect(!LocalEndpointPolicy.allowsRedirect(from: base, to: URL(string: "http://192.168.1.9:1234/v1")!), "another LAN host too")
        #expect(!LocalEndpointPolicy.allowsRedirect(from: base, to: URL(string: "http://studio.local:9999/v1")!), "another port")
    }

    @Test func redirectNeverDowngradesHttpsToHttp() {
        let secure = URL(string: "https://10.0.0.5:1234/v1/chat/completions")!
        // The downgrade would resend the POST body in cleartext.
        let downgrade = URL(string: "http://10.0.0.5:1234/v1/chat/completions")!
        #expect(!LocalEndpointPolicy.allowsRedirect(from: secure, to: downgrade), "https to http on the same host and port")
        // Controls: same scheme stays allowed, http to https is an upgrade, another host is still refused.
        #expect(LocalEndpointPolicy.allowsRedirect(from: secure, to: URL(string: "https://10.0.0.5:1234/v1/other")!))
        #expect(LocalEndpointPolicy.allowsRedirect(from: downgrade, to: secure), "http to https is an upgrade")
        #expect(!LocalEndpointPolicy.allowsRedirect(from: secure, to: URL(string: "https://10.0.0.6:1234/v1")!), "another host")
    }

    @Test func redirectGuardRefusesAnHttpsToHttpRedirect() async {
        // The guard's decision is the whole of what the session does: nil means no new request, so no body is sent.
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URLRequest(url: URL(string: "https://10.0.0.5:1234/v1/chat/completions")!))
        let resp = HTTPURLResponse(url: URL(string: "https://10.0.0.5:1234/v1/chat/completions")!, statusCode: 307,
                                   httpVersion: nil, headerFields: nil)!
        let g = LocalModelClient.RedirectGuard()
        let down = await g.urlSession(session, task: task, willPerformHTTPRedirection: resp,
                                      newRequest: URLRequest(url: URL(string: "http://10.0.0.5:1234/v1/chat/completions")!))
        #expect(down == nil, "a 307 from https to http gets no request")
        let same = await g.urlSession(session, task: task, willPerformHTTPRedirection: resp,
                                      newRequest: URLRequest(url: URL(string: "https://10.0.0.5:1234/v1/other")!))
        #expect(same != nil)
        task.cancel()
        session.invalidateAndCancel()
    }

    @Test func privateAddresses() async {
        for a in ["127.0.0.1", "10.1.2.3", "192.168.0.1", "172.16.0.1", "172.31.255.255", "169.254.1.1", "100.64.0.1", "100.127.1.1",
                  "::1", "fd00::1", "fe80::1", "::ffff:192.168.1.1"] {
            #expect(LocalEndpointPolicy.isPrivateAddress(a), "\(a)")
        }
        for a in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "1.1.1.1", "2606:4700::1111", "::ffff:8.8.8.8", "not-an-ip"] {
            #expect(!LocalEndpointPolicy.isPrivateAddress(a), "\(a)")
        }
        #expect(await LocalEndpointPolicy.resolvesPrivately("localhost"))
        #expect(await LocalEndpointPolicy.resolvesPrivately("127.0.0.1"))
        #expect(await !LocalEndpointPolicy.resolvesPrivately("no-such-host.invalid"), "unresolvable: refused")
    }

    @Test(.timeLimit(.minutes(1))) func redirectToAnotherHostIsNotFollowed() async throws {
        let server = StubServer()
        server.json("/v1/models", ["data": [["id": "m"]]])
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        // The guard itself: a redirect elsewhere gets nil, same host goes on.
        let g = LocalModelClient.RedirectGuard()
        let task = server.session.dataTask(with: URLRequest(url: server.baseURL.appendingPathComponent("chat/completions")))
        let resp = HTTPURLResponse(url: server.baseURL, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let away = await g.urlSession(server.session, task: task, willPerformHTTPRedirection: resp,
                                      newRequest: URLRequest(url: URL(string: "https://evil.example.com/x")!))
        #expect(away == nil)
        let same = await g.urlSession(server.session, task: task, willPerformHTTPRedirection: resp,
                                      newRequest: URLRequest(url: server.baseURL.appendingPathComponent("models")))
        #expect(same != nil)
        task.cancel()
        _ = try await client.listModels()
    }

    @Test(.timeLimit(.minutes(1))) func responseSizeIsCapped() async {
        let server = StubServer()
        let big = String(repeating: "x", count: LocalModelClient.maxResponseBytes + 10)
        server.json("/v1/chat/completions", ["choices": [["message": ["content": big]]]])
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        await #expect(throws: LocalAIError.transport("response too large")) {
            _ = try await client.chat(model: "m", messages: [], maxTokens: 1)
        }
    }

    // Ask Cedric's streaming request goes through the same endpoint rules.

    @Test(.timeLimit(.minutes(1))) func chatStreamStreamsServerSentEvents() async throws {
        let server = StubServer()
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\r\n\r\n"
            + ": keep-alive\n"
            + "data: {\"choices\":[{\"delta\":{\"content\":\"lo\"},\"finish_reason\":\"stop\"}]}\n\n"
            + "data: [DONE]\n"
        server.route("/v1/chat/completions") { _, _ in StubServer.Response(body: Data(sse.utf8)) }
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let seen = Locked("")
        let acc = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 8) { t in seen.mutate { $0 += t } }
        #expect(acc.content == "Hello")
        #expect(seen.mutate { $0 } == "Hello")
    }

    @Test(.timeLimit(.minutes(1))) func chatStreamTotalIsCapped() async {
        let server = StubServer()
        // Many small events, no Content-Length: only the streamed total can catch it.
        let chunk = "data: {\"choices\":[{\"delta\":{\"content\":\"" + String(repeating: "x", count: 1000) + "\"}}]}\n\n"
        let body = Data(String(repeating: chunk, count: LocalModelClient.maxResponseBytes / chunk.utf8.count + 2).utf8)
        #expect(body.count > LocalModelClient.maxResponseBytes)
        server.route("/v1/chat/completions") { _, _ in StubServer.Response(body: body) }
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        await #expect(throws: LocalAIError.transport("response too large")) {
            _ = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 1) { _ in }
        }
    }

    @Test(.timeLimit(.minutes(1))) func chatStreamChecksTheNameResolvesPrivately() async {
        let server = StubServer()
        server.json("/v1/chat/completions", ["choices": [["message": ["content": "hi"]]]])
        // A bare name passes the name check but must still resolve to a
        // private address; this one doesn't resolve at all.
        let url = URL(string: "http://cedric-no-such-host-\(server.port):\(server.port)/v1")!
        #expect(LocalEndpointPolicy.isAllowed(url))
        let client = LocalModelClient(baseURL: url, session: server.session).withoutRealDeadline()
        await #expect(throws: LocalAIError.endpointNotLocal("cedric-no-such-host-\(server.port)")) {
            _ = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 1) { _ in }
        }
        #expect(server.recorded.isEmpty, "refused before any request")
    }

    @Test func settingsRoundTrip() throws {
        let (defaults, suite) = TestDefaults.make("cedric-ai-test-")
        defer { TestDefaults.remove(suite) }
        #expect(LocalAISettings.load(from: defaults, defaultBackend: .builtIn) == .default)
        var s = LocalAISettings(enabled: true, backend: .ollama, model: "qwen3:1.7b", minInterval: 120)
        s.save(to: defaults)
        #expect(LocalAISettings.load(from: defaults) == s)
        #expect(s.baseURL.absoluteString == "http://localhost:11434/v1")
        s.minInterval = 30
        #expect(s != LocalAISettings.load(from: defaults))
    }
}

// `.timely` (OffPool.swift): these time a client against a stub, and other
// tests' CPU work at a higher QoS made every one of them late at once on CI
// (runs 44448784564, 44449227211: 3.4-7.4 s). The upper bounds are 10 s,
// not 3: each stub stalls far longer than that (an hour, a 20 s stream,
// one-minute lookups) unless the deadline under test ends it. The two
// dribble tests run on virtual time instead (`StreamClock`, Support.swift).
// Per-test `.timeLimit` is 5 minutes (CI-runner budget): under a busy
// ios-test simulator, URLSession stub handshakes starved past 1 minute
// even with StreamClock / withoutRealDeadline (run 46566398574). There is
// no further clock seam for the stub's real scheduling waits.
@Suite(.timely, .userAsked) struct RequestTests {
    @Test(.timeLimit(.minutes(5))) func sendsOnlyCappedContextLanguageAndFileName() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion(#"{"hints":[]}"#))
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let provider = LocalModelHintProvider(client: client, model: "qwen2.5-coder-1.5b-instruct")
        let head = "// HEAD-MARKER\n"
        let big = head + String(repeating: "let value = compute(input) // é\n", count: 1_000) + "// TAIL-MARKER"
        #expect(big.utf8.count > 30_000)
        _ = try await provider.requestHints(for: context(big, file: "Big.swift"))

        let body = try #require(server.recorded.first { $0.path == "/v1/chat/completions" }?.body)
        let obj = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(obj["messages"] as? [[String: String]])
        let user = try #require(messages.last?["content"])
        #expect(user.contains("HEAD-MARKER"))
        #expect(!user.contains("TAIL-MARKER"))
        #expect(user.contains("Language: swift"))
        #expect(user.contains("File: Big.swift"))
        let code = try #require(user.components(separatedBy: "```\n").dropFirst().first)
        #expect(code.hasSuffix("\n```"))
        // The code itself (without the "12| " line numbers the prompt adds) is capped.
        let bare = code.replacingOccurrences(of: "(?m)^\\d+\\| ", with: "", options: .regularExpression)
        #expect(bare.utf8.count - 4 <= HintPrompt.maxContextBytes)
        #expect(obj["model"] as? String == "qwen2.5-coder-1.5b-instruct")
        #expect((obj["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
    }

    @Test func capIsUTF8SafeAndExact() {
        let s = String(repeating: "é", count: 5_000)       // 2 bytes each
        let c = HintPrompt.capped(s)
        #expect(c.utf8.count == 8 * 1024)
        #expect(HintPrompt.capped("short") == "short")
        let emoji = String(repeating: "🦉", count: 3_000)   // 4 bytes each
        #expect(HintPrompt.capped(emoji).utf8.count == 8 * 1024)
    }

    @Test func qwen3GetsNoThink() {
        let m = HintPrompt.messages(for: context(), text: "x", model: "qwen3-1.7b")
        #expect(m.last?.content.hasSuffix("/no_think") == true)
        let c = HintPrompt.messages(for: context(), text: "x", model: "qwen2.5-coder-1.5b-instruct")
        #expect(c.last?.content.contains("/no_think") == false)
    }

    /// Every request carries `requestTimeout` as its own URLSession timeout
    /// when it's set (the tests that take time off the wall clock rely on
    /// it): `send` and both of `enrich`'s lookups (LM Studio's list is
    /// missing here, so Ollama's tags are asked too).
    ///
    /// Few requests per test, one after another, and no short real timer:
    /// on a starved pool each request can wait seconds for a thread (with
    /// ten in one test, one run took the whole minute).
    @Test(.timeLimit(.minutes(5))) func discoveryCarriesRequestTimeout() async throws {
        let server = StubServer()
        server.json("/v1/models", ["data": [["id": "m"]]])
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 3_700, session: server.session).withoutRealDeadline()
        client.requestTimeout = 4_321.5
        let models = try await client.listModels()
        #expect(models.map(\.id) == ["m"])
        let got = server.recordedTimeouts.map { "\($0.path) \($0.timeout)" }
        #expect(got == ["/v1/models 4321.5", "/api/v0/models 4321.5", "/api/tags 4321.5"])
    }

    /// The same for a chat and a streamed chat; without `requestTimeout`
    /// they keep `timeout` (an hour, so it can't fire here either).
    @Test(.timeLimit(.minutes(5)), arguments: [4_321.5, nil] as [TimeInterval?])
    func chatCarriesRequestTimeout(_ override: TimeInterval?) async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("ok"))
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 3_700, session: server.session).withoutRealDeadline()
        client.requestTimeout = override
        let reply = try await client.chat(model: "m", messages: [], maxTokens: 1)
        let acc = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 1) { _ in }
        #expect(reply.content == "ok")
        #expect(acc.content == "ok")
        let want = override ?? 3_700
        let got = server.recordedTimeouts.map { "\($0.path) \($0.timeout)" }
        #expect(got == ["/v1/chat/completions \(want)", "/v1/chat/completions \(want)"])
    }

    @Test(.timeLimit(.minutes(1))) func retriesWithoutSchemaOn400() async throws {
        let server = StubServer()
        let count = Box(0)
        server.route("/v1/chat/completions") { _, body in
            count.mutate { $0 += 1 }
            let obj = (try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any]
            if obj?["response_format"] != nil { return .init(status: 400, body: Data()) }
            return .init(body: try! JSONSerialization.data(withJSONObject: chatCompletion("ok")))
        }
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let r = try await client.chat(model: "m", messages: [], maxTokens: 10, jsonSchema: HintPrompt.schema)
        #expect(r.content == "ok")
        #expect(count.value == 2)
        #expect(r.promptTokens == 100)
    }

    @Test func refusesNonLocalEndpointBeforeAnyRequest() async {
        let client = LocalModelClient(baseURL: URL(string: "https://api.example.com/v1")!)
        await #expect(throws: LocalAIError.endpointNotLocal("api.example.com")) {
            _ = try await client.chat(model: "m", messages: [], maxTokens: 1)
        }
    }

    @Test func clientTimesOut() async {
        let server = StubServer()
        // Stalls until the client gives up: only the deadline can end it.
        server.json("/v1/chat/completions", chatCompletion("late"), delay: 3600)
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 0.3, session: server.session)
        let start = Date()
        do {
            _ = try await client.chat(model: "m", messages: [], maxTokens: 1)
            Issue.record("expected a timeout")
        } catch {
            #expect(error as? LocalAIError == .timedOut)
        }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func chatStreamTimesOut() async {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("late"), delay: 3600)
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 0.3, session: server.session)
        let start = Date()
        await #expect(throws: LocalAIError.timedOut) {
            _ = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 1) { _ in }
        }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    static func deltas(_ n: Int) -> [Data] {
        (0..<n).map { i in Data("data: {\"choices\":[{\"delta\":{\"content\":\"w\(i) \"}}]}\n\n".utf8) }
            + [Data("data: [DONE]\n".utf8)]
    }

    /// A runner that stands still (27 s in run 51728519257) stops the client and the stub alike: the stub's wait
    /// for the client doesn't count it. Without a stall the wait still ends.
    @Test func theStubsWaitDoesNotCountAStall() async {
        let clock = StreamClock()
        var polls = 0
        let held = await clock.wait(atMost: 0.4) { _ in
            polls += 1
            if polls == 2 { usleep(900_000) }
            return polls == 5
        }
        #expect(held)
        #expect(await !clock.wait(atMost: 0.2) { _ in false })
    }

    /// A slow model: the whole answer takes far longer than `timeout`, but
    /// a chunk keeps coming well inside the idle limit, so it all arrives.
    ///
    /// On virtual time (`StreamClock`): each gap is exactly 1 s against a
    /// 2 s idle limit, and the answer takes 8.1 s against a 6 s first-byte
    /// deadline (`timeout`) — same ordering as the old 32×1 s / 30 s
    /// shape, fewer real stub handshakes so a starved ios-test simulator
    /// is less likely to burn the suite budget (run 46566398574). The stub
    /// has the client's deadline loop look at the clock at the end, so a
    /// first-byte deadline that ended the whole stream, or an idle limit
    /// that a chunk didn't reset, fails this every time. URLSession's own
    /// real-time limit between chunks is off (`requestTimeout`).
    @Test(.timeLimit(.minutes(5))) func chatStreamSlowDribbleOutlivesTheFirstByteDeadline() async throws {
        let clock = StreamClock()
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in
            StubServer.Response(body: Data(), delay: 0.05, chunks: Self.deltas(8), every: 1.0, clock: clock)
        }
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 6, session: server.session)
        client.streamIdleLimit = 2.0
        client.streamClock = clock.read
        client.streamTouched = clock.touched
        client.requestTimeout = .infinity
        let start = clock.now
        let acc = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 8) { _ in }
        #expect(clock.now - start > 8, "ran past the first-byte deadline")
        #expect(clock.touchReads >= 9, "each chunk touched the watch")
        #expect(acc.content.hasPrefix("w0 w1 ") && acc.content.hasSuffix("w7 "))
    }

    /// A plain JSON body dribbled two bytes at a time with no newline,
    /// each chunk well inside the idle limit, for far longer than it: every
    /// chunk keeps the stream alive. Virtual time: 1 s gaps against a 2 s
    /// idle limit; first-byte deadline 6 s. Chunks are larger (8 bytes) so
    /// there are fewer real stub handshakes than the old 2-byte / 30 s
    /// shape, with the same "past idle and first-byte" ordering.
    @Test(.timeLimit(.minutes(5))) func chatStreamNewlineFreeDribbleDoesNotTimeOut() async throws {
        let body = Data(#"{"choices":[{"message":{"role":"assistant","content":"slow and steady"}}]}"#.utf8)
        let chunks = stride(from: 0, to: body.count, by: 8).map { body.subdata(in: $0..<min(body.count, $0 + 8)) }
        let clock = StreamClock()
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in
            StubServer.Response(body: Data(), delay: 0.05, chunks: chunks, every: 1.0, clock: clock)
        }
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 6, session: server.session)
        client.streamIdleLimit = 2.0
        client.streamClock = clock.read
        client.streamTouched = clock.touched
        client.requestTimeout = .infinity
        let start = clock.now
        let acc = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 8) { _ in }
        #expect(chunks.count >= 9)
        #expect(clock.now - start > 8, "ran well past the idle limit and the first-byte deadline")
        #expect(clock.touchReads >= chunks.count, "each chunk touched the watch, with no newline in it")
        #expect(acc.content == "slow and steady")
    }

    /// Data started, then stopped: the idle limit ends it, with the text so
    /// far shown and `.timedOut` thrown.
    ///
    /// Virtual time (`StreamClock`): on the wall clock a CI runner stalled
    /// for 23 s made this take 23.3 s (run 45676438347). Now the text
    /// comes 4 s in, and the clock only moves on once `onText` has had
    /// both deltas: the chunk ends with the newline of the second, so by
    /// then the reader has taken (and touched on) every byte of it. Then
    /// the stall is exactly 4 s, past the 0.3 s idle limit but inside the
    /// 30 s first-byte wait, and the stub holds `[DONE]` until the deadline
    /// loop has decided at that instant: an idle limit that didn't fire
    /// finds time left, gets `[DONE]` and an answer, not `.timedOut`. No
    /// URLSession timeout of its own (`requestTimeout`).
    @Test(.timeLimit(.minutes(5))) func chatStreamStallAfterFirstByteHitsTheIdleLimit() async {
        let clock = StreamClock()
        let server = StubServer()
        // "data: {w0}\n\ndata: {w1}\n": no byte after the line that yields "w1 ".
        let text = Self.deltas(2).dropLast().reduce(Data(), +).dropLast()
        server.route("/v1/chat/completions") { _, _ in
            StubServer.Response(body: Data(), chunks: [Data(text), Data("data: [DONE]\n".utf8)],
                                every: 4, clock: clock, heard: [1: "w0 w1 "])
        }
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 30, session: server.session)
        client.streamIdleLimit = 0.3
        client.streamClock = clock.read
        client.streamTouched = clock.touched
        client.requestTimeout = .infinity
        let seen = Locked("")
        let start = clock.now
        await #expect(throws: LocalAIError.timedOut) {
            _ = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 1) { t in
                seen.mutate { $0 += t }
                clock.hear(t)
            }
        }
        let took = clock.now - start
        #expect(took == 8, "ended at the stall's virtual instant: idle limit, not the 30 s first-byte wait")
        #expect(seen.mutate { $0 } == "w0 w1 ")
    }

    /// The first byte gets `timeout`, not the (shorter) idle limit: a model
    /// reading a long prompt is not cut off.
    ///
    /// Virtual time (`StreamClock`): on the wall clock a 23 s stall of a CI
    /// runner ran past the 10 s too (run 45676438347). Now the wait is
    /// exactly 0.6 s, and the stub holds the answer until the deadline loop
    /// has found time left then (it never sends it otherwise): a 0.2 s idle
    /// limit applied to the first byte ends it with `.timedOut`. No
    /// URLSession timeout of its own (`requestTimeout`). The 0.2 s idle
    /// limit against the 0.6 s wait is what this checks.
    @Test(.timeLimit(.minutes(5))) func chatStreamFirstByteGetsTheLongerWait() async throws {
        let clock = StreamClock()
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in
            StubServer.Response(body: Data(), chunks: [Self.deltas(1).reduce(Data(), +)], every: 0.6, clock: clock)
        }
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 10, session: server.session)
        client.streamIdleLimit = 0.2
        client.streamClock = clock.read
        client.streamTouched = clock.touched
        client.requestTimeout = .infinity
        let acc = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 8) { _ in }
        #expect(acc.content == "w0 ")
    }

    /// The safety cap ends even a stream that never stalls.
    @Test func chatStreamSafetyCapEndsAnEndlessStream() async {
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in
            StubServer.Response(body: Data(), chunks: Self.deltas(400), every: 0.05)
        }
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session)
        client.streamIdleLimit = 1
        client.streamCap = 0.6
        let start = Date()
        await #expect(throws: LocalAIError.timedOut) {
            _ = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 1) { _ in }
        }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func streamWatchDeadlines() {
        let t = Locked(100.0)
        let w = StreamWatch(firstByte: 120, idle: 30, cap: 900) { t.mutate { $0 } }
        #expect(w.remaining() == 120)
        t.mutate { $0 = 150 }; w.touch()
        #expect(w.remaining() == 30)
        t.mutate { $0 = 179 }
        #expect(w.remaining() == 1)
        t.mutate { $0 = 990 }; w.touch()
        #expect(w.remaining() == 10, "the cap, 900 s after the start, comes before the idle limit")
    }

    /// A lookup that can't be cancelled (like getaddrinfo) and takes a
    /// minute: far past the 10 s bounds below, so they can be generous for
    /// a stalled runner and still tell "gave up" from "waited for it".
    /// No thread is held while it waits.
    static let slowResolver: @Sendable (String) async -> [String] = { _ in
        await withCheckedContinuation { c in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { c.resume(returning: ["127.0.0.1"]) }
        }
    }

    @Test func deadlineCoversTheNameLookup() async {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("ok"))
        var client = LocalModelClient(baseURL: server.baseURL, timeout: 0.3, session: server.session)
        client.resolver = Self.slowResolver
        let start = Date()
        await #expect(throws: LocalAIError.timedOut) {
            _ = try await client.chat(model: "m", messages: [], maxTokens: 1)
        }
        await #expect(throws: LocalAIError.timedOut) {
            _ = try await client.chatStream(model: "m", messages: [], tools: nil, maxTokens: 1) { _ in }
        }
        await #expect(throws: LocalAIError.timedOut) { _ = try await client.listModels() }
        #expect(Date().timeIntervalSince(start) < 10)
        #expect(server.recorded.isEmpty, "no request while the name is still being checked")
    }

    @Test func cancellingDuringTheLookupIsPrompt() async {
        let server = StubServer()
        var client = LocalModelClient(baseURL: server.baseURL, session: server.session)
        client.resolver = Self.slowResolver
        let task = Task { try await client.chat(model: "m", messages: [], maxTokens: 1) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let start = Date()
        task.cancel()
        let result = await task.result
        // 10 s, not 1: a CI runner stalls for seconds (release run
        // 45208720302); what this catches is waiting for the stalled work
        // (60 s, an hour) or for the 20 s default timeout.
        #expect(Date().timeIntervalSince(start) < 10)
        if case .failure(let e) = result { #expect(e as? LocalAIError == .cancelled) } else { Issue.record("not cancelled") }
    }

    // The answer comes back, not "in time" by the wall clock: the deadline
    // never passes on its own, so a busy runner can't make it late. Stub
    // delay is 0.01 s (was 0.1): still "slow but in time" vs a 5 s timeout,
    // fewer wall milliseconds under load. 5-minute limit: CI-runner budget
    // when the stub is starved (run 46566398574); withoutRealDeadline is
    // already the clock seam for the client's wait.
    @Test(.timeLimit(.minutes(5))) func slowButInTimeStillAnswers() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("ok"), delay: 0.01)
        let asked = Locked<[TimeInterval]>([])
        let client = LocalModelClient(baseURL: server.baseURL, timeout: 5, session: server.session).withoutRealDeadline(asked)
        #expect(try await client.chat(model: "m", messages: [], maxTokens: 1).content == "ok")
        #expect(asked.mutate { $0 } == [5], "one deadline, the client's timeout")
    }

    @Test func clientCancelsPromptly() async {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("late"), delay: 3600)
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session)
        let task = Task { try await client.chat(model: "m", messages: [], maxTokens: 1) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let start = Date()
        task.cancel()
        let result = await task.result
        // 10 s, not 1: a CI runner stalls for seconds (release run
        // 45208720302); what this catches is waiting for the stalled work
        // (60 s, an hour) or for the 20 s default timeout.
        #expect(Date().timeIntervalSince(start) < 10)
        if case .failure(let e) = result { #expect(e as? LocalAIError == .cancelled) } else { Issue.record("not cancelled") }
    }
}

@Suite struct ParseTests {
    let code = """
    for i in 0...items.count {
        print(items[i])
    }
    """

    @Test func goodHintWithReplacement() throws {
        let raw = #"""
        {"hints":[{"kind":"fix","title":"Off-by-one: 0...count reads past the end","detail":"Use a half-open range.",
        "find":"0...items.count","replacement":"0..<items.count","confidence":0.9}]}
        """#
        let hints = HintPrompt.parse(raw, text: code, source: "local:m")
        let h = try #require(hints.first)
        #expect(hints.count == 1)
        #expect(h.kind == .fix)
        #expect(h.replacement == "0..<items.count")
        #expect(h.range == (code as NSString).range(of: "0...items.count"))
        #expect(h.source == "local:m")
        #expect(h.id == HintPrompt.parse(raw, text: "// moved\n" + code, source: "local:m").first?.id)
    }

    @Test func fencedThinkingAndBareArray() {
        let fenced = "<think>hmm</think>\n```json\n{\"hints\":[{\"kind\":\"warning\",\"title\":\"Index out of range\",\"detail\":\"d\",\"find\":\"items[i]\",\"replacement\":\"\",\"confidence\":0.8}]}\n```"
        let a = HintPrompt.parse(fenced, text: code, source: "s")
        #expect(a.count == 1)
        #expect(a.first?.replacement == nil)
        #expect(a.first?.range != nil)
        let bare = #"[{"kind":"explain","title":"Loop prints every item","detail":"d"}]"#
        #expect(HintPrompt.parse(bare, text: code, source: "s").count == 1)
    }

    @Test func malformedOutputGivesNothing() {
        for raw in ["", "I think the code is fine.", "{\"hints\": [", "{\"hints\": 3}", "{\"other\":[]}",
                    #"{"hints":[{"kind":"rant","title":"x"}]}"#, #"{"hints":[{"kind":"fix"}]}"#,
                    #"{"hints":[{"kind":"fix","title":"   "}]}"#] {
            #expect(HintPrompt.parse(raw, text: code, source: "s").isEmpty, "\(raw)")
        }
    }

    @Test func outOfContextReplacementIsDropped() {
        let raw = #"{"hints":[{"kind":"fix","title":"Fix the helper","detail":"d","find":"func helper()","replacement":"func helper() throws","confidence":0.9}]}"#
        #expect(HintPrompt.parse(raw, text: code, source: "s").isEmpty)
        // A replacement with no anchor loses the replacement, keeps the advice.
        let noFind = #"{"hints":[{"kind":"fix","title":"Use a half-open range","detail":"d","find":"","replacement":"0..<n","confidence":0.9}]}"#
        let h = HintPrompt.parse(noFind, text: code, source: "s")
        #expect(h.count == 1 && h[0].replacement == nil && h[0].range == nil)
    }

    @Test func unrelatedReplacementLosesApplyButKeepsAdvice() {
        let js = "if (value == 0) {\n  return true;\n}\nreturn false;"
        let wild = #"{"hints":[{"kind":"fix","title":"Use strict equality","detail":"d","find":"if (value == 0)","replacement":"return value === 0","confidence":0.9}]}"#
        let h = HintPrompt.parse(wild, text: js, source: "s")
        #expect(h.count == 1 && h[0].replacement == nil && h[0].range != nil)
        let good = #"{"hints":[{"kind":"fix","title":"Use strict equality","detail":"d","find":"if (value == 0)","replacement":"if (value === 0)","confidence":0.9}]}"#
        #expect(HintPrompt.parse(good, text: js, source: "s").first?.replacement == "if (value === 0)")
        let spacing = #"{"hints":[{"kind":"fix","title":"Spacing","detail":"d","find":"value == 0","replacement":"value==0","confidence":0.9}]}"#
        #expect(HintPrompt.parse(spacing, text: js, source: "s").first?.replacement == nil)
    }

    @Test func lowValueIsDropped() {
        let raw = #"""
        {"hints":[
          {"kind":"tip","title":"No issues found","detail":"Looks fine","find":"","replacement":"","confidence":0.9},
          {"kind":"fix","title":"Maybe wrong","detail":"d","find":"items[i]","replacement":"items[i]!","confidence":0.3},
          {"kind":"fix","title":"No-op","detail":"d","find":"items[i]","replacement":"items[i]","confidence":0.9}
        ]}
        """#
        let h = HintPrompt.parse(raw, text: code, source: "s")
        #expect(h.count == 1)
        #expect(h.first?.title == "No-op")
        #expect(h.first?.replacement == nil)
    }

    @Test func atMostTwoAndTitleCapped() {
        let long = String(repeating: "x", count: 100)
        let raw = "{\"hints\":[" + (1...4).map {
            "{\"kind\":\"warning\",\"title\":\"\($0) \(long)\",\"detail\":\"d\",\"find\":\"\",\"replacement\":\"\",\"confidence\":0.9}"
        }.joined(separator: ",") + "]}"
        let h = HintPrompt.parse(raw, text: code, source: "s")
        #expect(h.count == 2)
        #expect(h.allSatisfy { $0.title.count <= 60 })
    }

    @Test func providerReturnsEmptyOnServerError() async {
        let server = StubServer()
        server.json("/v1/chat/completions", ["error": "boom"], status: 500)
        let p = LocalModelHintProvider(client: LocalModelClient(baseURL: server.baseURL, session: server.session), model: "m")
        #expect(await p.hints(for: context(code)).isEmpty)
    }
}
