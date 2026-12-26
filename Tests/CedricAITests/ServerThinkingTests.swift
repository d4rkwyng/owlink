import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// A Qwen model that thinks spends Ask Cedric's 700 tokens on it and can end with no answer: servers are asked not to.
@Suite(.timely, .timeLimit(.minutes(1))) struct ServerThinkingTests {
    private static let answer = Data(#"{"choices":[{"message":{"role":"assistant","content":"Hi."},"finish_reason":"stop"}]}"#.utf8)

    private func body(_ r: Data?) -> [String: Any] {
        r.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    private func off(_ b: [String: Any]) -> Bool {
        (b["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == false && b["reasoning_effort"] as? String == "none"
    }
    private func client(_ s: StubServer) -> LocalModelClient {
        LocalModelClient(baseURL: s.baseURL, timeout: 5, session: s.session).withoutRealDeadline()
    }
    private func bodies(_ s: StubServer) -> [[String: Any]] {
        s.recorded.filter { $0.path == "/v1/chat/completions" }.map { body($0.body) }
    }

    @Test func thinkingIsTurnedOffForTheQwenModelsThatThink() async throws {
        for (model, wanted) in [("mlx-community/Qwen4-35B-A3B-4bit-text", true), ("qwen3:4b", true), ("Qwen3.8-27B", true), ("qwen-4-9b", true),
                                ("qwen2.5-coder-3b-instruct", false), ("gemma-4-26b", false)] {
            let server = StubServer()
            server.route("/v1/chat/completions") { _, _ in .init(status: 200, body: Self.answer) }
            let c = client(server)
            try await BuiltInLoad.userAsked {
                _ = try await c.chatStream(model: model, messages: [["role": "user", "content": "Hi"]], tools: nil, maxTokens: 50) { _ in }
                _ = try await c.chat(model: model, messages: [ChatMessage(role: "user", content: "Hi")], maxTokens: 50)
            }
            #expect(bodies(server).map(off) == [wanted, wanted], "\(model)")
        }
    }

    @Test func aServerThatRefusesTheFieldIsAskedWithoutIt() async throws {
        let server = StubServer()
        server.route("/v1/chat/completions") { _, b in
            self.body(b)["chat_template_kwargs"] != nil ? .init(status: 400, body: Data("{}".utf8)) : .init(status: 200, body: Self.answer)
        }
        let engine = ServerChatEngine(client: client(server), model: "qwen4", kind: .custom)
        let turn = try await BuiltInLoad.userAsked { try await engine.turn([.user("Hi")], tools: OwlTools.specs([.getLines]), toolbox: nil, maxTokens: 50) { _ in } }
        #expect(turn == .answer("Hi."))
        #expect(bodies(server).map(off) == [true, false])
        #expect(bodies(server).allSatisfy { $0["tools"] != nil }, "the tools stay")

        let c = client(server)
        let r = try await BuiltInLoad.userAsked {
            try await c.chat(model: "qwen4", messages: [ChatMessage(role: "user", content: "Hi")], maxTokens: 50, jsonSchema: ["type": "object"])
        }
        #expect(r.content == "Hi.")
        #expect(bodies(server).last?["response_format"] != nil, "the schema stays")
    }
}
