import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-833: unticking Ask Cedric, or moving the saved server, while an Ask is answering must stop the
/// turn before its next POST. The tool loop, the correction round, the absence retry and the retry
/// without tools each ask the gate again.
@Suite(.serialized, .userAsked) struct AskGateTests {
    static let doc = (1...20).map { "Line \($0) of the notes." }.joined(separator: "\n") + "\n"

    static func request(_ q: String = "What do lines 1 to 3 say?") -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: doc, generation: 1, fileName: "notes.md", language: "markdown")
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 300)!
        return OwlChatRequest(question: q, context: ctx, snapshot: s, useTools: true, prose: true)
    }

    private func client(_ server: StubServer) -> LocalModelClient {
        LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
    }

    private func posts(_ server: StubServer) -> Int {
        server.recorded.filter { $0.path == "/v1/chat/completions" }.count
    }

    /// Round 1 asks for a tool (and runs `onFirst` while it is being served); later rounds answer.
    private func toolServer(onFirst: @escaping @Sendable () -> Void) -> StubServer {
        let server = StubServer()
        let n = Box(0)
        server.route("/v1/chat/completions") { _, _ in
            var call = 0
            n.mutate { $0 += 1; call = $0 }
            let json: [String: Any]
            if call == 1 {
                onFirst()
                json = ["choices": [["message": ["role": "assistant", "content": "",
                                                 "tool_calls": [["id": "c1", "type": "function",
                                                                 "function": ["name": "get_lines", "arguments": #"{"start":1,"end":3}"#]]]]]]]
            } else {
                json = chatCompletion("Lines 1 to 3 are the first notes.")
            }
            return StubServer.Response(body: try! JSONSerialization.data(withJSONObject: json))
        }
        return server
    }

    private func run(_ req: OwlChatRequest, on server: StubServer) async -> (answer: String?, stopped: String?) {
        let engine = ServerChatEngine(client: client(server), model: "m", kind: .lmStudio)
        do {
            let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
            return (o.answer, nil)
        } catch let e as OwlAskStopped {
            return (nil, e.reason)
        } catch {
            Issue.record("unexpected error: \(error)")
            return (nil, nil)
        }
    }

    /// R1: Ask is unticked while round 1 is answered; round 2 must not be sent.
    @Test(.timeLimit(.minutes(1))) func untickingAskBeforeTheNextToolRoundSendsNothingMore() async {
        let on = Box(true)
        let server = toolServer(onFirst: { on.mutate { $0 = false } })
        var req = Self.request()
        req.askGate = OwlAskTurnGate { on.value ? nil : "Stopped: Ask Cedric was turned off." }
        let r = await run(req, on: server)
        #expect(posts(server) == 1, "\(posts(server)) POST(s) reached the server; only the first was asked for")
        #expect(r.stopped == "Stopped: Ask Cedric was turned off.", "\(r.stopped ?? "no stop") / \(r.answer ?? "nil")")
    }

    /// R2: the saved server moves to B (never confirmed) while round 1 to A is answered: no more to A, none to B.
    @Test(.timeLimit(.minutes(1))) func movingTheSavedServerBeforeTheNextToolRoundSendsNothingMore() async {
        let a = StubServer(), b = StubServer()
        func settings(_ s: StubServer) -> LocalAISettings {
            LocalAISettings(enabled: true, backend: .custom, baseURL: s.baseURL, model: "m", minInterval: 90,
                            pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: false)
        }
        let saved = Box(settings(a))
        let consent = Box<Set<String>>([LocalEndpointPolicy.destinationKey(a.baseURL)])
        let bSettings = settings(b)
        let server = toolServer(onFirst: { saved.mutate { $0 = bSettings } })
        let gate = OwlAskTurnGate.forAsk(started: settings(a), askAllowed: { true }, current: { saved.value },
                                     hasConsent: { consent.value.contains(LocalEndpointPolicy.destinationKey($0)) })
        var req = Self.request()
        req.askGate = gate
        let r = await run(req, on: server)
        #expect(posts(server) == 1, "\(posts(server)) POST(s) went to A after the address moved")
        #expect(posts(b) == 0)
        #expect(r.stopped?.contains("waiting for you to allow") == true, "\(r.stopped ?? "no stop")")
    }

    /// R3a: a 400 retries without tools; if Ask was unticked meanwhile, that retry is not sent.
    @Test(.timeLimit(.minutes(1))) func theRetryWithoutToolsRespectsTheGate() async {
        let on = Box(true)
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in
            on.mutate { $0 = false }
            return StubServer.Response(status: 400, body: Data(#"{"error":"tools are not supported"}"#.utf8))
        }
        var req = Self.request()
        req.askGate = OwlAskTurnGate { on.value ? nil : "Stopped: Ask Cedric was turned off." }
        let r = await run(req, on: server)
        #expect(posts(server) == 1, "\(posts(server)) POST(s): the retry without tools went out after the off")
        #expect(r.stopped == "Stopped: Ask Cedric was turned off.", "\(r.stopped ?? "no stop") / \(r.answer ?? "nil")")
    }

    /// R3b: an answer that says "not mentioned" gets one search and one retry; an Ask unticked after the first answer gets neither
    /// send, and keeps the answer it has.
    @Test(.timeLimit(.minutes(1))) func theAbsenceRetryRespectsTheGate() async throws {
        let on = Box(true)
        let engine = OwlAbsenceRetryTests.Scripted(first: "The document doesn't mention copper tape.")
        engine.afterFirst = { on.mutate { $0 = false } }
        var req = OwlAbsenceRetryTests.request("Do these notes mention copper tape anywhere?")
        req.askGate = OwlAskTurnGate { on.value ? nil : "Stopped: Ask Cedric was turned off." }
        let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 1, "\(engine.turns.count) turn(s): the absence retry was sent after the off")
        #expect(o.answer.contains("doesn't mention copper tape"), "\(o.answer)")
    }

    /// cedric-use-07: the block-lookup retry is a POST like any other. The saved server moves to B (never confirmed) while
    /// the first answer (to A, claiming absence) is served: the retry goes to neither A nor B, and the first answer stands.
    @Test(.timeLimit(.minutes(1))) func theBlockLookupRetryRespectsTheServerGate() async throws {
        let a = StubServer(), b = StubServer()
        func settings(_ s: StubServer) -> LocalAISettings {
            LocalAISettings(enabled: true, backend: .custom, baseURL: s.baseURL, model: "m", minInterval: 90,
                            pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: false)
        }
        let saved = Box(settings(a))
        let bSettings = settings(b)
        let said = "The document does not mention the db service or its image."
        a.route("/v1/chat/completions") { _, _ in
            saved.mutate { $0 = bSettings }
            return StubServer.Response(body: try! JSONSerialization.data(withJSONObject: chatCompletion(said)))
        }
        let consent = Box<Set<String>>([LocalEndpointPolicy.destinationKey(a.baseURL)])
        var req = OwlAbsenceRetryTests.wholeRequest("Which image does the db service use?")
        req.askGate = OwlAskTurnGate.forAsk(started: settings(a), askAllowed: { true }, current: { saved.value },
                                            hasConsent: { consent.value.contains(LocalEndpointPolicy.destinationKey($0)) })
        let engine = ServerChatEngine(client: client(a), model: "m", kind: .lmStudio)
        let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(posts(a) == 1, "\(posts(a)) POST(s) went to A: the retry was sent after the address moved")
        #expect(posts(b) == 0)
        #expect(!o.absenceRetried)
        #expect(o.answer.contains("does not mention the db service"), "\(o.answer)")
        // Control: with no gate the same Ask does send the retry (so the test above sees a real send path).
        let c = StubServer()
        let n = Box(0)
        c.route("/v1/chat/completions") { _, _ in
            var call = 0
            n.mutate { $0 += 1; call = $0 }
            return StubServer.Response(body: try! JSONSerialization.data(withJSONObject:
                chatCompletion(call == 1 ? said : "The db service uses postgres:16 (line 56).")))
        }
        var open = OwlAbsenceRetryTests.wholeRequest("Which image does the db service use?")
        open.askGate = OwlAskTurnGate { nil }
        let o2 = try await OwlChatRunner.run(open, engine: ServerChatEngine(client: client(c), model: "m", kind: .lmStudio)) { _ in }
        #expect(posts(c) == 2 && o2.absenceRetried, "\(posts(c)) POST(s)")
    }

    /// GUARD: a turn nothing changed for runs all its rounds.
    @Test(.timeLimit(.minutes(1))) func aTurnNothingChangedForRunsAllItsRounds() async {
        let server = toolServer(onFirst: {})
        var req = Self.request()
        req.askGate = OwlAskTurnGate { nil }
        let r = await run(req, on: server)
        #expect(posts(server) == 2)
        #expect(r.stopped == nil)
        #expect(r.answer?.contains("first notes") == true)
    }

    /// GUARD: the words for each way the gate stops.
    @Test func theGateNamesWhyItStops() {
        let a = URL(string: "http://studio.local:1234/v1")!, b = URL(string: "http://other.local:1234/v1")!
        func s(_ u: URL, _ backend: LocalAISettings.Backend = .custom) -> LocalAISettings {
            LocalAISettings(enabled: true, backend: backend, baseURL: u, model: "m", minInterval: 90, pauseDelay: 5, timeout: 30,
                            minIdle: 0, automaticChecks: false)
        }
        let started = s(a)
        func reason(allowed: Bool = true, now: LocalAISettings?, consent: Bool = false) -> String? {
            OwlAskTurnGate.forAsk(started: started, askAllowed: { allowed }, current: { now }, hasConsent: { _ in consent }).stopReason()
        }
        #expect(reason(now: s(a)) == nil)
        #expect(reason(now: s(URL(string: "HTTP://Studio.local:1234/other")!)) == nil, "the same server by another spelling")
        #expect(reason(allowed: false, now: s(a)) == "Stopped: Ask Cedric was turned off.")
        #expect(reason(now: nil) == "Stopped: Ask Cedric was turned off.")
        #expect(reason(now: s(b))?.contains("waiting for you to allow other.local") == true, "\(reason(now: s(b)) ?? "nil")")
        #expect(reason(now: s(b), consent: true) == "Stopped: the AI server was changed.")
        #expect(reason(now: s(a, .apple)) == "Stopped: the AI engine was changed.")
    }
}
