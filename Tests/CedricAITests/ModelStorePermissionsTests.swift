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
}
