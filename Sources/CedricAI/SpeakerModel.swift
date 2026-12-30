import CedricCore
import Foundation

/// The model that tells voices apart (pyannote's community-1, as Core ML by
/// Fluid Inference; CC BY 4.0, see docs/THIRD_PARTY.md). It is not in the app:
/// `download` gets it from Hugging Face once, after the user agrees, with the
/// same downloader as Cedric's models. Every file is pinned to a revision,
/// a size and a SHA-256, which are checked again before each use.
public struct SpeakerModel: Sendable {
    public struct File: Sendable {
        var path: String
        var bytes: Int64
        var sha256: String

        init(_ path: String, _ bytes: Int64, _ sha256: String) {
            self.path = path
            self.bytes = bytes
            self.sha256 = sha256
        }
    }

    static let repository = "https://huggingface.co/FluidInference/speaker-diarization-coreml"
    static let revision = "7eab74f3463c736418d0eb10296261ae581146c9"
    static let pinned: [File] = [
        .init("Segmentation.mlmodelc/coremldata.bin", 812, "ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc"),
        .init("Segmentation.mlmodelc/model.mil", 43063, "d37e4ce30b406a6b34f765f769b9baed3178cc0c2b2e299c641daa43a052dd3f"),
        .init("Segmentation.mlmodelc/weights/weight.bin", 5_959_360, "c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2"),
        .init("FBank.mlmodelc/coremldata.bin", 853, "57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759"),
        .init("FBank.mlmodelc/model.mil", 15667, "27aaeb21569e81bdbe2eef87789f50a37cfea800039bd134448a9417de2f30ed"),
        .init("FBank.mlmodelc/weights/weight.bin", 1_776_896, "9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36"),
        .init("Embedding.mlmodelc/coremldata.bin", 704, "4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004"),
        .init("Embedding.mlmodelc/model.mil", 78432, "22fa958aef72a561c21f874a07cbdcd30fdf40ee961c0bc2fb67c119273b46d3"),
        .init("Embedding.mlmodelc/weights/weight.bin", 13_412_288, "99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b"),
        .init("PldaRho.mlmodelc/coremldata.bin", 763, "4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418"),
        .init("PldaRho.mlmodelc/model.mil", 7613, "83aee2e5310d19b5f202aea97d07a0e12102556d1b32ef3ed08b36f7f9725041"),
        .init("PldaRho.mlmodelc/weights/weight.bin", 200_192, "80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36"),
        .init("plda-parameters.json", 89416, "38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f"),
    ]

    let directory: URL
    let files: [File]

    /// `directory`: in the folder of Cedric's own models, unless a test says otherwise.
    public init(directory: URL = ModelStore.defaultDirectory.appendingPathComponent("Speakers", isDirectory: true)) {
        self.init(directory: directory, files: Self.pinned)
    }

    init(directory: URL, files: [File]) {
        self.directory = directory
        self.files = files
    }

    var folder: URL { directory.appendingPathComponent(Self.revision, isDirectory: true) }
    private var incoming: URL { directory.appendingPathComponent(".download", isDirectory: true) }

    public var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    /// Every file is there, at its size. `verified` looks inside them.
    public var isInstalled: Bool {
        files.allSatisfy { Self.size(folder.appendingPathComponent($0.path)) == $0.bytes }
    }

    /// The model's folder, if every file in it is still the one that was
    /// pinned; Core ML reads them inside Owlink's process. Blocking (a moment).
    func verified() -> URL? {
        files.allSatisfy { ModelStore.sha256Hex(ofFileAt: folder.appendingPathComponent($0.path)) == $0.sha256 } ? folder : nil
    }

    /// `verified`, and a model that is no longer right goes: `isInstalled` looks at sizes alone, so one damaged at the
    /// same size was never got again, and Speaker Names failed each time (hunt30-06). The next try downloads it.
    func verifiedOrRemoved() -> URL? {
        if let folder = verified() { return folder }
        try? FileManager.default.removeItem(at: folder)
        return nil
    }

    private static func size(_ url: URL) -> Int64? {
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int64(st.st_size)
    }

    /// Gets the model. Throws ModelDownloadError, or CancellationError when
    /// the task is cancelled. Files that arrived whole are kept for the next
    /// try; nothing is used until all of them are right. `progress`: 0 to 1.
    public func download(configuration: URLSessionConfiguration? = nil,
                         progress: @escaping @Sendable (Double) -> Void = { _ in },
                         freeSpace: @escaping @Sendable (URL) -> Int64? = { ModelStore.freeSpace(at: $0) }) async throws {
        let store = ModelStore(directory: incoming)
        let total = Double(bytes)
        var items: [(file: File, model: BuiltInModel)] = []
        for file in files {
            let name = file.path.replacingOccurrences(of: "/", with: "-")
            guard let url = URL(string: "\(Self.repository)/resolve/\(Self.revision)/\(file.path)"), let page = URL(string: Self.repository) else { continue }
            items.append((file, BuiltInModel(id: name, name: name, family: "speakers", parametersB: 0, quantization: "", fileName: name, sizeBytes: file.bytes,
                                             url: url, revision: Self.revision, sha256: file.sha256, license: "CC BY 4.0", licenseURL: page)))
        }
        var before: [String: Int64] = [:], sum: Int64 = 0
        for item in items {
            before[item.model.id] = sum
            sum += item.file.bytes
        }
        let done = before
        let downloader = ModelDownloader(store: store, configuration: configuration, freeSpace: freeSpace) { id, state in
            if case .downloading(let received, _) = state { progress(Double((done[id] ?? 0) + received) / total) }
        }
        for (_, model) in items {
            try Task.checkCancellation()
            let state = try await withTaskCancellationHandler {
                try await downloader.start(model)
                if Task.isCancelled { await downloader.cancel(model) }
                return await downloader.waitUntilSettled(model)
            } onCancel: {
                Task { await downloader.cancel(model) }
            }
            try Task.checkCancellation()
            switch state {
            case .installed: continue
            case .failed(let error): throw error
            default: throw CancellationError()
            }
        }
        do { try install(items.map { ($0.file, store.fileURL(for: $0.model)) }) } catch { throw ModelDownloadError.io(error.localizedDescription) }
        progress(1)
    }

    /// The files under their own names in a new folder, which then takes its place in one step.
    private func install(_ arrived: [(File, URL)]) throws {
        let fm = FileManager.default
        try PrivateDirectory.make(directory)
        let new = directory.appendingPathComponent(".new-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: new) }
        for (file, url) in arrived {
            let to = new.appendingPathComponent(file.path)
            try PrivateDirectory.make(to.deletingLastPathComponent(), root: new)
            try fm.moveItem(at: url, to: to)
        }
        if (try? fm.attributesOfItem(atPath: folder.path)) != nil { try fm.removeItem(at: folder) }
        try fm.moveItem(at: new, to: folder)
        try? fm.removeItem(at: incoming)
        // It can be downloaded again, so backups don't need it.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var kept = directory
        try? kept.setResourceValues(values)
    }
}
