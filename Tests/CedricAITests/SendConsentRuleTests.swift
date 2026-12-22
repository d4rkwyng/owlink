import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Who may POST (`SendGate.mayPost`): a request with a consent check goes by its answer; one without goes out only when
/// the user asked for it. Work nobody marked counts as automatic.
@Suite struct SendConsentRuleTests {
    enum Call: CaseIterable { case chat, stream }

    private static func posts(_ s: StubServer) -> Int { s.recorded.filter { $0.path == "/v1/chat/completions" }.count }

    /// One request through `call`; the POSTs the server got.
    private static func send(_ call: Call, _ scope: (() async throws -> Void) async throws -> Void) async -> Int {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        try? await scope {
            switch call {
            case .chat: _ = try await client.chat(model: "m", messages: [ChatMessage(role: "user", content: "hi")], maxTokens: 10)
            case .stream: _ = try await client.chatStream(model: "m", messages: [["role": "user", "content": "hi"]], tools: nil, maxTokens: 10) { _ in }
            }
        }
        return posts(server)
    }

    @Test(arguments: Call.allCases) func anAutomaticRequestWithNoConsentCheckIsNotSent(_ call: Call) async {
        #expect(await Self.send(call) { body in try await BuiltInLoad.$intent.withValue(.automatic) { try await body() } } == 0)
    }

    @Test(arguments: Call.allCases) func anUnmarkedRequestIsNotSent(_ call: Call) async {
        #expect(await Self.send(call) { body in try await body() } == 0)
    }

    @Test(arguments: Call.allCases) func aLaunchRequestIsNotSent(_ call: Call) async {
        #expect(await Self.send(call) { body in try await BuiltInLoad.$intent.withValue(.launch) { try await body() } } == 0)
    }

    @Test(arguments: Call.allCases) func aRequestTheUserAskedForIsSent(_ call: Call) async {
        #expect(await Self.send(call) { body in try await BuiltInLoad.userAsked { try await body() } } == 1)
    }

    @Test(arguments: Call.allCases) func anAutomaticRequestGoesByItsConsentCheck(_ call: Call) async {
        for (answer, expected) in [(true, 1), (false, 0)] {
            let n = await Self.send(call) { body in
                try await SendGate.$consent.withValue(SendGate.Consent { _ in answer }) { try await body() }
            }
            #expect(n == expected, "consent \(answer): \(n) POST(s)")
        }
    }

    /// The retry without the schema (or without tools) after an HTTP 400 follows the same rule.
    @Test func theRetryAfterA400FollowsTheSameRule() async {
        func run(_ scope: (() async throws -> Void) async throws -> Void) async -> (chat: Int, tools: Int) {
            let a = StubServer(), b = StubServer()
            for s in [a, b] { s.route("/v1/chat/completions") { _, _ in .init(status: 400, body: Data("{}".utf8)) } }
            let client = LocalModelClient(baseURL: a.baseURL, session: a.session).withoutRealDeadline()
            let engine = ServerChatEngine(client: LocalModelClient(baseURL: b.baseURL, session: b.session).withoutRealDeadline(),
                                          model: "m", kind: .lmStudio)
            try? await scope {
                _ = try await client.chat(model: "m", messages: [ChatMessage(role: "user", content: "hi")], maxTokens: 10,
                                          jsonSchema: ["type": "object"])
            }
            try? await scope {
                _ = try await engine.turn([.user("hi")], tools: OwlTools.specs([.getLines]), toolbox: nil, maxTokens: 10) { _ in }
            }
            return (Self.posts(a), Self.posts(b))
        }
        let unmarked = await run { body in try await body() }
        #expect(unmarked == (0, 0))
        let asked = await run { body in try await BuiltInLoad.userAsked { try await body() } }
        #expect(asked == (2, 2))
    }

    /// The rule on its own: a consent check that says no, or a closed gate, holds even a request the user asked for.
    @Test func theRuleItself() {
        let url = URL(string: "http://127.0.0.1:1234/v1")!
        #expect(!SendGate.mayPost(to: url))
        BuiltInLoad.$intent.withValue(.userAsked) {
            #expect(SendGate.mayPost(to: url))
            SendGate.$consent.withValue(SendGate.Consent { _ in false }) { #expect(!SendGate.mayPost(to: url)) }
            SendGate.$current.withValue(SendGate.Check { false }) { #expect(!SendGate.mayPost(to: url)) }
        }
    }
}
