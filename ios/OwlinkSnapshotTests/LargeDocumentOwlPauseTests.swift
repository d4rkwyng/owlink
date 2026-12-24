import XCTest
import CedricCore
import CedricAI

/// astra-768: in a document with a very long line the app says "the owl ... paused for speed", so the
/// owl's automatic rules and automatic AI request must not run (the Mac: OwlHub.owlIdleForSpeed). A
/// request the user asks for (Check with Cedric) still works.
@MainActor
final class LargeDocumentOwlPauseTests: XCTestCase {
    private var folder: URL!
    private var windows: [UIWindow] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("owl-large-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        windows.forEach { $0.isHidden = true }
        windows = []
        try? FileManager.default.removeItem(at: folder)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.withLock { n } }
        func bump() { lock.withLock { n += 1 } }
    }

    private final class Latch: @unchecked Sendable {
        private let lock = NSLock()
        private var _arrived = false, _released = false
        var arrived: Bool { lock.withLock { _arrived } }
        var released: Bool { lock.withLock { _released } }
        func arrive() { lock.withLock { _arrived = true } }
        func release() { lock.withLock { _released = true } }
    }

    private final class GateResult: @unchecked Sendable {
        private let lock = NSLock()
        private var _gate: Bool?
        var gate: Bool? { lock.withLock { _gate } }
        var finished: Bool { gate != nil }
        func set(_ g: Bool) { lock.withLock { _gate = g } }
    }

    /// Waits at a latch (ignoring cancellation, like a slow server), then asks the send gate as the POST would.
    private struct LatchedProvider: OwlHintProvider {
        let latch: Latch
        let result: GateResult
        var name: String { "latched" }
        func hints(for context: OwlContext) async -> [OwlHint] {
            latch.arrive()
            while !latch.released { try? await Task.sleep(nanoseconds: 20_000_000) }
            result.set(SendGate.allowed())
            return []
        }
    }

    private struct CountingProvider: OwlHintProvider {
        let counter: Counter
        var name: String { "counting" }
        func hints(for context: OwlContext) async -> [OwlHint] { counter.bump(); return [] }
    }

    /// Six lines that end in spaces (the offline trailing-space rule fires on five or more), then one line of `longLine` characters.
    private func text(longLine: Int) -> String {
        String(repeating: "A sentence the user wrote for the owl.   \n", count: 6) + String(repeating: "word ", count: longLine / 5)
    }

    private func editor(longLine: Int, writingMode: Bool, defaults d: UserDefaults, counter: Counter) throws -> EditorViewController {
        let url = folder.appendingPathComponent("notes.md")
        let body = text(longLine: longLine)
        try Data(body.utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: Data(body.utf8), ofType: nil)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        editor.owl.defaults = d
        editor.owl.providerOverride = { _ in CountingProvider(counter: counter) }
        editor.writing.typewriter = writingMode
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    private func automaticAI(in d: UserDefaults) {
        LocalAISettings(enabled: true, backend: .ollama, model: "m", minInterval: 0, automaticChecks: true).save(to: d)
        LocalAISettings.recordServerConsent(in: d)
    }

    private func wait(_ what: String, seconds: Double = 6, _ cond: () -> Bool) async {
        for _ in 0..<Int(seconds * 40) where !cond() { try? await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertTrue(cond(), what)
    }

    private func suite() -> (UserDefaults, String) {
        let name = "cedric-tests-owl-large-pause-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func edit(_ e: EditorViewController) { e.textViewDidChange(e.textView) }

    private func assertPaused(writingMode: Bool) async throws {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        automaticAI(in: d)
        let counter = Counter()
        let e = try editor(longLine: 30_000, writingMode: writingMode, defaults: d, counter: counter)
        XCTAssertEqual(e.writingLargeReason, .longLine, "the 30,000-character line makes the document large")
        edit(e)
        try? await Task.sleep(nanoseconds: 2_500_000_000)   // past the 0.8 s pause
        XCTAssertEqual(counter.count, 0, "no automatic AI request in a document the app says is paused")
        XCTAssertTrue(e.owl.hints.isEmpty, "no automatic rules run in a document the app says is paused")
        e.owl.cancel()
    }

    func testLongLinePausesAutomaticOwlWithWritingModeOn() async throws { try await assertPaused(writingMode: true) }

    func testLongLinePausesAutomaticOwlWithWritingModeOff() async throws { try await assertPaused(writingMode: false) }

    func testGuardBelowTheThresholdTheAutomaticOwlRuns() async throws {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        automaticAI(in: d)
        let counter = Counter()
        let e = try editor(longLine: 5_000, writingMode: false, defaults: d, counter: counter)
        XCTAssertNil(e.writingLargeReason)
        await wait("the request scheduled when the document loaded goes out", { counter.count == 1 })
        let before = counter.count
        edit(e)   // a new edit, after the load-time request
        await wait("the edit schedules a NEW automatic request", { counter.count == before + 1 })
        await wait("the offline rules run", { !e.owl.hints.isEmpty })
        e.owl.cancel()
    }

    /// Replacing the whole text with a document that is not large (a reload) turns the automatic owl back on.
    func testReplacingTheTextOutOfLargeModeTurnsTheAutomaticOwlBackOn() async throws {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        automaticAI(in: d)
        let counter = Counter()
        let e = try editor(longLine: 30_000, writingMode: false, defaults: d, counter: counter)
        XCTAssertEqual(e.writingLargeReason, .longLine)
        edit(e)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(counter.count, 0, "paused while large")
        try e.document.load(fromContents: Data(text(longLine: 5_000).utf8), ofType: nil)
        e.document.onReload?()   // the text is replaced (reload from disk)
        XCTAssertNil(e.writingLargeReason, "the new text is not large")
        await wait("the owl is scheduled again after the replace", { counter.count == 1 })
        e.owl.cancel()
    }

    /// astra-810: Restore Previous Version (and Undo of it) puts the text in through `replaceDocumentVersion`, which
    /// schedules the owl while the old reason still pauses it.
    func testRestoringAVersionThatIsNotLargeTurnsTheAutomaticOwlBackOn() async throws {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        automaticAI(in: d)
        let counter = Counter()
        let e = try editor(longLine: 30_000, writingMode: false, defaults: d, counter: counter)
        XCTAssertEqual(e.writingLargeReason, .longLine)
        let same = FormatChange(from: e.currentFormat, to: e.currentFormat)
        e.replaceDocumentVersion(text: text(longLine: 5_000), format: same, lineBreaks: nil, actionName: "Restore")
        XCTAssertNil(e.writingLargeReason, "the restored text is not large")
        await wait("the owl is scheduled again after the restore", { counter.count == 1 })
        e.owl.cancel()
    }

    /// An automatic request already under way when the document turns large must not post, even when the
    /// engine does not honour cancellation: its send gate reads the live large-mode state.
    func testAutomaticRequestHeldPastItsStartDoesNotPostOnceTheDocumentTurnsLarge() async throws {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        automaticAI(in: d)
        let latch = Latch()
        let result = GateResult()
        let url = folder.appendingPathComponent("notes.md")
        let body = text(longLine: 1_000)
        try Data(body.utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: Data(body.utf8), ofType: nil)
        let e = EditorViewController(document: doc, readModeOnOpen: false)
        e.owl.defaults = d
        e.owl.providerOverride = { _ in LatchedProvider(latch: latch, result: result) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: e)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        await wait("the automatic request is under way, held at the latch", { latch.arrived })
        // The document turns large: a pasted 30,000-character line.
        let ns = e.textView.textStorage
        ns.replaceCharacters(in: NSRange(location: ns.length, length: 0), with: String(repeating: "word ", count: 6_000))
        XCTAssertEqual(e.writingLargeReason, .longLine)
        edit(e)
        latch.release()
        await wait("the held request finished", { result.finished })
        XCTAssertEqual(result.gate, false, "the send gate refuses once the document is large")
        e.owl.cancel()
    }

    func testGuardAskedForCheckStillWorksInALargeDocument() async throws {
        let (d, name) = suite(); defer { d.removePersistentDomain(forName: name) }
        automaticAI(in: d)
        let counter = Counter()
        let e = try editor(longLine: 30_000, writingMode: false, defaults: d, counter: counter)
        XCTAssertEqual(e.writingLargeReason, .longLine)
        e.owl.askAI({ e.owlSnapshot() })   // Check with Cedric
        await wait("the asked-for request goes out", { counter.count == 1 })
        e.owl.cancel()
    }
}
