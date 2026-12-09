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
        LocalAISettings(enabled: true, backend: .ollama, model: "m", automaticChecks: true).save(to: d)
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
        edit(e)
        await wait("the automatic AI request goes out", { counter.count == 1 })
        await wait("the offline rules run", { !e.owl.hints.isEmpty })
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
