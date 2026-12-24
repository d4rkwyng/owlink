import XCTest
import CedricCore
import CedricAI

/// A binary file is refused from its first bytes, before it is read (astra-725).
@MainActor
final class BinaryProbeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ start: Data, size: UInt64? = nil) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try start.write(to: url)
        if let size {
            let h = try FileHandle(forWritingTo: url)
            try h.truncate(atOffset: size)   // a hole: takes no room on disk
            try h.close()
        }
        return url
    }

    private final class Read: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var bytes: Int { lock.withLock { n } }
        func at(_ done: Int) { lock.withLock { n = max(n, done) } }
    }

    private func refusal(_ doc: TextDocument, _ url: URL) -> TextDocument.OpenError? {
        do { try doc.read(from: url); return nil } catch { return error as? TextDocument.OpenError }
    }

    func testAHugeBinaryIsRefusedWithoutReadingIt() throws {
        let url = try file("library.sqlite", Data("SQLite format 3\0".utf8), size: 200 << 20)
        let doc = TextDocument(fileURL: url), read = Read(), progress = LoadProgress()
        progress.onAdvanceForTests = { done, _ in read.at(done) }
        doc.loadProgress = progress
        guard case .binary? = refusal(doc, url) else { return XCTFail("not refused as binary") }
        XCTAssertFalse(doc.refusedAsBinaryPlist)
        XCTAssertEqual(read.bytes, 0, "the file was read before it was refused")
    }

    func testABinaryPropertyListIsNamedAsOne() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: String(repeating: "a", count: 9_000), format: .binary, options: 0)
        let url = try file("p.plist", data)
        let doc = TextDocument(fileURL: url)
        guard case .binary? = refusal(doc, url) else { return XCTFail("not refused as binary") }
        XCTAssertTrue(doc.refusedAsBinaryPlist)
    }

    /// GUARD: what is text still opens, what the user asked to see as text too, and UTF-32 keeps its own words.
    func testTheOthersOpenAsBefore() throws {
        for (name, data, text) in [("a.txt", Data("Hello\n".utf8), "Hello\n"), ("empty.txt", Data(), ""),
                                   ("wide.txt", Data([0xFF, 0xFE]) + "Hi\n".data(using: .utf16LittleEndian)!, "Hi\n")] {
            let url = try file(name, data)
            let doc = TextDocument(fileURL: url)
            XCTAssertNil(refusal(doc, url), name)
            XCTAssertEqual(doc.text, text, name)
        }
        let raw = try file("raw.bin", Data([1, 2, 0, 65]))
        let anyway = TextDocument(fileURL: raw)
        anyway.openBinaryAnyway = true
        XCTAssertNoThrow(try anyway.read(from: raw))
        let wide = try file("utf32.txt", Data([0xFF, 0xFE, 0, 0]) + "Hi".data(using: .utf32LittleEndian)!)
        guard case .utf32? = refusal(TextDocument(fileURL: wide), wide) else { return XCTFail("UTF-32 is refused as UTF-32") }
    }
}

/// The Ask sheet says where a question goes (astra-835).
@MainActor
final class AskPlaceTests: XCTestCase {
    private final class Engine: OwlChatEngine, @unchecked Sendable {
        let title = "Qwen", scoreKey = "fake", contextBudget = 6_000
        let serverBaseURL: URL?
        var usesServer: Bool { serverBaseURL != nil }
        init(_ url: URL?) { serverBaseURL = url }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn { .answer("Answer") }
    }

    private func line(_ settings: LocalAISettings, engine: URL?) async -> String? {
        let m = AskCedricModel(fileName: "notes.md", language: .markdown)
        m.settingsProvider = { settings }
        m.makeEngine = { _ in Engine(engine) }
        await m.prepare()
        return m.engineLine
    }

    func testTheServersAddressIsShown() async {
        let url = URL(string: "http://192.168.1.5:1234/v1")!
        let s = LocalAISettings(enabled: true, backend: .custom, baseURL: url, model: "m")
        let shown = await line(s, engine: url)
        XCTAssertEqual(shown, "On 192.168.1.5 · Qwen")
        // The engine that was made, not what the settings say.
        let other = await line(s, engine: URL(string: "http://studio.local:1234/v1")!)
        XCTAssertEqual(other, "On studio.local · Qwen")
    }

    func testAnEngineOnTheDeviceSaysSo() async {
        let shown = await line(LocalAISettings(enabled: true, backend: .apple), engine: nil)
        XCTAssertEqual(shown, "On this device · Qwen")
    }
}

/// A preview dragged to another app tells it nothing about the document (astra-500).
@MainActor
final class PreviewDragPrivacyTests: XCTestCase {
    func testTheDraggedActivityNamesNoDocument() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Secret Plans-\(UUID().uuidString).md")
        try Data("# Plan\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: Data("# Plan\n".utf8), ofType: nil)
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        editor.loadViewIfNeeded()
        let a = editor.detachedPreviewActivity()
        let said = "\(a.userInfo ?? [:]) \(a.title ?? "") \(a.targetContentIdentifier ?? "")"
        XCTAssertFalse(said.contains("Secret Plans"), said)
        XCTAssertFalse(said.lowercased().contains(url.deletingLastPathComponent().lastPathComponent.lowercased() + "/"), said)
        // Dropped where it makes a window, it is still this document's preview.
        guard case .preview(let target) = DetachedPreviews.route(activities: [a], session: nil) else { return XCTFail("no preview window") }
        XCTAssertEqual(target.documentPath, doc.recoveryPath)
        XCTAssertEqual(target.title, doc.displayName)
    }
}
