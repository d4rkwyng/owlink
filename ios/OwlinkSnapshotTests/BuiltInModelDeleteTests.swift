import CedricAI
import XCTest

/// astra-752: Delete in Settings left a built-in model in memory, and said it was deleted when that failed.
@MainActor
final class BuiltInModelDeleteTests: XCTestCase {
    private final class Loaded: LoadedModel, @unchecked Sendable {
        func generate(_ request: GenerationRequest) async throws -> GenerationResult { throw BuiltInError.cancelled }
        func unload() {}
    }

    private struct Runtime: BuiltInRuntime {
        func load(modelAt url: URL) async throws -> any LoadedModel { Loaded() }
    }

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    private func wait(_ what: String, _ cond: () async -> Bool) async {
        for _ in 0..<100 { if await cond() { return }; try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTFail(what)
    }

    /// astra-755: a paused download could only be resumed; the part already here stayed.
    func testAPausedDownloadCanBeDeleted() async throws {
        let m = try XCTUnwrap(ModelCatalog.bundled()?.models.first)
        let store = ModelStore(directory: folder)
        let part = store.partialURL(for: m)
        try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 4096).write(to: part)
        let models = ModelsModel(store: store, host: BuiltInModelHost(runtime: Runtime()))
        await wait("paused") { if case .paused = models.states[m.id] { return true }; return false }
        models.discard(m)
        await wait("not downloaded") { models.states[m.id] == .notDownloaded }
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
    }

    /// astra-64: each window's Settings had a downloader of its own, so one never heard what the other did.
    func testSettingsInTwoWindowsShowTheSameDownloads() async throws {
        let m = try XCTUnwrap(ModelCatalog.bundled()?.models.first)
        let store = ModelStore(directory: folder)
        let part = store.partialURL(for: m)
        try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 4096).write(to: part)
        let host = BuiltInModelHost(runtime: Runtime())
        let one = ModelsModel(store: store, host: host), two = ModelsModel(store: store, host: host)
        await wait("paused in both") {
            [one, two].allSatisfy { if case .paused = $0.states[m.id] { return true }; return false }
        }
        one.discard(m)
        await wait("the other window shows it deleted") { two.states[m.id] == .notDownloaded }
    }

    func testDeleteTakesTheModelOutOfMemoryAndSaysWhenItFailed() async throws {
        let m = try XCTUnwrap(ModelCatalog.bundled()?.models.first)
        let store = ModelStore(directory: folder)
        let file = store.fileURL(for: m)
        try Data("weights".utf8).write(to: file)
        let host = BuiltInModelHost(runtime: Runtime())
        try await host.preload(modelAt: file)
        let before = await host.loadedPath
        XCTAssertEqual(before, file)
        let models = ModelsModel(store: store, host: host)
        await wait("the states are read") { models.states[m.id] != nil }

        // The folder can't be changed: the file stays, and Settings says why.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        models.delete(m)
        await wait("the failure is shown") { if case .failed = models.states[m.id] { return true }; return false }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let after = await host.loadedPath
        XCTAssertNil(after, "out of memory")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        models.delete(m)
        await wait("deleted") { models.states[m.id] == .notDownloaded }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
