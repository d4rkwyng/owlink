import Foundation
import Testing
import CedricCore
@testable import CedricAI

/// Automatic uses the model the server already has in memory. Naming one that isn't there makes LM Studio, Ollama and
/// mlx-serve load it, which takes minutes and can push out the one in use.
@Suite(.userAsked, .timely, .timeLimit(.minutes(5))) struct LoadedModelPickTests {
    static let big = "ddalcu/Qwen4-35B-A3B-MLX-Serve-8bit", small = "qwen2.5-coder-3b-instruct"

    /// Each kind of server with `loaded` in memory, the way that server says so.
    enum Kind: CaseIterable { case mlxServe, lmStudio, ollama }
    static func serve(_ kind: Kind, on server: StubServer, _ ids: [String], loaded: Set<String>) {
        switch kind {
        case .mlxServe:
            server.json("/v1/models", ["data": ids.map { ["id": $0, "loaded": loaded.contains($0), "capabilities": ["chat"]] as [String: Any] }])
        case .lmStudio:
            server.json("/v1/models", ["data": ids.map { ["id": $0] }])
            server.json("/api/v0/models", ["data": ids.map { ["id": $0, "type": "llm", "state": loaded.contains($0) ? "loaded" : "not-loaded"] }])
        case .ollama:
            server.json("/v1/models", ["data": ids.map { ["id": $0] }])
            server.json("/api/tags", ["models": ids.map { ["model": $0] }])
            server.json("/api/ps", ["models": loaded.map { ["model": $0] }])
        }
    }
    static func settings(_ server: StubServer, model: String? = nil) -> LocalAISettings {
        var s = LocalAISettings(enabled: true)
        s.selectBackend(.custom)
        s.baseURL = server.baseURL
        s.model = model
        s.timeout = 120
        return s
    }
    static func asked(_ server: StubServer) -> [String] {
        server.recorded.filter { $0.path == "/v1/chat/completions" }.compactMap {
            ($0.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["model"] as? String
        }
    }
    static let context = OwlContext(fileName: "a.swift", language: "swift", text: String(repeating: "let a = 1 // a line\n", count: 20),
                                    textStart: 0, visibleRange: NSRange(location: 0, length: 400), selection: nil, documentID: UUID(),
                                    editGeneration: 1, isWholeDocument: true)

    @Test(arguments: Kind.allCases) func theLoadedModelIsPickedOverASmallOneThatIsNot(_ kind: Kind) async throws {
        let server = StubServer()
        Self.serve(kind, on: server, [Self.small, Self.big], loaded: [Self.big])
        let engine = try #require(await OwlChatEngines.make(settings: Self.settings(server), session: server.session) as? ServerChatEngine)
        #expect(engine.model == Self.big)
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        #expect(await client.testConnection().suggested?.id == Self.big, "Settings suggests the same one")
        #expect(await !OwlChatEngines.needsModelChoice(settings: Self.settings(server), session: server.session))
    }

    @Test func aChosenModelIsKept() async throws {
        let server = StubServer()
        Self.serve(.mlxServe, on: server, [Self.small, Self.big], loaded: [Self.big])
        let s = Self.settings(server, model: Self.small)
        let engine = try #require(await OwlChatEngines.make(settings: s, session: server.session) as? ServerChatEngine)
        #expect(engine.model == Self.small)
        #expect(await OwlChatEngines.isCurrent(engine, settings: s, session: server.session, timeout: 600))
    }

    @Test func amongLoadedModelsASmallQwenThenAnyQwenThenTheFirst() {
        func m(_ id: String, _ loaded: Bool = true, type: String? = nil) -> LocalModelInfo {
            LocalModelInfo(id: id, type: type, state: loaded ? "loaded" : "not-loaded")
        }
        #expect(ModelPicker.pick([m("gemma-3-12b"), m(Self.big), m("qwen3-4b"), m(Self.small, false)])?.id == "qwen3-4b")
        #expect(ModelPicker.pick([m("gemma-3-12b"), m(Self.big), m(Self.small, false)])?.id == Self.big)
        #expect(ModelPicker.pick([m("gemma-3-12b"), m(Self.small, false)])?.id == "gemma-3-12b")
        #expect(ModelPicker.pick([m("nomic-embed-text"), m(Self.small, false)])?.id == Self.small, "an embedding model can't answer")
        #expect(ModelPicker.pick([m(Self.big, false), m(Self.small, false)])?.id == Self.small, "nothing loaded: a small one, as before")
        #expect(ModelPicker.pick([m(Self.big, false)]) == nil, "never loads a big one")
    }

    /// In memory, but not a model that chats: Ollama names a BERT family, mlx-serve leaves "chat" out.
    @Test func aLoadedModelThatCannotChatIsNotPicked() async throws {
        let ollama = StubServer()
        ollama.json("/v1/models", ["data": [["id": "bge-m3:latest"], ["id": Self.small]]])
        ollama.json("/api/tags", ["models": [["model": "bge-m3:latest"]]])
        ollama.json("/api/ps", ["models": [["model": "bge-m3:latest", "details": ["family": "bert"]]]])
        let mlx = StubServer()
        mlx.json("/v1/models", ["data": [["id": "bge-m3", "loaded": true, "capabilities": ["embeddings"]], ["id": Self.small, "loaded": false]]])
        for server in [ollama, mlx] {
            let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
            #expect(ModelPicker.pick(try await client.listModels())?.id == Self.small)
        }
    }

    /// The Mac keeps the chat engine between questions; the server may have changed models since.
    @Test func aKeptEngineIsCheckedAgainstWhatIsLoadedNow() async throws {
        let server = StubServer()
        Self.serve(.mlxServe, on: server, [Self.small, Self.big], loaded: [Self.big])
        let s = Self.settings(server)
        let engine = try #require(await OwlChatEngines.make(settings: s, session: server.session))
        #expect(await OwlChatEngines.isCurrent(engine, settings: s, session: server.session, timeout: 600))
        Self.serve(.mlxServe, on: server, [Self.small, Self.big], loaded: [Self.small])
        #expect(await !OwlChatEngines.isCurrent(engine, settings: s, session: server.session, timeout: 600))
        server.json("/v1/models", [:], status: 500)
        #expect(await OwlChatEngines.isCurrent(engine, settings: s, session: server.session, timeout: 600), "no answer says nothing about the model")
    }

    /// Ollama drops an idle model after five minutes: the next hint check must not bring a big one back.
    @Test func hintsNeverReloadABigModelThatWasUnloaded() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", ["choices": [["message": ["content": #"{"hints":[]}"#]]]])
        Self.serve(.mlxServe, on: server, [Self.big, "gemma-3-12b"], loaded: [Self.big])
        let p = try #require(await LocalAIOwl.makeProvider(settings: Self.settings(server), session: server.session) as? LocalModelHintProvider)
        _ = try await p.requestHints(for: Self.context)
        #expect(Self.asked(server) == [Self.big])
        Self.serve(.mlxServe, on: server, [Self.big, "gemma-3-12b"], loaded: ["gemma-3-12b"])
        _ = try await p.requestHints(for: Self.context)
        #expect(Self.asked(server) == [Self.big, "gemma-3-12b"], "the one loaded now")
        Self.serve(.mlxServe, on: server, [Self.big, "gemma-3-12b"], loaded: [])
        await #expect(throws: LocalAIError.http(404)) { try await p.requestHints(for: Self.context) }
        #expect(Self.asked(server).count == 2, "nothing was sent, so nothing loads")
    }

    @Test func hintsKeepAChosenModel() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", ["choices": [["message": ["content": #"{"hints":[]}"#]]]])
        Self.serve(.mlxServe, on: server, [Self.small, Self.big], loaded: [Self.big])
        let p = try #require(await LocalAIOwl.makeProvider(settings: Self.settings(server, model: Self.small), session: server.session) as? LocalModelHintProvider)
        _ = try await p.requestHints(for: Self.context)
        #expect(Self.asked(server) == [Self.small])
    }

    /// The model first picked was deleted from the server: what counts is whether it has one to pick now.
    @Test func automaticChecksComeBackWithAnotherModel() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", [:], status: 404)
        Self.serve(.mlxServe, on: server, [Self.big], loaded: [Self.big])
        let p = try #require(await LocalAIOwl.makeProvider(settings: Self.settings(server), session: server.session) as? LocalModelHintProvider)
        await #expect(throws: LocalAIError.http(404)) { try await p.requestHints(for: Self.context) }
        Self.serve(.mlxServe, on: server, [Self.small], loaded: [])
        #expect(!p.allowsAutomaticRequests, "not before the server's list was looked at")
        for _ in 0..<200 where !p.allowsAutomaticRequests { try await Task.sleep(for: .milliseconds(10)) }
        #expect(p.allowsAutomaticRequests)
    }
}
