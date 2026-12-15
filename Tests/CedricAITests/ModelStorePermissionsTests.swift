import Foundation
import Testing
@testable import CedricAI

/// Owner-only modes for a downloaded built-in model. A Models folder an
/// older version left at 0755 is tightened to 0700, and the installed file
/// and its `.verified` marker are 0600.
@Suite struct ModelStorePermissionsTests {
    private func scratchDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory() + "cedric-model-perm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// POSIX permission bits, as FileManager reports them.
    private func posixMode(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func prepareTightensAnExistingWideModelsFolder_FIX() throws {
        let fm = FileManager.default
        let directory = try scratchDirectory()
        defer { try? fm.removeItem(at: directory) }
        try #require(chmod(directory.path, 0o755) == 0)
        #expect(posixMode(directory) == 0o755)
        let store = ModelStore(directory: directory)
        try store.prepare()
        #expect(posixMode(directory) == 0o700)
    }

    @Test func installedModelAndMarkerAreOwnerOnly_FIX() throws {
        let fm = FileManager.default
        let directory = try scratchDirectory()
        defer { try? fm.removeItem(at: directory) }
        let body = Data("cedric-model-weights".utf8)
        let model = testModel(body: body)
        let partial = directory.appendingPathComponent("incoming.part")
        #expect(fm.createFile(atPath: partial.path, contents: body, attributes: [.posixPermissions: 0o644]))
        try #require(chmod(partial.path, 0o644) == 0)
        #expect(posixMode(partial) == 0o644)
        let store = ModelStore(directory: directory)
        try store.install(model, from: partial)
        #expect(posixMode(store.fileURL(for: model)) == 0o600)
        #expect(posixMode(store.markerURL(for: model)) == 0o600)
    }

    @Test func installStillMovesTheVerifiedPartialAndWritesTheMarker_GUARD() throws {
        let fm = FileManager.default
        let directory = try scratchDirectory()
        defer { try? fm.removeItem(at: directory) }
        let body = Data("cedric-model-weights".utf8)
        let model = testModel(body: body)
        let partial = directory.appendingPathComponent("incoming.part")
        try body.write(to: partial)
        let store = ModelStore(directory: directory)
        try store.install(model, from: partial)
        #expect(try Data(contentsOf: store.fileURL(for: model)) == body)
        let marker = try String(contentsOf: store.markerURL(for: model), encoding: .utf8)
        #expect(marker == model.sha256)
    }

    @Test func tightenExistingNarrowsAnOlderBuildsFolderAndFiles_FIX() throws {
        let fm = FileManager.default
        let directory = try scratchDirectory()
        defer { try? fm.removeItem(at: directory) }
        try #require(chmod(directory.path, 0o755) == 0)
        #expect(posixMode(directory) == 0o755)
        for name in ["m.gguf", "m.gguf.verified", "m.gguf.loadcheck", "notes.txt"] {
            let url = directory.appendingPathComponent(name)
            #expect(fm.createFile(atPath: url.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o644]))
            try #require(chmod(url.path, 0o644) == 0)
            #expect(posixMode(url) == 0o644)
        }
        let store = ModelStore(directory: directory)
        store.tightenExisting()
        #expect(posixMode(directory) == 0o700)
        #expect(posixMode(directory.appendingPathComponent("m.gguf")) == 0o600)
        #expect(posixMode(directory.appendingPathComponent("m.gguf.verified")) == 0o600)
        #expect(posixMode(directory.appendingPathComponent("m.gguf.loadcheck")) == 0o600)
        #expect(posixMode(directory.appendingPathComponent("notes.txt")) == 0o644)
    }

    @Test func tightenExistingNeverCreatesAMissingFolder_GUARD() {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "cedric-model-perm-missing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelStore(directory: directory)
        store.tightenExisting()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    // Init tightens too. Put the older modes back so this checks start's
    // installed return, which runs before prepare().
    @Test func startOnAnInstalledModelTightensItsFiles_FIX() async throws {
        let fm = FileManager.default
        let directory = try scratchDirectory()
        defer { try? fm.removeItem(at: directory) }
        try #require(chmod(directory.path, 0o755) == 0)
        let body = Data("cedric-model-weights".utf8)
        let model = testModel(id: "m", body: body)
        let names = [model.fileName, model.fileName + ".verified", model.fileName + ".loadcheck", "notes.txt"]
        for name in names {
            let url = directory.appendingPathComponent(name)
            let contents = name.hasSuffix(".verified") ? Data(model.sha256.utf8) : body
            #expect(fm.createFile(atPath: url.path, contents: contents, attributes: [.posixPermissions: 0o644]))
            try #require(chmod(url.path, 0o644) == 0)
        }
        let store = ModelStore(directory: directory)
        try #require(store.isInstalled(model))
        let downloader = ModelDownloader(store: store)
        try #require(chmod(directory.path, 0o755) == 0)
        for name in names {
            try #require(chmod(directory.appendingPathComponent(name).path, 0o644) == 0)
        }
        try await downloader.start(model)
        #expect(posixMode(directory) == 0o700)
        #expect(posixMode(store.fileURL(for: model)) == 0o600)
        #expect(posixMode(store.markerURL(for: model)) == 0o600)
        #expect(posixMode(store.stampURL(for: model)) == 0o600)
        #expect(posixMode(directory.appendingPathComponent("notes.txt")) == 0o644)
    }
}
