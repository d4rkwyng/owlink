import XCTest
import CedricCore
import CedricAI

/// astra-302 on iOS: a question and its answer are tagged with the destination of the engine that was made for them,
/// not of the settings read when they were added; one whose engine was never made matches no server.
private final class DestinationEngine: OwlChatEngine, @unchecked Sendable {
    let destination: String
    let title = "Destination engine"
    let scoreKey = "fake"
    let contextBudget = 6_000
    var usesServer: Bool { OwlChatDestination.isServer(destination) }
    private let lock = NSLock()
    private var log: [[OwlChatMessage]] = []
    init(destination: String) { self.destination = destination }
    var sent: [[OwlChatMessage]] { lock.withLock { log } }
    func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
              onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        lock.withLock { log.append(messages) }
        return .answer("Answer")
    }
}

@MainActor
final class AskDestinationTests: XCTestCase {
    private func server(_ port: Int) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://192.168.1.5:\(port)/v1")!, model: "m")
    }

    private func model(settings: @escaping () -> LocalAISettings?, make: @escaping (LocalAISettings) async -> (any OwlChatEngine)?) -> AskCedricModel {
        let m = AskCedricModel(fileName: "notes.md", language: .markdown)
        m.makeSnapshot = { OwlDocumentSnapshot(text: "Some notes.\nA second line.\n", generation: 1, fileName: "notes.md", language: "markdown") }
        m.settingsProvider = settings
        m.makeEngine = make
        return m
    }

    private func qa(_ m: AskCedricModel) -> [AskCedricModel.Entry] { m.entries.filter { $0.role == .user || $0.role == .owl } }

    /// The messages between the system prompt and the final question: what earlier conversation went along.
    private func earlier(_ engine: DestinationEngine) -> [OwlChatMessage] {
        guard let last = engine.sent.last else { return [.system("no request")] }
        return Array(last.dropFirst().dropLast())
    }

    /// The settings name server A when the question is added and server B when the engine is made: the question
    /// and answer are B's, and a later Ask at A does not send them.
    func testSettingsChangeBetweenAppendAndMakeTagsTheResolvedServer() async {
        let a = server(1234), b = server(11434)
        var current = a
        let m = model(settings: { current }, make: { DestinationEngine(destination: OwlChatDestination.of($0)) })
        m.ask("First question")
        current = b
        await m.task?.value
        let tags = qa(m).map(\.destination)
        XCTAssertEqual(tags, [OwlChatDestination.of(b), OwlChatDestination.of(b)], "tags after the engine was made for B")
        current = a
        let engineA = DestinationEngine(destination: OwlChatDestination.of(a))
        m.makeEngine = { _ in engineA }
        m.ask("Second question")
        await m.task?.value
        XCTAssertEqual(earlier(engineA), [], "server B's first exchange went to server A")
    }

    /// The engine cannot be made: the pair stays pending and no later Ask at any server sends it.
    func testAFailedMakeLeavesThePairPending() async {
        let a = server(1234)
        let m = model(settings: { a }, make: { _ in nil })
        m.ask("First question")
        await m.task?.value
        XCTAssertFalse(qa(m).contains { $0.destination == OwlChatDestination.of(a) }, "tags: \(qa(m).map(\.destination))")
        let engine = DestinationEngine(destination: OwlChatDestination.of(a))
        m.makeEngine = { _ in engine }
        m.ask("Second question")
        await m.task?.value
        XCTAssertEqual(earlier(engine), [])
    }

    /// The Ask is stopped while the engine is being made: the question stays pending, and no later Ask sends it.
    func testAnAskCancelledBeforeTheEngineIsMadeStaysPending() async {
        let a = server(1234)
        let m = model(settings: { a }, make: { _ in
            try? await Task.sleep(for: .seconds(30))
            return nil
        })
        m.ask("First question")
        m.abandonRunning()
        XCTAssertFalse(qa(m).contains { $0.destination == OwlChatDestination.of(a) }, "tags: \(qa(m).map(\.destination))")
        let engine = DestinationEngine(destination: OwlChatDestination.of(a))
        m.makeEngine = { _ in engine }
        m.ask("Second question")
        await m.task?.value
        XCTAssertEqual(earlier(engine), [])
    }
}
