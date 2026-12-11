import XCTest
import CedricCore
import CedricAI

/// Round 1 asks for a tool, then lets a test change the saved settings; counts the turns it was asked.
private actor ToolThenAnswerEngine: OwlChatEngine {
    nonisolated let title = "Tool round engine"
    nonisolated let scoreKey: String
    nonisolated let contextBudget = 6_000
    private var turns = 0
    private let afterFirst: @Sendable () -> Void
    init(scoreKey: String, afterFirst: @escaping @Sendable () -> Void) { self.scoreKey = scoreKey; self.afterFirst = afterFirst }

    func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
              onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        turns += 1
        if turns == 1 {
            afterFirst()
            return .toolCalls([OwlToolCall(id: "c1", name: "get_lines", arguments: .object(["start": .number(1), "end": .number(1)]))])
        }
        onText("Done.")
        return .answer("Done.")
    }

    func turnCount() -> Int { turns }
}

private final class Saved: @unchecked Sendable {
    private let lock = NSLock()
    private var s: LocalAISettings?
    init(_ s: LocalAISettings?) { self.s = s }
    var value: LocalAISettings? { get { lock.withLock { s } } set { lock.withLock { s = newValue } } }
}

/// astra-833 (iOS): the Ask tool loop sends again each round; the AI turned off, or the saved server moved, between rounds
/// must stop it before the next send.
@MainActor
final class AskGateTests: XCTestCase {
    private func run(_ change: @escaping @Sendable (Saved) -> Void, duringEngine: (@Sendable (Saved) -> Void)? = nil) async throws -> (turns: Int, m: AskCedricModel) {
        let gate = OwlToolGate.bundled()
        let key = try XCTUnwrap(gate.scores.keys.first(where: { gate.allowsTools($0) }))
        let a = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://studio.local:1234/v1")!, model: "m")
        let saved = Saved(a)
        let engine = ToolThenAnswerEngine(scoreKey: key, afterFirst: { change(saved) })
        let text = "Some notes.\nA second line.\n"
        let m = AskCedricModel(fileName: "notes.md", language: .markdown)
        m.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 1, fileName: "notes.md", language: "markdown") }
        m.documentNow = {
            AskCedricModel.DocumentNow(text: text as NSString, generation: 1, readOnly: false, large: false, lines: LineIndex(text as NSString))
        }
        m.settingsProvider = { saved.value }
        m.makeEngine = { _ in duringEngine?(saved); return engine }
        m.ask("What does line 1 say?")
        let deadline = Date().addingTimeInterval(10)
        while m.running, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(100))
        return (await engine.turnCount(), m)
    }

    func testTurningTheAIOffBetweenToolRoundsSendsNothingMore() async throws {
        let (turns, m) = try await run { $0.value = nil }
        XCTAssertEqual(turns, 1, "round 2 was sent after the AI was turned off")
        XCTAssertTrue(m.entries.contains { $0.text.hasPrefix("Stopped:") }, "\(m.entries.map(\.text))")
    }

    func testMovingTheSavedServerBetweenToolRoundsSendsNothingMore() async throws {
        let (turns, m) = try await run {
            $0.value = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://other.local:1234/v1")!, model: "m")
        }
        XCTAssertEqual(turns, 1, "round 2 was sent to the old server after the address moved")
        XCTAssertTrue(m.entries.contains { $0.text.hasPrefix("Stopped:") }, "\(m.entries.map(\.text))")
    }

    /// G70-2: the server moves while the engine is being made (its model list is asked for); the gate must see it.
    func testMovingTheSavedServerWhileTheEngineIsMadeStopsTheTurnBeforeItSends() async throws {
        let (turns, m) = try await run({ _ in }, duringEngine: {
            $0.value = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://other.local:1234/v1")!, model: "m")
        })
        XCTAssertEqual(turns, 0, "the turn was sent after the address moved during the engine's creation")
        XCTAssertTrue(m.entries.contains { $0.text.hasPrefix("Stopped:") }, "\(m.entries.map(\.text))")
    }

    /// The script check makes its engine before `begin`: a server move (A→B) while that engine is made must stop the turn
    /// as on the ordinary path. Nothing goes to A, whose engine was made, unchecked.
    func testMovingTheSavedServerWhileTheScriptCheckEngineIsMadeStopsTheTurnBeforeItSends() async throws {
        let gate = OwlToolGate.bundled()
        let key = try XCTUnwrap(gate.scores.keys.first(where: { gate.allowsTools($0) }))
        let a = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://studio.local:1234/v1")!, model: "m")
        let b = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://other.local:1234/v1")!, model: "m")
        let saved = Saved(a)
        let madeFor = Saved(nil)
        let engine = ToolThenAnswerEngine(scoreKey: key, afterFirst: {})
        let text = "#!/bin/sh\necho hello\nls -la\n"
        let m = AskCedricModel(fileName: "install.sh", language: .shell)
        m.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 1, fileName: "install.sh", language: Language.shell.rawValue) }
        m.documentNow = {
            AskCedricModel.DocumentNow(text: text as NSString, generation: 1, readOnly: false, large: false, lines: LineIndex(text as NSString))
        }
        m.settingsProvider = { saved.value }
        m.makeEngine = { s in madeFor.value = s; saved.value = b; return engine }
        XCTAssertTrue(m.canCheckScript)
        m.quickAction(.scriptSafety)
        try? await Task.sleep(for: .milliseconds(10))
        let deadline = Date().addingTimeInterval(10)
        while m.running, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(madeFor.value?.baseURL, a.baseURL, "the engine was made for A")
        let turns = await engine.turnCount()
        XCTAssertEqual(turns, 0, "the script check sent to A after the saved server moved to B while its engine was made")
        XCTAssertTrue(m.entries.contains { $0.text.hasPrefix("Stopped:") }, "\(m.entries.map(\.text))")
    }
}
