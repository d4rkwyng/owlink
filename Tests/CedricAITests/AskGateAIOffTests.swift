import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// The Mac's Ask gate (OwlChatPanel.askGate → OwlAskTurnGate.forSaved) with the AI switch off, which is the
/// default. Ask runs on Apple Intelligence or the built-in engine without that switch (OwlChatSetup.chatSettings
/// forces `enabled`), so the gate must not read the switch as "Ask was turned off" for those engines. A server
/// is never used while the switch is off, so turning it off mid-turn still stops a server Ask.
@Suite(.serialized, .userAsked) struct AskGateAIOffTests {
    static let doc = (1...20).map { "Line \($0) of the notes." }.joined(separator: "\n") + "\n"

    static func request() -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: doc, generation: 1, fileName: "notes.md", language: "markdown")
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 300)!
        return OwlChatRequest(question: "What do lines 1 to 3 say?", context: ctx, snapshot: s, useTools: false, prose: true)
    }

    /// An on-device engine (Apple or built-in): counts its turns, never leaves this process.
    private struct OnDeviceEngine: OwlChatEngine {
        let turns: Box<Int>
        let key: String
        var contextBudget: Int { 100_000 }
        var title: String { key }
        var scoreKey: String { key }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns.mutate { $0 += 1 }
            return .answer("Lines 1 to 3 are the first notes.")
        }
    }

    /// The saved settings on a Mac nobody has set up: nothing saved yet, so the AI switch is off.
    private func defaultSaved(_ backend: LocalAISettings.Backend) -> LocalAISettings {
        let (defaults, suite) = TestDefaults.make("cedric-ai-test-")
        defer { TestDefaults.remove(suite) }
        return LocalAISettings.load(from: defaults, defaultBackend: backend)
    }

    private func onDeviceAskIsNotStopped(_ backend: LocalAISettings.Backend) async {
        let saved = defaultSaved(backend)
        #expect(saved.enabled == false, "the default saved state has the AI switch off")
        let apple = backend == .apple, builtIn = backend == .builtIn
        // The baseline, as AskCedricEngine.settings() makes it.
        guard let started = OwlChatSetup.chatSettings(saved, appleAvailable: apple, builtInInstalled: builtIn) else {
            Issue.record("chatSettings gave no engine for \(backend)")
            return
        }
        var req = Self.request()
        req.askGate = OwlAskTurnGate.forSaved(started: started, askAllowed: { true }, saved: { saved },
                                              appleAvailable: { apple }, builtInInstalled: { builtIn },
                                              hasConsent: { _ in false })
        let turns = Box(0)
        let engine = OnDeviceEngine(turns: turns, key: backend == .apple ? "apple:x" : "builtin:x")
        do {
            let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
            #expect(turns.value >= 1, "the engine was never asked")
            #expect(o.answer != nil)
        } catch let e as OwlAskStopped {
            Issue.record("the first turn on \(backend) with the AI switch off was stopped: \(e.reason)")
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    /// FIX: Apple Intelligence, AI switch off (the default): the first turn is sent.
    @Test(.timeLimit(.minutes(1))) func appleAskWithTheAISwitchOffIsNotStopped() async {
        await onDeviceAskIsNotStopped(.apple)
    }

    /// FIX: the built-in engine, AI switch off (the default): the first turn is sent.
    @Test(.timeLimit(.minutes(1))) func builtInAskWithTheAISwitchOffIsNotStopped() async {
        await onDeviceAskIsNotStopped(.builtIn)
    }

    /// GUARD: a server Ask that began with the AI on; the user turns the AI off while round 1 is answered.
    /// Round 2 is not sent and the turn says Ask was turned off.
    @Test(.timeLimit(.minutes(1))) func turningTheAIOffMidTurnStopsAServerAsk() async {
        let server = StubServer()
        let saved = Box(LocalAISettings(enabled: true, backend: .lmStudio, baseURL: server.baseURL, model: "m",
                                        minInterval: 90, pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: false))
        let n = Box(0)
        server.route("/v1/chat/completions") { _, _ in
            var call = 0
            n.mutate { $0 += 1; call = $0 }
            let json: [String: Any]
            if call == 1 {
                saved.mutate { $0.enabled = false }
                json = ["choices": [["message": ["role": "assistant", "content": "",
                                                 "tool_calls": [["id": "c1", "type": "function",
                                                                 "function": ["name": "get_lines", "arguments": #"{"start":1,"end":3}"#]]]]]]]
            } else {
                json = chatCompletion("Lines 1 to 3 are the first notes.")
            }
            return StubServer.Response(body: try! JSONSerialization.data(withJSONObject: json))
        }
        guard let started = OwlChatSetup.chatSettings(saved.value, appleAvailable: true, builtInInstalled: true) else {
            Issue.record("chatSettings gave no engine")
            return
        }
        #expect(started.backend == .lmStudio)
        let s = OwlDocumentSnapshot(text: Self.doc, generation: 1, fileName: "notes.md", language: "markdown")
        var req = OwlChatRequest(question: "What do lines 1 to 3 say?",
                                 context: OwlChatContext.build(s, scope: .wholeDocument, budget: 300)!,
                                 snapshot: s, useTools: true, prose: true)
        req.askGate = OwlAskTurnGate.forSaved(started: started, askAllowed: { true }, saved: { saved.value },
                                              appleAvailable: { true }, builtInInstalled: { true },
                                              hasConsent: { _ in true })
        let engine = ServerChatEngine(client: LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline(),
                                      model: "m", kind: .lmStudio)
        var stopped: String?
        do {
            _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        } catch let e as OwlAskStopped {
            stopped = e.reason
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        let posts = server.recorded.filter { $0.path == "/v1/chat/completions" }.count
        #expect(posts == 1, "\(posts) POST(s) reached the server after the AI was turned off")
        #expect(stopped == "Stopped: Ask Cedric was turned off.", "\(stopped ?? "not stopped")")
    }
}
