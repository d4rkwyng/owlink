import Foundation
import Testing
@testable import CedricAI
import CedricCore

@Suite struct OnlineAITests {
    private let email = "pat.lee@example.org", phone = "(415) 555-0132"

    /// Derek, 2026-12-29: off by default and not recommended, said wherever it can be turned on.
    @Test func itIsOffByDefaultAndTheWordingSaysSo() throws {
        let fresh = LocalAISettings.default, defaults = TestDefaults.make("cedric-tests-").defaults
        #expect(!fresh.enabled && fresh.backend != .online && !OnlineAccess.isReady(fresh, defaults: defaults))
        for service in OnlineService.allCases {
            let url = try #require(service.address ?? URL(string: "https://llm.example.com/v1"))
            #expect(!OnlineAccess.isConfirmed(url, in: defaults))
            #expect(OnlineAccess.warningMessage(service, at: url).hasPrefix("Online AI is off by default and not recommended"))
        }
        var s = fresh
        let chosen = s.selectOnline(.claude)
        #expect(chosen)
        #expect(!s.enabled, "choosing it doesn't turn it on")
        #expect(s.privacyNoteOnline.hasPrefix("Online AI is off by default and not recommended."))
    }

    /// What the review was asked, and what it answers.
    private final class Reviewer: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [OnlineReview] = []
        private var answer: OnlineReview.Choice
        init(_ answer: OnlineReview.Choice) { self.answer = answer }
        var reviews: [OnlineReview] { lock.withLock { asked } }
        func say(_ c: OnlineReview.Choice) { lock.withLock { answer = c } }
        func ask(_ r: OnlineReview) -> OnlineReview.Choice { lock.withLock { asked.append(r); return answer } }
        func make(_ memory: OnlineMemory = OnlineMemory()) -> OnlineAsk { OnlineAsk(memory: memory, namesWork: { false }) { self.ask($0) } }
    }

    private final class Flags: @unchecked Sendable {
        var key: String? = "test-key", confirmed = true
    }

    private func client(_ server: StubServer, _ service: OnlineService, _ flags: Flags = Flags()) -> OnlineClient {
        var c = URLComponents(url: server.baseURL, resolvingAgainstBaseURL: false)!
        c.scheme = "https"
        return OnlineClient(service: service, baseURL: c.url!, session: server.session, key: { flags.key }, confirmed: { flags.confirmed })
    }

    private func sse(_ events: [[String: Any]], done: Bool = false) -> StubServer.Response {
        var s = events.map { "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n\n" }.joined()
        if done { s += "data: [DONE]\n\n" }
        return .init(body: Data(s.utf8))
    }

    private func claudeText(_ text: String, stop: String = "end_turn") -> [[String: Any]] {
        [["type": "message_start", "message": ["id": "m"]],
         ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
         ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]],
         ["type": "content_block_stop", "index": 0],
         ["type": "message_delta", "delta": ["stop_reason": stop]], ["type": "message_stop"]]
    }

    private func ask<T: Sendable>(_ a: OnlineAsk?, _ body: @Sendable () async throws -> T) async throws -> T {
        try await BuiltInLoad.$intent.withValue(.userAsked) { try await OnlineAsk.$current.withValue(a) { try await body() } }
    }

    private func body(_ server: StubServer, _ i: Int = 0) throws -> String {
        String(decoding: try #require(server.recorded[i].body), as: UTF8.self)
    }

    // MARK: Nothing by itself

    @Test func withoutAQuestionNothingIsSent() async {
        let server = StubServer()
        server.route("/v1/messages") { _, _ in self.sse(self.claudeText("hi")) }
        let engine = OnlineChatEngine(client: client(server, .claude), model: "m"), r = Reviewer(.sendAnyway)
        await #expect(throws: OnlineAIError.self) { _ = try await ask(nil) { try await engine.turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in } } }
        // An automatic request, even with a question's leave around it.
        await #expect(throws: LocalAIError.cancelled) {
            try await OnlineAsk.$current.withValue(r.make()) { _ = try await engine.turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in } }
        }
        await #expect(throws: LocalAIError.cancelled) {
            _ = try await ask(r.make()) {
                try await SendGate.$consent.withValue(.init { _ in true }) { try await engine.turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in } }
            }
        }
        #expect(server.recorded.isEmpty)
    }

    @Test func withoutAYesOrAKeyNothingIsSent() async {
        let server = StubServer(), flags = Flags(), r = Reviewer(.sendAnyway)
        let engine = OnlineChatEngine(client: client(server, .openAI, flags), model: "m")
        flags.confirmed = false
        await #expect(throws: OnlineAIError.self) { _ = try await ask(r.make()) { try await engine.turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in } } }
        flags.confirmed = true; flags.key = nil
        await #expect(throws: OnlineAIError.self) { _ = try await ask(r.make()) { try await engine.turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in } } }
        await #expect(throws: OnlineAIError.self) { _ = try await engine.client.models() }
        #expect(server.recorded.isEmpty)
    }

    @Test func automaticChecksAreAlwaysOff() async throws {
        var s = LocalAISettings(enabled: true, backend: .online, automaticChecks: true)
        #expect(!s.automaticChecks)
        s.automaticChecks = true
        let back = try JSONDecoder().decode(LocalAISettings.self, from: JSONEncoder().encode(s))
        #expect(back.backend == .online && !back.automaticChecks)
        let d = UserDefaults(suiteName: "OnlineAITests.auto.\(UUID())")!
        s.save(to: d)
        LocalAISettings.recordServerConsent(in: d, for: s.baseURL)
        #expect(!LocalAISettings.hasServerConsent(for: s.baseURL, in: d) && !LocalAISettings.mayPostAutomatically(to: s.baseURL, in: d))
        guard case .apply(let next) = s.readControls(.init(enabled: true, backend: .online, addressText: "", model: "m", minInterval: 90, automaticChecks: true))
        else { Issue.record("not applied"); return }
        #expect(!next.automaticChecks)
        #expect(await LocalAIOwl.makeProvider(settings: s) == nil)
    }

    // MARK: The review

    @Test func hideAndSendSendsPlaceholdersAndPutsThemBack() async throws {
        let server = StubServer(), r = Reviewer(.hide)
        server.route("/v1/messages") { _, _ in self.sse(self.claudeText("Write to [email-1].")) }
        let engine = OnlineChatEngine(client: client(server, .claude), model: "m")
        let said = try await ask(r.make()) { [email, phone] in
            try await engine.turn([.system("rules"), .user("File: a.txt\n1| \(email) \(phone)")], tools: [], toolbox: nil, maxTokens: 10) { _ in }
        }
        #expect(said == .answer("Write to \(email)."))
        let sent = try body(server)
        #expect(!sent.contains(email) && !sent.contains("555-0132") && sent.contains("[email-1]") && sent.contains("[phone-1]"))
        #expect(r.reviews.count == 1 && r.reviews[0].items.map(\.kind) == [.email, .phone] && r.reviews[0].company == "Anthropic")
    }

    @Test func sendAnywaySendsItAndIsRememberedForThatTextOnly() async throws {
        let server = StubServer(), r = Reviewer(.sendAnyway), memory = OnlineMemory()
        server.route("/v1/messages") { _, _ in self.sse(self.claudeText("ok")) }
        let engine = OnlineChatEngine(client: client(server, .claude), model: "m")
        for text in ["1| \(email)", "again \(email)", "and \(phone)"] {
            _ = try await ask(r.make(memory)) { try await engine.turn([.user(text)], tools: [], toolbox: nil, maxTokens: 10) { _ in } }
        }
        #expect(try body(server).contains(email))
        #expect(r.reviews.map { $0.items.map(\.text) } == [[email], [phone]])
        // Another service asks for itself.
        let other = StubServer()
        other.route("/v1/messages") { _, _ in self.sse(self.claudeText("ok")) }
        _ = try await ask(r.make(memory)) { [email] in
            try await OnlineChatEngine(client: self.client(other, .claude), model: "m").turn([.user(email)], tools: [], toolbox: nil, maxTokens: 10) { _ in }
        }
        #expect(r.reviews.count == 3)
    }

    @Test func cancelSendsNothing() async {
        let server = StubServer(), r = Reviewer(.cancel)
        let engine = OnlineChatEngine(client: client(server, .claude), model: "m")
        let email = self.email
        await #expect(throws: OwlAskStopped.self) {
            _ = try await ask(r.make()) { try await engine.turn([.user(email)], tools: [], toolbox: nil, maxTokens: 10) { _ in } }
        }
        #expect(server.recorded.isEmpty)
    }

    @Test func aPasswordIsHiddenWhateverIsChosen() async throws {
        let server = StubServer(), r = Reviewer(.sendAnyway)
        server.route("/v1/chat/completions") { _, _ in self.sse([["choices": [["delta": ["content": "ok"], "finish_reason": "stop"]]]], done: true) }
        let engine = OnlineChatEngine(client: client(server, .openAI), model: "m")
        _ = try await ask(r.make()) { try await engine.turn([.user("password = \"hunter2-Quartz9\"")], tools: [], toolbox: nil, maxTokens: 10) { _ in } }
        #expect(try !body(server).contains("hunter2") && r.reviews.isEmpty)
    }

    @Test func twoPartsAskOneAtATime() async throws {
        let going = Locked(0), most = Locked(0)
        let a = OnlineAsk(memory: OnlineMemory(), namesWork: { false }) { _ in
            let n = going.mutate { $0 += 1; return $0 }
            most.mutate { $0 = max($0, n) }
            try? await Task.sleep(nanoseconds: 20_000_000)
            going.mutate { $0 -= 1 }
            return .sendAnyway
        }
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<4 { g.addTask { _ = try await a.outgoing(["p\(i)@example.org"], to: "x", company: "X") } }
            try await g.waitForAll()
        }
        #expect(most.mutate { $0 } == 1)
    }

    /// What the list showed never goes out after Hide and Send, whatever stands next to it.
    @Test func whatIsHiddenIsHiddenNextToAnyCharacter() async throws {
        for text in ["連絡先はpat.lee@example.orgです", "メールpat.lee@example.orgまで", "电话(415) 555-0132请打", "é4111 1111 1111 1111号", "_pat.lee@example.org_",
                     "x\u{0301}pat.lee@example.org\u{200B}", "カード4111111111111111。", "番号078-05-1120です", "SSN:078-05-1120番",
                     "pat.lee@example.org and pat.lee@example.organic, xpat.lee@example.org"] {
            let r = Reviewer(.hide)
            let out = try await r.make().outgoing([text], to: "x", company: "X")
            for item in r.reviews.flatMap(\.items) { #expect(!out[0].contains(item.text), "\(text) → \(out[0])") }
            if r.reviews.isEmpty { Issue.record("nothing found in \(text)") }
        }
    }

    @Test func hiddenWordsAreWholeAndTheLongestWins() {
        let m = PrivateMask()
        m.hide("Al", as: .name); m.hide("Al Smith", as: .name)
        #expect(m.mask("Also Al, Al Smith; Al's") == "Also [name-1], [name-2]; [name-1]'s")
        #expect(m.restore("[name-2] and [name-9]") == "Al Smith and [name-9]")
    }

    // MARK: Claude's format

    @Test func claudeToolsGoBackWithItsThinkingUnchanged() async throws {
        let server = StubServer(), r = Reviewer(.hide), round = Locked(0)
        server.route("/v1/messages") { _, _ in
            if round.mutate({ $0 += 1; return $0 }) > 1 { return self.sse(self.claudeText("done")) }
            return self.sse([
                ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]],
                ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig=="]],
                ["type": "content_block_start", "index": 1, "content_block": ["type": "tool_use", "id": "t1", "name": "search_document", "input": [:]]],
                ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{\"query\":"]],
                ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "\"[email-1]\"}"]],
                ["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": "t2", "name": "get_outline", "input": [:]]],
                ["type": "message_delta", "delta": ["stop_reason": "tool_use"]], ["type": "message_stop"]])
        }
        let engine = OnlineChatEngine(client: client(server, .claude), model: "m"), tools = OwlTools.specs([.searchDocument, .getOutline])
        try await ask(r.make()) { [email, phone] in
            let first: [OwlChatMessage] = [.system("rules"), .user("1| \(email)")]
            guard case .toolCalls(let calls) = try await engine.turn(first, tools: tools, toolbox: nil, maxTokens: 10, onText: { _ in }) else {
                Issue.record("no call"); return
            }
            #expect(calls.map(\.id) == ["t1", "t2"] && calls[0].arguments["query"]?.string == email)
            // The runner kept only the first call; the last round offers no tools.
            _ = try await engine.turn(first + [.toolCalls([calls[0]]), .toolResult(callID: "t1", name: "search_document", content: "9| \(phone)"),
                                               .user("Answer now, without tools.")], tools: [], toolbox: nil, maxTokens: 10) { _ in }
        }
        #expect(server.recorded.count == 2 && r.reviews.count == 1)   // the phone number was hidden without asking again
        let a = try #require(OwlJSON.parse(try body(server, 0))), b = try #require(OwlJSON.parse(try body(server, 1)))
        guard case .array(let m0)? = a["messages"], case .array(let m)? = b["messages"], m.count == 3,
              case .array(let wrote)? = m[1]["content"], case .array(let results)? = m[2]["content"] else { Issue.record("shape"); return }
        #expect(m[0] == m0[0] && a["system"] == b["system"] && a["tools"] == b["tools"] && a["temperature"] == nil)
        #expect(a["tool_choice"]?["type"]?.string == "auto" && b["tool_choice"]?["type"]?.string == "none")
        #expect(wrote[0]["signature"]?.string == "sig==" && wrote[1]["input"]?["query"]?.string == "[email-1]" && wrote.count == 3)
        #expect(results.map { $0["tool_use_id"]?.string ?? "text" } == ["t2", "t1", "text"])
        #expect(results[0]["is_error"] == .bool(true) && results[1]["content"]?.string == "9| [phone-1]")
    }

    @Test func claudeStopsThatAreNoAnswer() async {
        for (stop, cut) in [("refusal", false), ("max_tokens", true)] {
            let server = StubServer()
            server.route("/v1/messages") { _, _ in self.sse(self.claudeText("part", stop: stop)) }
            let engine = OnlineChatEngine(client: client(server, .claude), model: "m")
            do {
                _ = try await ask(Reviewer(.hide).make()) { try await engine.turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in } }
                Issue.record("an answer")
            } catch { #expect((error as? LocalAIError == .cutAtLimit) == cut && (error is OnlineAIError) == !cut) }
        }
        let server = StubServer()
        server.route("/v1/messages") { _, _ in self.sse(Array(self.claudeText("part").dropLast(2))) }
        await #expect(throws: LocalAIError.cutOff) {
            _ = try await ask(Reviewer(.hide).make()) {
                try await OnlineChatEngine(client: self.client(server, .claude), model: "m").turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in }
            }
        }
    }

    // MARK: Requests

    @Test func theKeyIsOnlyInTheHeader() async throws {
        for (service, path) in [(OnlineService.claude, "/v1/messages"), (.openAI, "/v1/chat/completions"), (.other, "/v1/chat/completions")] {
            let server = StubServer(), headers = Locked<[String: String]>([:])
            server.route(path) { req, _ in
                headers.mutate { $0 = req.allHTTPHeaderFields ?? [:] }
                return service == .claude ? self.sse(self.claudeText("ok"))
                    : self.sse([["choices": [["delta": ["content": "ok"], "finish_reason": "stop"]]]], done: true)
            }
            let engine = OnlineChatEngine(client: client(server, service), model: "m")
            let said = try await ask(Reviewer(.hide).make()) { try await engine.turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in } }
            #expect(said == .answer("ok"))
            let h = headers.mutate { $0 }
            #expect(h[service == .claude ? "x-api-key" : "Authorization"] == (service == .claude ? "test-key" : "Bearer test-key"))
            #expect(try !body(server).contains("test-key") && !server.recorded[0].path.contains("test-key"))
            let sent = try #require(OwlJSON.parse(try body(server)))
            #expect((sent["max_completion_tokens"] != nil) == (service == .openAI) && sent["temperature"] == nil)
        }
    }

    @Test func aRedirectIsNotFollowed() async {
        let server = StubServer(), elsewhere = StubServer()
        elsewhere.route("/v1/messages") { _, _ in self.sse(self.claudeText("got it")) }
        server.route("/v1/messages") { _, _ in .init(status: 307, body: Data(), location: elsewhere.baseURL.appendingPathComponent("messages")) }
        await #expect(throws: OnlineAIError.self) {
            _ = try await ask(Reviewer(.hide).make()) {
                try await OnlineChatEngine(client: self.client(server, .claude), model: "m").turn([.user("hi")], tools: [], toolbox: nil, maxTokens: 10) { _ in }
            }
        }
        #expect(elsewhere.recorded.isEmpty)
    }

    @Test func errorsSayWhatToDo() {
        let c = client(StubServer(), .openAI)
        let body = Data(#"{"error":{"message":"Incorrect API key provided"}}"#.utf8)
        #expect(c.failure(status: 401, body: body).message == "OpenAI didn’t accept the API key. Check it in Cedric AI Settings. It said: Incorrect API key provided")
        #expect(c.failure(status: 529, body: Data()).message.contains("can’t answer right now (529)"))
    }

    // MARK: Settings

    @Test func onlyHttpsAddressesAreTaken() {
        #expect(OnlinePolicy.parse("llm.example.com")?.absoluteString == "https://llm.example.com/v1")
        #expect(OnlinePolicy.parse("https://llm.example.com/api/v1/")?.absoluteString == "https://llm.example.com/api/v1")
        for bad in ["", "http://llm.example.com", "https://me:pw@llm.example.com", "https://llm.example.com?key=1", "ftp://x.com"] {
            #expect(OnlinePolicy.parse(bad) == nil, "\(bad)")
        }
    }

    @Test func switchingServicesKeepsTheTypedAddressAndDropsTheModel() throws {
        var s = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://studio:1234/v1"), model: "a")
        #expect(!s.selectOnline(.other) && s.backend == .custom)
        #expect(s.selectOnline(.other, address: URL(string: "https://llm.example.com/v1")) && s.model == nil)
        s.model = "b"
        #expect(s.selectOnline(.other) && s.model == "b")
        #expect(s.selectOnline(.claude) && s.model == nil && s.baseURL.host == "api.anthropic.com")
        #expect(s.selectOnline(.other) && s.baseURL.host == "llm.example.com")
        s = try JSONDecoder().decode(LocalAISettings.self, from: JSONEncoder().encode(s))
        #expect(s.online == .other && s.isUsable)
        s.selectBackend(.custom)
        #expect(s.baseURL.host == "studio")
        s.selectBackend(.online)
        #expect(s.online == .other && s.baseURL.host == "llm.example.com")
    }

    @Test func eachServiceIsConfirmedAndKeyedByItself() {
        let d = UserDefaults(suiteName: "OnlineAITests.yes.\(UUID())")!, keys = MemoryServerLogins()
        let a = OnlineService.claude.address!, b = OnlineService.openAI.address!
        OnlineAccess.confirm(a, in: d); OnlineAccess.setKey(" k1 \n", for: a, in: keys)
        #expect(OnlineAccess.isConfirmed(a, in: d) && !OnlineAccess.isConfirmed(b, in: d))
        #expect(OnlineAccess.key(for: a, in: keys) == "k1" && OnlineAccess.key(for: b, in: keys) == nil)
        OnlineAccess.forget(a, in: d); OnlineAccess.setKey("", for: a, in: keys)
        #expect(!OnlineAccess.isConfirmed(a, in: d) && OnlineAccess.key(for: a, in: keys) == nil)
    }

    @Test func onlineIsNeverAFallback() {
        var s = LocalAISettings(enabled: false, backend: .online)
        #expect(OwlChatSetup.chatSettings(s, appleAvailable: false, builtInInstalled: false) == nil)
        #expect(OwlChatSetup.chatSettings(s, appleAvailable: true, builtInInstalled: false)?.backend == .apple)
        s.enabled = true
        #expect(OwlChatSetup.chatSettings(s, appleAvailable: true, builtInInstalled: true)?.backend == .online)
        s.selectBackend(.custom)
        #expect(LocalEndpointPolicy.isAllowed(s.baseURL))   // not the online service's address
        #expect(OwlChatSetup.chatSettings(s, appleAvailable: true, builtInInstalled: true)?.backend == .custom)
    }

    /// The check of what a server has loaded is for a local server on Automatic; an online service is never asked by itself.
    /// (What it says for a local server: `LoadedModelPickTests`, which waits its turn; the check gives up after 3 s.)
    @Test func aKeptEngineIsNeverCheckedOnline() async {
        let server = StubServer()
        server.json("/v1/models", ["data": [["id": "qwen3-4b", "loaded": true, "capabilities": ["chat"]]]])
        var s = LocalAISettings(enabled: true, backend: .online)
        s.baseURL = server.baseURL; s.model = nil
        let kept = ServerChatEngine(client: LocalModelClient(baseURL: server.baseURL, session: server.session), model: "m", kind: .custom)
        #expect(await OwlChatEngines.isCurrent(kept, settings: s, session: server.session))
        #expect(server.recorded.isEmpty)
    }

    /// Rewrite Selection answered in words: the card has the real text, not what was sent in its place.
    @Test func aRewriteWithHiddenTextGetsACardWithTheRealText() async throws {
        let server = StubServer(), r = Reviewer(.hide), selected = "Please do write to \(email) if you can not come."
        server.route("/v1/messages") { _, _ in self.sse(self.claudeText("```\nWrite to [email-1] if you can't come.\n```")) }
        let text = "Before.\n\n\(selected)\n\nAfter.\n"
        let s = OwlDocumentSnapshot(text: text, generation: 1, selection: (text as NSString).range(of: selected))
        let context = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let request = OwlChatRequest(question: "Rewrite Selection", action: .rewrite, context: context, snapshot: s, useTools: true,
                                     prose: true, inlineSelection: selected)
        let engine = OnlineChatEngine(client: client(server, .claude), model: "m")
        let outcome = try await ask(r.make()) { try await OwlChatRunner.run(request, engine: engine) { _ in } }
        let p = try #require(outcome.proposal)
        #expect(p.original == selected && p.replacement == "Write to \(email) if you can't come.")
        #expect(try !body(server).contains(email))
    }

    @Test func openAIsListHasOnlyChatModels() {
        #expect(OnlineClient.chatModels(["gpt-9-mini", "gpt-10", "tts-2", "gpt-9-audio", "o9", "text-embedding-9"], service: .openAI) == ["o9", "gpt-10", "gpt-9-mini"])
        #expect(OnlineClient.chatModels(["x", "y"], service: .other) == ["x", "y"])
    }

    @Test func setupNeedsAKeyAndRemovingItStopsSending() {
        let d = UserDefaults(suiteName: "OnlineAITests.setup.\(UUID())")!, keys = MemoryServerLogins()
        var s = LocalAISettings()
        let before = s
        #expect(OnlineAccess.setUp(.claude, address: "", key: " ", in: &s, defaults: d, keys: keys) != nil)
        #expect(OnlineAccess.setUp(.claude, address: "", key: "two words", in: &s, defaults: d, keys: keys) != nil)
        #expect(OnlineAccess.setUp(.other, address: "http://llm.example.com", key: "k", in: &s, defaults: d, keys: keys) != nil)
        #expect(s == before && !OnlineAccess.isConfirmed(OnlineService.claude.address!, in: d))
        #expect(OnlineAccess.setUp(.claude, address: "", key: "k1", in: &s, defaults: d, keys: keys) == nil)
        #expect(s.enabled && s.backend == .online && OnlineAccess.isReady(s, defaults: d, keys: keys))
        // The key isn't among the saved settings.
        s.save(to: d)
        #expect(!d.dictionaryRepresentation().values.contains { "\($0)".contains("k1") || (($0 as? Data).map { String(decoding: $0, as: UTF8.self).contains("k1") } ?? false) })
        #expect(OnlineAccess.setUp(.claude, address: "", key: "", in: &s, defaults: d, keys: keys) == nil)   // the saved one stays
        OnlineAccess.remove(from: &s, defaults: d, keys: keys)
        #expect(!s.enabled && !OnlineAccess.isReady(s, defaults: d, keys: keys))
        // An own server may have no key.
        #expect(OnlineAccess.setUp(.other, address: "llm.example.com", key: "", in: &s, defaults: d, keys: keys) == nil)
        #expect(OnlineAccess.isReady(s, defaults: d, keys: keys))
    }

    @Test func doneInSettingsLeavesAnOnlineServiceAlone() {
        var s = LocalAISettings(enabled: true, backend: .online)
        #expect(ServerAddressDraft.commitOnDone("http://192.168.1.20:1234/v1", into: &s) == .unchanged && s.backend == .online)
    }

    @Test func textTooLongToCheckAsksFirst() {
        let r = OnlineReview(company: "X", items: [], whole: false)
        #expect(!r.canHide && r.sendTitle == "Send" && r.message().contains("Nothing has been sent to X"))
    }
}
