import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// 0.7.4 privacy package, both halves together (they touch the same send path): an Ask whose destination was pending
/// (the saved server moved from A to B and B was allowed) sends B only the Q&A asked at B, none of A's; and
/// unticking Ask Cedric while that turn is answered still stops it (astra-302 + astra-833; astra-465 consent).
@Suite(.serialized, .userAsked) struct AskDestinationAndGateTests {
    static let doc = (1...20).map { "Line \($0) of the notes." }.joined(separator: "\n") + "\n"

    private func settings(_ s: StubServer) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: s.baseURL, model: "m", minInterval: 90,
                        pauseDelay: 5, timeout: 30, minIdle: 0, automaticChecks: false)
    }

    private func history(a: StubServer, b: StubServer) -> [OwlChatEntry] {
        let ta = OwlChatDestination.server(a.baseURL), tb = OwlChatDestination.server(b.baseURL)
        return [OwlChatEntry(role: .user, text: "A-SECRET-Q", destination: ta), OwlChatEntry(role: .owl, text: "A-SECRET-A", destination: ta),
                OwlChatEntry(role: .user, text: "PENDING-SECRET-Q", destination: OwlChatDestination.pending),
                OwlChatEntry(role: .owl, text: "PENDING-SECRET-A", destination: OwlChatDestination.pending),
                OwlChatEntry(role: .user, text: "DEVICE-SECRET-Q", destination: OwlChatDestination.device("builtIn")),
                OwlChatEntry(role: .owl, text: "DEVICE-SECRET-A", destination: OwlChatDestination.device("builtIn")),
                OwlChatEntry(role: .user, text: "B-OK-Q", destination: tb), OwlChatEntry(role: .owl, text: "B-OK-A", destination: tb)]
    }

    private func request(history: [OwlChatEntry]) -> OwlChatRequest {
        let s = OwlDocumentSnapshot(text: Self.doc, generation: 1, fileName: "notes.md", language: "markdown")
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: 300)!
        return OwlChatRequest(question: "What do lines 1 to 3 say?", context: ctx, snapshot: s, history: history, useTools: true, prose: true)
    }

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

    private func posts(_ s: StubServer) -> [String] {
        s.recorded.filter { $0.path == "/v1/chat/completions" }.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
    }

    private func run(_ req: OwlChatRequest, on s: StubServer) async -> (answer: String?, stopped: String?) {
        let engine = ServerChatEngine(client: LocalModelClient(baseURL: s.baseURL, session: s.session).withoutRealDeadline(),
                                      model: "m", kind: .lmStudio)
        do { return (try await OwlChatRunner.run(req, engine: engine) { _ in }.answer, nil) }
        catch let e as OwlAskStopped { return (nil, e.reason) }
        catch { Issue.record("unexpected error: \(error)"); return (nil, nil) }
    }

    /// Round 1 goes to B carrying only B's earlier Q&A; unticking Ask during it sends nothing more.
    @Test(.timeLimit(.minutes(1))) func anAskApprovedForBSendsOnlyBsHistoryAndAnUntickStillStopsIt() async {
        let a = StubServer()
        let on = Box(true)
        let b = toolServer(onFirst: { on.mutate { $0 = false } })
        var req = request(history: history(a: a, b: b))
        req.askGate = OwlAskTurnGate.forAsk(started: settings(b), askAllowed: { on.value }, current: { settings(b) }, hasConsent: { _ in true })
        let r = await run(req, on: b)
        let sent = posts(b)
        #expect(sent.count == 1, "\(sent.count) POST(s) to B: unticking Ask mid-turn did not stop the next round")
        #expect(r.stopped == "Stopped: Ask Cedric was turned off.", "\(r.stopped ?? "no stop") / \(r.answer ?? "nil")")
        #expect(posts(a).isEmpty)
        for body in sent {
            for leak in ["A-SECRET", "PENDING-SECRET", "DEVICE-SECRET"] { #expect(!body.contains(leak), "\(leak) was sent to B") }
            #expect(body.contains("B-OK-Q"), "B's own earlier Q&A should still go to B")
        }
    }

    /// The same turn with nothing unticked: every round goes to B, none carries A's, the pending pair's or the device's Q&A.
    @Test(.timeLimit(.minutes(1))) func everyRoundToBCarriesOnlyBsHistory() async {
        let a = StubServer()
        let b = toolServer(onFirst: {})
        var req = request(history: history(a: a, b: b))
        req.askGate = OwlAskTurnGate.forAsk(started: settings(b), askAllowed: { true }, current: { settings(b) }, hasConsent: { _ in true })
        let r = await run(req, on: b)
        let sent = posts(b)
        #expect(sent.count == 2, "\(sent.count) POST(s)")
        #expect(r.stopped == nil)
        for body in sent {
            for leak in ["A-SECRET", "PENDING-SECRET", "DEVICE-SECRET"] { #expect(!body.contains(leak), "\(leak) was sent to B") }
            #expect(body.contains("B-OK-Q"))
        }
    }
}
