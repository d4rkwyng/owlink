import Combine
import XCTest
import CedricCore
import CedricAI

@MainActor
final class AskChunkedReviewTests: XCTestCase {
    func testTypingDotsCycleThroughAllThree() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(AskTypingDots.activeDot(at: start), 0)
        XCTAssertEqual(AskTypingDots.activeDot(at: start.addingTimeInterval(0.35)), 1)
        XCTAssertEqual(AskTypingDots.activeDot(at: start.addingTimeInterval(0.65)), 2)
        XCTAssertEqual(AskTypingDots.activeDot(at: start.addingTimeInterval(0.95)), 0)
    }

    func testWholeDocumentReviewShowsProgressAndMergedAnswer() async throws {
        let text = (1...2000).map { "Line \($0): some text in this document" }.joined(separator: "\n")
        let snap = OwlDocumentSnapshot(text: text, generation: 0)
        let engine = FakeChatEngine(delay: 0.001)
        let question = "What does this document say?"
        let model = AskCedricModel(fileName: nil, language: .plain)
        model.makeSnapshot = { snap }
        model.settingsProvider = { .default }
        model.makeEngine = { _ in engine }
        await model.prepare()
        model.selectScope(.wholeDocument)

        let tools = OwlToolGate.bundled().allowsTools(engine.scoreKey)
        let context = try XCTUnwrap(OwlChatRequest.documentContext(snap, scope: .wholeDocument,
                                                                    engineBudget: engine.contextBudget, history: [],
                                                                    question: question, action: nil, tools: tools,
                                                                    server: engine.usesServer, prose: true))
        let request = OwlChatRequest(question: question, action: nil, context: context, snapshot: snap,
                                     useTools: tools, prose: true)
        let plan = try XCTUnwrap(OwlChunkedReviewRunner.plan(request, engine: engine))
        XCTAssertGreaterThan(plan.parts.count, 1)

        var progress: [String] = []
        let subscription = model.$reviewProgress.compactMap { $0 }.sink { progress.append($0) }
        let finished = expectation(description: "review finishes")
        let completion = model.$running.dropFirst().filter { !$0 }.sink { _ in finished.fulfill() }
        model.ask(question)
        await fulfillment(of: [finished], timeout: 60)
        withExtendedLifetime((subscription, completion)) {}

        XCTAssertFalse(progress.isEmpty)
        // It says how far it is, as on the Mac (fable-08c).
        let first = try XCTUnwrap(plan.parts.first), last = try XCTUnwrap(plan.parts.last)
        XCTAssertEqual(progress.first, String(localized: "Reading lines \(first.first)–\(first.last) of \(plan.totalLines)…"))
        XCTAssertTrue(progress.contains(String(localized: "Reading lines \(last.first)–\(last.last) of \(plan.totalLines)…")), "\(progress)")
        XCTAssertTrue(progress.allSatisfy { !$0.localizedCaseInsensitiveContains("part") })
        XCTAssertEqual(model.entries.last?.role, .owl)
        let answer = try XCTUnwrap(model.entries.last?.text)
        XCTAssertFalse(answer.isEmpty)
        XCTAssertFalse(answer.localizedCaseInsensitiveContains("part 1 of"))
        XCTAssertFalse(answer.contains("Part 1 (lines"))
        // astra-165: the parts' own notes are kept with it, to open under the answer.
        let sections = try XCTUnwrap(model.entries.last?.sections)
        XCTAssertEqual(sections.count, plan.parts.count)
        XCTAssertEqual(sections.first?.first, 1)
    }

    func testStopBeforeFirstPartShowsStoppedNote() async throws {
        let text = (1...2000).map { "Line \($0): some text in this document" }.joined(separator: "\n")
        let model = AskCedricModel(fileName: nil, language: .plain)
        model.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 0) }
        model.settingsProvider = { .default }
        let started = expectation(description: "engine requested")
        model.makeEngine = { _ in
            started.fulfill()
            try? await Task.sleep(for: .seconds(10))
            return FakeChatEngine(delay: 0)
        }
        model.refreshScope()
        model.selectScope(.wholeDocument)
        model.ask("What does this document say?")
        let finished = expectation(description: "stopped review finishes")
        let completion = model.$running.dropFirst().filter { !$0 }.sink { _ in finished.fulfill() }
        await fulfillment(of: [started], timeout: 5)
        model.stop()
        await fulfillment(of: [finished], timeout: 5)
        withExtendedLifetime(completion) {}
        XCTAssertEqual(model.entries.last?.role, .note)
        XCTAssertEqual(model.entries.last?.text, String(localized: "Stopped."))
        XCTAssertNil(model.reviewProgress)
    }

    /// FIX (fable-08b on iOS): a review of more passes than are made in one go started without a word. It asks first;
    /// Cancel and Stop send nothing, and Continue says which lines were left out.
    func testAVeryLongReviewAsksFirstAndSaysWhatItLeftOut() async throws {
        let text = (1...2000).map { "Line \($0): some text in this document" }.joined(separator: "\n")
        for (go, stops) in [(false, false), (false, true), (true, false)] {
            let model = AskCedricModel(fileName: nil, language: .plain)
            model.maxReviewParts = 1
            model.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 0) }
            model.settingsProvider = { .default }
            model.makeEngine = { _ in FakeChatEngine(delay: 0.001) }
            await model.prepare()
            model.selectScope(.wholeDocument)
            var parts = 0
            let progress = model.$reviewProgress.compactMap { $0 }.sink { _ in parts += 1 }
            let asked = expectation(description: "asked")
            let question = model.$passesConfirmation.compactMap { $0 }.sink { _ in asked.fulfill() }
            let finished = expectation(description: "finished")
            let completion = model.$running.dropFirst().filter { !$0 }.sink { _ in finished.fulfill() }
            model.ask("What does this document say?")
            await fulfillment(of: [asked], timeout: 20)
            XCTAssertEqual(parts, 0, "nothing is sent before the answer")
            XCTAssertTrue(model.passesConfirmation?.contains("will not be reviewed") == true, model.passesConfirmation ?? "nil")
            if stops { model.stop() } else { model.answerPassesConfirmation(go) }
            await fulfillment(of: [finished], timeout: 60)
            withExtendedLifetime((progress, question, completion)) {}
            XCTAssertNil(model.passesConfirmation)
            let last = try XCTUnwrap(model.entries.last)
            if go {
                XCTAssertEqual(last.role, .owl)
                XCTAssertTrue(last.text.contains("2000") && last.text.contains("not reviewed"), last.text)
            } else {
                XCTAssertEqual(last.role, .note)
                XCTAssertEqual(parts, 0, "nothing was sent")
            }
        }
    }

    /// The user presses Stop just as the combined answer arrives.
    private struct StoppedAtTheEnd: OwlChatEngine {
        let stop: @MainActor @Sendable () -> Void
        let fake = FakeChatEngine(delay: 0)
        var title: String { fake.title }
        var scoreKey: String { fake.scoreKey }
        var contextBudget: Int { fake.contextBudget }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            let combining = messages.contains { if case .user(let s) = $0 { return s.contains(OwlChunkedReviewRunner.notesLabel) }; return false }
            guard combining else {
                return try await fake.turn(messages, tools: tools, toolbox: toolbox, maxTokens: maxTokens, onText: onText)
            }
            // The main thread is busy with that press while the answer goes back, so the review ends uncancelled
            // and only what shows it can notice.
            await withCheckedContinuation { (pressing: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async {
                    pressing.resume()
                    Thread.sleep(forTimeInterval: 0.5)
                    MainActor.assumeIsolated { stop() }
                }
            }
            return .answer("The combined answer.")
        }
    }

    /// FIX (astra-813): Stop at the very end still showed the combined answer as finished.
    func testStopAsTheCombinedAnswerArrivesDoesNotShowItAsFinished() async throws {
        let text = (1...2000).map { "Line \($0): some text in this document" }.joined(separator: "\n")
        let model = AskCedricModel(fileName: nil, language: .plain)
        model.makeSnapshot = { OwlDocumentSnapshot(text: text, generation: 0) }
        model.settingsProvider = { .default }
        model.makeEngine = { _ in StoppedAtTheEnd(stop: { [weak model] in model?.stop() }) }
        await model.prepare()
        model.selectScope(.wholeDocument)
        let finished = expectation(description: "finished")
        let completion = model.$running.dropFirst().filter { !$0 }.sink { _ in finished.fulfill() }
        model.ask("What does this document say?")
        await fulfillment(of: [finished], timeout: 60)
        withExtendedLifetime(completion) {}
        let last = try XCTUnwrap(model.entries.last)
        XCTAssertFalse(last.text.contains("The combined answer."), last.text)
        XCTAssertTrue(last.text.contains(String(localized: "Stopped.")), last.text)
        XCTAssertFalse(last.sections.isEmpty, "the parts' notes stay")
    }
}
