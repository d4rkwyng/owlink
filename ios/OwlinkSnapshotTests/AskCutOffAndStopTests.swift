import XCTest
import CedricCore
import CedricAI

/// Ask Cedric on iPhone and iPad: an answer cut off mid-stream is no answer but keeps the text that showed (marked);
/// Stop keeps what showed; an answer whose server moved while it was coming is not shown; other failures show the error alone.
private final class ScriptedEngine: OwlChatEngine, @unchecked Sendable {
    enum Ending { case cutOff, http500, serverError, atLimit, waitForever, answer(String) }
    let destination: String
    let title = "Scripted"
    let scoreKey = "fake"
    let contextBudget = 6_000
    let ending: Ending
    var usesServer: Bool { OwlChatDestination.isServer(destination) }
    var beforeEnding: @Sendable () -> Void = {}
    init(destination: String, ending: Ending) { self.destination = destination; self.ending = ending }
    func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
              onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        if case .answer(let a) = ending { beforeEnding(); return .answer(a) }
        onText("Half of the answer.")
        switch ending {
        case .cutOff: throw LocalAIError.cutOff
        case .http500: throw LocalAIError.http(500)
        case .serverError: throw LocalAIError.serverError("out of memory")
        case .atLimit: throw LocalAIError.cutAtLimit
        default:
            while true { try await Task.sleep(for: .milliseconds(20)) }   // until Stop cancels it
        }
    }
}

@MainActor
final class AskCutOffAndStopTests: XCTestCase {
    private func server(_ port: Int) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://192.168.1.5:\(port)/v1")!, model: "m")
    }

    private func model(_ current: Box, engine: @escaping () -> ScriptedEngine) -> AskCedricModel {
        let m = AskCedricModel(fileName: "notes.md", language: .markdown)
        m.makeSnapshot = { OwlDocumentSnapshot(text: "Some notes.\nA second line.\n", generation: 1, fileName: "notes.md", language: "markdown") }
        m.settingsProvider = { current.value }
        m.makeEngine = { _ in engine() }
        return m
    }

    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var v: LocalAISettings
        init(_ v: LocalAISettings) { self.v = v }
        var value: LocalAISettings { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
    }

    private func wait(_ what: String, _ cond: () -> Bool) async {
        for _ in 0..<200 where !cond() { try? await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertTrue(cond(), what)
    }

    func testACutOffAnswerKeepsItsTextAsANoteAndIsNoAnswer() async {
        let a = Box(server(1234))
        let m = model(a) { ScriptedEngine(destination: OwlChatDestination.of(self.server(1234)), ending: .cutOff) }
        m.ask("Q")
        await m.task?.value
        let last = m.entries.last
        XCTAssertEqual(last?.role, .note, "a cut-off answer was shown as an answer")
        XCTAssertEqual(last?.text, "Half of the answer. (The answer was cut off before it finished.)")
        XCTAssertTrue(last?.cards.isEmpty ?? true)
    }

    /// astra-865: nothing told VoiceOver that an answer had come, or that there is none.
    func testVoiceOverHearsTheAnswerOrWhyThereIsNoneOnce() async {
        let a = Box(server(1234)), to = OwlChatDestination.of(a.value)
        for (ending, expected) in [(ScriptedEngine.Ending.answer("Two lines of notes."), "Two lines of notes."),
                                   (.http500, nil), (.cutOff, "Half of the answer. (The answer was cut off before it finished.)")] {
            let m = model(a) { ScriptedEngine(destination: to, ending: ending) }
            var said: [String] = []
            m.announce = { said.append($0) }
            m.ask("Q")
            await m.task?.value
            XCTAssertEqual(said, [], "Ask Cedric is closed")
            m.askIsVisible = { true }
            m.ask("Q")
            await m.task?.value
            XCTAssertEqual(said, [expected ?? m.entries.last?.text ?? ""])
            XCTAssertFalse(said.first?.isEmpty ?? true)
        }
    }

    func testAServerErrorAfterTextKeepsTheTextAndShowsTheServersMessage() async {
        let a = Box(server(1234))
        let m = model(a) { ScriptedEngine(destination: OwlChatDestination.of(self.server(1234)), ending: .serverError) }
        m.ask("Q")
        await m.task?.value
        XCTAssertEqual(m.entries.last?.role, .note)
        XCTAssertEqual(m.entries.last?.text, "Half of the answer. (The AI server reported an error: out of memory)")
    }

    func testAnAnswerStoppedAtTheLimitKeepsTheTextMarked() async {
        let a = Box(server(1234))
        let m = model(a) { ScriptedEngine(destination: OwlChatDestination.of(self.server(1234)), ending: .atLimit) }
        m.ask("Q")
        await m.task?.value
        XCTAssertEqual(m.entries.last?.role, .note)
        XCTAssertEqual(m.entries.last?.text, "Half of the answer. (The answer was cut off at the model’s length limit.)")
    }

    func testStopKeepsTheTextThatAlreadyShowed() async {
        let a = Box(server(1234))
        let m = model(a) { ScriptedEngine(destination: OwlChatDestination.of(self.server(1234)), ending: .waitForever) }
        m.ask("Q")
        await wait("the first words showed", { m.entries.last?.text.hasPrefix("Half of the") == true })
        m.stop()
        await m.task?.value
        XCTAssertEqual(m.entries.last?.text, "Half of the answer. (Stopped.)", "Stop threw away the text already shown")
    }

    func testGuardAnotherFailureShowsTheErrorAlone() async {
        let a = Box(server(1234))
        let m = model(a) { ScriptedEngine(destination: OwlChatDestination.of(self.server(1234)), ending: .http500) }
        m.ask("Q")
        await m.task?.value
        XCTAssertEqual(m.entries.last?.text, "The AI server answered with an error (500).")
    }

    func testAnAnswerFromTheOldServerIsNotShownAfterTheServerMoved() async {
        let a = Box(server(1234))
        let moved = server(4321)
        let m = model(a) {
            let e = ScriptedEngine(destination: OwlChatDestination.of(self.server(1234)), ending: .answer("Answer from the old server."))
            e.beforeEnding = { a.value = moved }   // the saved server moves while the answer is coming
            return e
        }
        m.ask("Q")
        await m.task?.value
        let last = m.entries.last
        XCTAssertEqual(last?.role, .note)
        XCTAssertFalse(last?.text.contains("Answer from the old server.") ?? false, "the old server's answer was shown: \(last?.text ?? "")")
        XCTAssertTrue(last?.text.hasPrefix("Stopped:") ?? false, last?.text ?? "")
    }

    func testGuardAnAnswerIsShownWhenNothingMoved() async {
        let a = Box(server(1234))
        let m = model(a) { ScriptedEngine(destination: OwlChatDestination.of(self.server(1234)), ending: .answer("Fine.")) }
        m.ask("Q")
        await m.task?.value
        XCTAssertEqual(m.entries.last?.role, .owl)
        XCTAssertEqual(m.entries.last?.text, "Fine.")
    }
}
