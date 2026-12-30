import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// The speaker model is used only when every file is the pinned one.
@Suite struct SpeakerModelTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speaker-model-\(UUID().uuidString)", isDirectory: true)
    private let bodies: [String: Data]

    init() {
        let tag = UUID().uuidString
        bodies = ["\(tag)/a.mlmodelc/weights/weight.bin": Data(repeating: 7, count: 9000), "\(tag)/b.json": Data("{}".utf8)]
    }

    private func model(wrong: Bool = false) -> SpeakerModel {
        SpeakerModel(directory: folder.appendingPathComponent("Speakers"), files: bodies.sorted { $0.key < $1.key }.map {
            .init($0.key, Int64($0.value.count), wrong && $0.key.hasSuffix("json") ? String(repeating: "0", count: 64) : sha256Hex($0.value))
        })
    }
    private func path(_ file: String) -> String { "/FluidInference/speaker-diarization-coreml/resolve/\(SpeakerModel.revision)/\(file)" }
    private func serve() { for (file, data) in bodies { BlobProtocol.serve(path(file), .init(data: data)) } }

    @Test func itArrivesWholeAndIsCheckedAgainBeforeUse() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        serve()
        let m = model(), last = Box(0.0)
        #expect(!m.isInstalled && m.verified() == nil)
        try await m.download(configuration: BlobProtocol.configuration) { done in last.mutate { $0 = done } }
        #expect(m.isInstalled && m.verified() == m.folder && last.value == 1)
        for (file, data) in bodies { #expect(try Data(contentsOf: m.folder.appendingPathComponent(file)) == data) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: m.directory.path) == [SpeakerModel.revision], "nothing is left over")
        // Changed on disk, at the same size.
        let file = m.folder.appendingPathComponent(bodies.keys.sorted()[0])
        try Data(repeating: 8, count: 9000).write(to: file)
        #expect(m.isInstalled && m.verified() == nil)
        await #expect(throws: SpeakerFinder.ModelMissing()) { try await SpeakerFinder.turns(in: file, model: m) }
        #expect(!m.isInstalled, "so the next try gets it again")
        // Got again: right again.
        try await m.download(configuration: BlobProtocol.configuration)
        #expect(m.verified() != nil)
    }

    @Test func aWrongFileIsNeverUsed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        serve()
        await #expect(throws: ModelDownloadError.checksumMismatch) { try await model(wrong: true).download(configuration: BlobProtocol.configuration) }
        #expect(!FileManager.default.fileExists(atPath: model().folder.path))
        // The one that was right isn't fetched twice.
        try await model().download(configuration: BlobProtocol.configuration)
        #expect(model().verified() != nil && BlobProtocol.ranges(path(bodies.keys.sorted()[0])).count == 1)
    }

    @Test func noServerAndNoSpaceSaySo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        await #expect(throws: ModelDownloadError.http(404)) { try await model().download(configuration: BlobProtocol.configuration) }
        await #expect(throws: ModelDownloadError.self) { try await model().download(configuration: BlobProtocol.configuration, freeSpace: { _ in 5 }) }
        #expect(!model().isInstalled)
    }

    @Test func cancellingStopsIt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = bodies.keys.sorted()[0]
        BlobProtocol.serve(path(first), .init(data: bodies[first]!, holdAfter: 4096))
        let m = model()
        let task = Task { try await m.download(configuration: BlobProtocol.configuration) }
        while BlobProtocol.ranges(path(first)).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!m.isInstalled)
    }

    @Test func thePinnedFilesArePlain() {
        let m = SpeakerModel(directory: folder)
        #expect(m.files.count == 13 && m.bytes == 21_586_059 && Set(m.files.map(\.path)).count == 13)
        #expect(m.files.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 && !$0.path.contains("..") && !$0.path.hasPrefix("/") })
        #expect(SpeakerModel.repository.hasPrefix("https://\(ModelCatalog.allowedHost)/") && SpeakerModel.revision.count == 40)
    }
}
