import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// An automatic AI send decides "allowed?" and then sends later; each gap between the
/// last look and the POST must ask again (astra-632, astra-664, astra-293). One fixture:
/// a stub server that records every POST, and a switch the test flips between the
/// last gate look and the POST (inside the name lookup, or after the first POST).
@Suite(.userAsked) struct SendGateTimingTests {
    private final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var on = true
        var isOn: Bool { lock.withLock { on } }
        func turnOff() { lock.withLock { on = false } }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var seen: [Bool] = []
        func hit() { lock.withLock { n += 1 } }
        func sawGate(_ allowed: Bool) { lock.withLock { seen.append(allowed) } }
        var count: Int { lock.withLock { n } }
        var gateAnswers: [Bool] { lock.withLock { seen } }
    }

    /// A client whose name lookup runs `duringLookup` (the window between the last gate look and the POST).
    private func client(_ server: StubServer, duringLookup: @escaping @Sendable () -> Void = {}) -> LocalModelClient {
        var c = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        c.resolver = { _ in duringLookup(); return ["127.0.0.1"] }
        return c
    }

    private func posts(_ server: StubServer) -> Int {
        server.recorded.filter { $0.path == "/v1/chat/completions" }.count
    }

    private let schema: [String: Any] = ["type": "object", "properties": [:]]
    private let messages = [ChatMessage(role: "user", content: "Some prose the user wrote.")]

    // MARK: astra-664: the gate is asked again after the name lookup, for every automatic path

    @Test func hintPostIsNotSentWhenTheGateClosesDuringTheNameLookup() async {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let sw = Switch()
        let c = client(server, duringLookup: { sw.turnOff() })
        _ = try? await SendGate.$current.withValue(SendGate.Check { sw.isOn }) {
            try await c.chat(model: "m", messages: messages, maxTokens: 10, jsonSchema: schema)
        }
        #expect(posts(server) == 0, "the gate said no during the lookup, yet \(posts(server)) POST(s) went out")
    }

    @Test func streamedPostIsNotSentWhenTheGateClosesDuringTheNameLookup() async {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let sw = Switch()
        let c = client(server, duringLookup: { sw.turnOff() })
        _ = try? await SendGate.$current.withValue(SendGate.Check { sw.isOn }) {
            try await c.chatStream(model: "m", messages: [["role": "user", "content": "prose"]], tools: nil, maxTokens: 10) { _ in }
        }
        #expect(posts(server) == 0, "the gate said no during the lookup, yet \(posts(server)) POST(s) went out")
    }

    @Test func guardHintAndStreamPostsStillGoOutWhenTheGateStaysOpen() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let sw = Switch()
        let c = client(server)
        _ = try await SendGate.$current.withValue(SendGate.Check { sw.isOn }) {
            try await c.chat(model: "m", messages: messages, maxTokens: 10, jsonSchema: schema)
        }
        _ = try? await SendGate.$current.withValue(SendGate.Check { sw.isOn }) {
            try await c.chatStream(model: "m", messages: [["role": "user", "content": "prose"]], tools: nil, maxTokens: 10) { _ in }
        }
        #expect(posts(server) == 2)
    }

    @Test func guardAnAskedForRequestHasNoGateAndIsSent() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let sw = Switch()
        let c = client(server, duringLookup: { sw.turnOff() })   // nothing reads it: no gate installed
        _ = try await c.chat(model: "m", messages: messages, maxTokens: 10, jsonSchema: schema)
        #expect(posts(server) == 1)
    }

    // MARK: astra-805: Quiet that begins and ends during the name lookup

    /// The Quiet epoch: how many times Quiet has begun.
    private final class Epoch: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        func quietBegan() { lock.withLock { n += 1 } }
    }

    /// An automatic request as OwlScheduler.start installs it: its intent, the gate, a consent check that says yes,
    /// and the epoch it began in.
    private func automatic<T>(_ epoch: Epoch, _ body: () async throws -> T) async rethrows -> T {
        let began = epoch.value
        return try await BuiltInLoad.$intent.withValue(.automatic) {
            try await SendGate.$consent.withValue(SendGate.Consent { _ in true }) {
                try await SendGate.$current.withValue(SendGate.Check { true }) {
                    try await SendGate.$sameQuiet.withValue(SendGate.Check { epoch.value == began }) { try await body() }
                }
            }
        }
    }

    @Test func hintPostIsNotSentWhenQuietBeganAndEndedDuringTheNameLookup() async {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let epoch = Epoch()
        // Quiet begins during the lookup and ends again, so the plain gate says yes once more.
        let c = client(server, duringLookup: { epoch.quietBegan() })
        _ = try? await automatic(epoch) {
            try await c.chat(model: "m", messages: messages, maxTokens: 10, jsonSchema: schema)
        }
        #expect(posts(server) == 0, "Quiet began and ended during the lookup, yet \(posts(server)) POST(s) went out")
    }

    @Test func streamedPostIsNotSentWhenQuietBeganAndEndedDuringTheNameLookup() async {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let epoch = Epoch()
        let c = client(server, duringLookup: { epoch.quietBegan() })
        _ = try? await automatic(epoch) {
            try await c.chatStream(model: "m", messages: [["role": "user", "content": "prose"]], tools: nil, maxTokens: 10) { _ in }
        }
        #expect(posts(server) == 0, "Quiet began and ended during the lookup, yet \(posts(server)) POST(s) went out")
    }

    @Test func guardNoQuietMeansExactlyOnePost() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("{}"))
        let epoch = Epoch()
        let c = client(server)
        _ = try await automatic(epoch) {
            try await c.chat(model: "m", messages: messages, maxTokens: 10, jsonSchema: schema)
        }
        #expect(posts(server) == 1)
    }

    // MARK: astra-293: the HTTP 400 retry asks again

    @Test func retryAfter400IsNotSentWhenTheGateClosedAfterTheFirstPost() async {
        let server = StubServer()
        let sw = Switch()
        server.route("/v1/chat/completions") { _, _ in
            sw.turnOff()   // automatic checks are switched off while the first request is in flight
            return StubServer.Response(status: 400, body: Data())
        }
        let c = client(server)
        _ = try? await SendGate.$current.withValue(SendGate.Check { sw.isOn }) {
            try await c.chat(model: "m", messages: messages, maxTokens: 10, jsonSchema: schema)
        }
        #expect(posts(server) == 1, "the retry went out after the gate closed: \(posts(server)) POST(s)")
    }

    @Test func guardRetryAfter400StillGoesWhenNothingChanged() async throws {
        let server = StubServer()
        let sw = Switch()
        let n = Counter()
        server.route("/v1/chat/completions") { _, _ in
            n.hit()
            if n.count == 1 { return StubServer.Response(status: 400, body: Data()) }
            return StubServer.Response(status: 200, body: try! JSONSerialization.data(withJSONObject: chatCompletion("{}")))
        }
        let c = client(server)
        _ = try await SendGate.$current.withValue(SendGate.Check { sw.isOn }) {
            try await c.chat(model: "m", messages: messages, maxTokens: 10, jsonSchema: schema)
        }
        #expect(posts(server) == 2)
    }

    // MARK: astra-632 + 664 for grammar

    private struct GateReadingEngine: OwlChatEngine {
        let counter: Counter
        let beforeAnswer: @Sendable () -> Void
        var contextBudget: Int { 100_000 }
        var title: String { "Gate reading" }
        var scoreKey: String { "gate-reading" }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            counter.hit()
            beforeAnswer()   // the lookup window inside the engine
            counter.sawGate(SendGate.allowed())   // what the client's POST would ask
            return .answer(#"{"issues":[]}"#)
        }
    }

    @Test func grammarCarriesItsGateToTheClientSoThePostAsksAgain() async throws {
        let sw = Switch()
        let n = Counter()
        let engine = GateReadingEngine(counter: n, beforeAnswer: { sw.turnOff() })
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: engine, sendAllowed: { sw.isOn })
        #expect(n.count == 1)
        #expect(n.gateAnswers == [false], "the engine saw the gate: \(n.gateAnswers)")
    }

    @Test func guardGrammarWithNoGateLeavesTheClientUngated() async throws {
        let n = Counter()
        let engine = GateReadingEngine(counter: n, beforeAnswer: {})
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: engine)
        #expect(n.gateAnswers == [true])
    }

    @Test func grammarGateReadsTheCurrentLanguageNotTheOneCapturedAtStart() async throws {
        let send = AutomaticSend()
        send.setGrammarProseOn { true }
        let doc = UUID()
        let kind = Switch()   // on: the file is still a type grammar may check
        let built = send.sendGate(userAsked: false, document: doc, fileAllows: { kind.isOn })
        let gate: @Sendable () -> Bool = { built?() ?? false }
        #expect(gate(), "plain prose: allowed")
        kind.turnOff()        // status bar Language -> JSON, or Save As notes.log
        #expect(!gate(), "the file is no longer a type the grammar pass may check")
        let n = Counter()
        _ = try await AIGrammar.check("This are a sentence with a mistake.", engine: GateReadingEngine(counter: n, beforeAnswer: {}),
                                      sendAllowed: gate)
        #expect(n.count == 0, "the engine was called \(n.count) time(s) for a file that is now excluded")
    }

    @Test func guardGrammarGateWithAnUnchangedFileStillAllows() {
        let send = AutomaticSend()
        send.setGrammarProseOn { true }
        let doc = UUID()
        #expect(send.sendGate(userAsked: false, document: doc, fileAllows: { true })?() == true)
        #expect(send.sendGate(userAsked: false, document: doc)?() == true, "no live check given: as before")
        #expect(send.sendGate(userAsked: true, document: doc, fileAllows: { false }) == nil, "asked for: never gated")
    }
}
