import Foundation
import Testing
@testable import CedricAI
import CedricCore

@Suite struct BuiltInSuggestedMemoryTests {
    private let store = ModelStore(directory: tempDir())

    private func makeEngine(defaultMinRAMGB: Int, installSmall: Bool = true) throws -> BuiltInEngine {
        var large = testModel(id: "large", body: Data(count: 8192))
        large.minRAMGB = defaultMinRAMGB
        var small = testModel(id: "small", body: Data(count: 4096), isDefault: false)
        small.minRAMGB = 1
        // Put the small model first so a fitting default must win over catalog order.
        let catalog = ModelCatalog(models: [small, large])

        try store.prepare()
        func install(_ model: BuiltInModel) throws {
            let url = store.fileURL(for: model)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(model.sizeBytes))
            try handle.close()
            try model.sha256.write(to: store.markerURL(for: model), atomically: true, encoding: .utf8)
        }
        try install(large)
        if installSmall { try install(small) }
        return BuiltInEngine(catalog: catalog, store: store,
                             host: BuiltInModelHost(runtime: FakeRuntime(), clock: FakeClock()))
    }

    @Test func anOversizedDefaultIsNotSuggestedWhenASmallerOneFits_FIX() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let engine = try makeEngine(defaultMinRAMGB: 100_000)
        let models = try await engine.models()
        #expect(models.map(\.id) == ["small", "large"])
        #expect(engine.suggestedModel(in: models)?.id == "small")
        #expect(await engine.makeProvider(model: nil)?.name == "local:small")
    }

    @Test func aFittingDefaultIsStillPreferred_GUARD() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let engine = try makeEngine(defaultMinRAMGB: 1)
        let models = try await engine.models()
        #expect(models.map(\.id) == ["small", "large"])
        #expect(engine.suggestedModel(in: models)?.id == "large")
    }

    @Test func anOversizedDefaultIsStillUsedWhenNothingElseIsInstalled_GUARD() async throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let engine = try makeEngine(defaultMinRAMGB: 100_000, installSmall: false)
        let models = try await engine.models()
        #expect(models.map(\.id) == ["large"])
        #expect(engine.suggestedModel(in: models)?.id == "large")
    }
}
