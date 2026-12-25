import XCTest
import CedricCore
import CedricAI

/// astra-765: an AI hint that comes back after the document was edited is about the text the owl was sent, not the
/// text now. EditorOwl.askAI merged it with the snapshot taken before the await, so a repeated phrase that moved
/// into the old range was edited by "Fix it" in the wrong place. A late answer is dropped.
@MainActor
final class AIHintStaleAfterEditTests: XCTestCase {
    private func suite() -> (UserDefaults, String) {
        let name = "cedric-tests-owl-stale-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private final class NoteLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [String] = []
        var all: [String] { lock.withLock { _all } }
        func add(_ s: String) { lock.withLock { _all.append(s) } }
    }

    private final class Text: @unchecked Sendable {
        private let lock = NSLock()
        private var _text: String, _generation = 1
        init(_ t: String) { _text = t }
        var text: String { lock.withLock { _text } }
        var generation: Int { lock.withLock { _generation } }
        func edit(_ t: String) { lock.withLock { _text = t; _generation += 1 } }
    }

    /// Waits on a gate that cancellation does not open, then answers: a request already on the wire.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var _open = false, _started = false
        var started: Bool { lock.withLock { _started } }
        func start() { lock.withLock { _started = true } }
        var isOpen: Bool { lock.withLock { _open } }
        func open() { lock.withLock { _open = true } }
    }

    private struct LateProvider: OwlHintProvider {
        let gate: Gate
        let range: NSRange
        var name: String { "local:test" }
        func hints(for context: OwlContext) async -> [OwlHint] {
            gate.start()
            while !gate.isOpen { try? await Task.sleep(nanoseconds: 10_000_000) }   // ignores cancellation
            return [OwlHint(id: "ai-late", kind: .fix, title: "Say it plainly", range: range, replacement: "Fixed.", source: "local:test")]
        }
    }

    private func snapshot(_ t: Text) -> EditorOwl.Snapshot {
        let ns = t.text as NSString
        return EditorOwl.Snapshot(text: ns, visible: NSRange(location: 0, length: ns.length), selection: NSRange(location: 0, length: 0),
                                  fileName: nil, language: .plain, generation: t.generation, facts: OwlDocumentFacts())
    }

    private func wait(_ what: String, _ cond: () -> Bool) async {
        for _ in 0..<200 where !cond() { try? await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertTrue(cond(), what)
    }

    private let phrase = "the quick brown fox jumps over the lazy dog"
    private func base() -> String { "\(phrase). " + String(repeating: "Another sentence the user wrote for the owl to read. ", count: 6) }

    private func owl(_ d: UserDefaults) -> EditorOwl {
        LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true).save(to: d)
        LocalAISettings.recordServerConsent(in: d)
        let o = EditorOwl(); o.defaults = d
        return o
    }

    func testAnAnswerAfterAnEditIsDropped() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        let text = Text(base())
        let owl = owl(d)
        let notes = NoteLog(); owl.onNote = { notes.add($0) }
        let gate = Gate()
        // The hint points at the phrase at the start of the text the owl was sent.
        owl.providerOverride = { _ in LateProvider(gate: gate, range: NSRange(location: 0, length: (self.phrase as NSString).length)) }
        owl.askAI({ self.snapshot(text) }, quiet: false)
        await wait("the request started", { gate.started })
        text.edit("Intro. " + base())   // the phrase now sits seven characters later; the old range holds other text
        gate.open()
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(owl.hints.isEmpty, "a hint for the old text was shown: \(owl.hints.map(\.hint.title))")
        XCTAssertEqual(notes.all, ["The text changed while Cedric was looking. Check again."], "the user who asked is told why nothing showed")
        owl.cancel()
    }

    func testAnAutomaticAnswerAfterAnEditIsDroppedWithoutANote() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        let text = Text(base())
        let owl = owl(d)
        let notes = NoteLog(); owl.onNote = { notes.add($0) }
        let gate = Gate()
        owl.providerOverride = { _ in LateProvider(gate: gate, range: NSRange(location: 0, length: (self.phrase as NSString).length)) }
        owl.askAI({ self.snapshot(text) }, quiet: true)
        await wait("the request started", { gate.started })
        text.edit("Intro. " + base())
        gate.open()
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(owl.hints.isEmpty)
        XCTAssertEqual(notes.all, [], "an automatic check says nothing")
        owl.cancel()
    }

    /// astra-766: an answer from a model that is no longer the chosen one was shown.
    func testAnAnswerAfterTheModelChangedIsDropped() async {
        for quiet in [false, true] {
            let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
            let text = Text(base())
            let owl = owl(d)
            let notes = NoteLog(); owl.onNote = { notes.add($0) }
            let gate = Gate()
            owl.providerOverride = { _ in LateProvider(gate: gate, range: NSRange(location: 0, length: (self.phrase as NSString).length)) }
            owl.askAI({ self.snapshot(text) }, quiet: quiet)
            await wait("the request started", { gate.started })
            LocalAISettings(enabled: true, backend: .ollama, model: "other", automaticChecks: true).save(to: d)
            gate.open()
            try? await Task.sleep(nanoseconds: 400_000_000)
            XCTAssertTrue(owl.hints.isEmpty, "quiet \(quiet)")
            XCTAssertEqual(notes.all, quiet ? [] : ["Your AI settings changed while Cedric was looking. Check again."])
            owl.cancel()
        }
    }

    /// Says whether the task it ran in was cancelled.
    private struct CancelWatch: OwlHintProvider {
        let gate: Gate, cancelled: NoteLog
        var name: String { "local:test" }
        func hints(for context: OwlContext) async -> [OwlHint] {
            gate.start()
            while !gate.isOpen, !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000) }
            if Task.isCancelled { cancelled.add("cancelled") }
            return []
        }
    }

    /// astra-769: an automatic request went on after the document grew past the auto-review cap.
    func testAnAutomaticRequestStopsWhenTheDocumentGrowsPastTheCap() async {
        for quiet in [true, false] {
            let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
            let text = Text(base())
            let owl = owl(d)
            let gate = Gate(), log = NoteLog()
            owl.providerOverride = { _ in CancelWatch(gate: gate, cancelled: log) }
            owl.askAI({ self.snapshot(text) }, quiet: quiet)
            await wait("the request started", { gate.started })
            owl.schedule { var s = self.snapshot(text); s.autoReviewCapped = true; return s }
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            XCTAssertEqual(log.all, quiet ? ["cancelled"] : [], "one the user asked for goes on")
            gate.open()
            owl.cancel()
        }
    }

    /// astra-769: and after Owlink stopped being the app in front.
    func testAnAutomaticRequestStopsWhenOwlinkIsNoLongerInFront() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("owl-front-\(UUID().uuidString).txt")
        try Data(base().utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        for quiet in [true, false] {
            let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
            let doc = TextDocument(fileURL: url)
            let opened = await doc.open()
            XCTAssertTrue(opened)
            let editor = EditorViewController(document: doc, readModeOnOpen: false)
            editor.loadViewIfNeeded()
            LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true).save(to: d)
            LocalAISettings.recordServerConsent(in: d)
            editor.owl.defaults = d
            let text = Text(base()), gate = Gate(), log = NoteLog()
            editor.owl.providerOverride = { _ in CancelWatch(gate: gate, cancelled: log) }
            editor.owl.askAI({ self.snapshot(text) }, quiet: quiet)
            await wait("the request started", { gate.started })
            editor.resignedActive()
            try? await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(log.all, quiet ? ["cancelled"] : [], "one the user asked for goes on")
            gate.open()
            editor.owl.cancel()
            _ = await doc.close()
        }
    }

    func testGuardAnAnswerForTheSameTextIsShown() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        let text = Text(base())
        let owl = owl(d)
        let gate = Gate()
        owl.providerOverride = { _ in LateProvider(gate: gate, range: NSRange(location: 0, length: (self.phrase as NSString).length)) }
        owl.askAI({ self.snapshot(text) }, quiet: false)
        await wait("the request started", { gate.started })
        gate.open()
        await wait("the hint is shown", { !owl.hints.isEmpty })
        XCTAssertEqual(owl.hints.first?.hint.id, "ai-late")
        owl.cancel()
    }

    private struct FailingProvider: OwlHintProvider {
        var name: String { "local:test" }
        func hints(for context: OwlContext) async -> [OwlHint] { [] }
        func checkedHints(for context: OwlContext) async throws -> [OwlHint] { throw LocalAIError.http(500) }
    }

    /// astra-680: with no engine, "Cedric is looking…" showed and then a note that there is none.
    func testCedricIsOnlyLookingWithAnEngine() async {
        for ready in [true, false] {
            let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
            let text = Text(base())
            let owl = owl(d)
            let log = NoteLog(); owl.onNote = { _ in log.add("note") }; owl.onLooking = { log.add("looking") }
            if ready { owl.providerOverride = { _ in FailingProvider() } } else {
                LocalAISettings(enabled: true, backend: .builtIn, model: "no-such-model").save(to: d)
            }
            owl.askAI({ self.snapshot(text) })
            await wait("a note", { log.all.contains("note") })
            XCTAssertEqual(log.all, ready ? ["looking", "note"] : ["note"])
            owl.cancel()
        }
    }

    /// An answer that comes back when the editor has gone.
    func testAnAnswerForAnEditorThatHasGoneIsDropped() async {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        let owl = owl(d), gate = Gate(), text = Text(base())
        var here = true
        owl.providerOverride = { _ in LateProvider(gate: gate, range: NSRange(location: 0, length: 3)) }
        owl.askAI({ here ? self.snapshot(text) : nil })
        await wait("the request started", { gate.started })
        here = false
        gate.open()
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(owl.hints.isEmpty)
    }

    /// FIX (astra-819): a server that failed was reported as "Cedric found nothing to point out."
    func testAFailedCheckSaysSo() async {
        for quiet in [false, true] {
            let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
            let text = Text(base())
            let owl = owl(d)
            let notes = NoteLog(); owl.onNote = { notes.add($0) }
            owl.providerOverride = { _ in FailingProvider() }
            owl.askAI({ self.snapshot(text) }, quiet: quiet)
            if !quiet { await wait("a note", { !notes.all.isEmpty }) } else { try? await Task.sleep(nanoseconds: 300_000_000) }
            XCTAssertEqual(notes.all, quiet ? [] : ["Cedric couldn’t finish the check: the AI didn’t answer."])
            owl.cancel()
        }
    }
}
