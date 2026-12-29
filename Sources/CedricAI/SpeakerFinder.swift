import AVFoundation
import CedricCore
import CoreML
import Foundation

/// Who speaks when in a recording: voices told apart, not recognized. It
/// runs on this device with `SpeakerModel`, and keeps nothing.
public enum SpeakerFinder {
    /// The model's files are missing or aren't the pinned ones.
    public struct ModelMissing: Error, Equatable { public init() {} }

    /// `progress` is from 0 to 1. Cancelling the task stops it and throws
    /// CancellationError. Only reads the file.
    public static func turns(in url: URL, mimeType: String? = nil, model: SpeakerModel = SpeakerModel(),
                             progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [SpeakerTurn] {
        // Minutes of work for a long recording: off the main thread, behind what the user does.
        let work = Task.detached(priority: .utility) {
            guard let folder = model.verified() else { throw ModelMissing() }
            let audio = try await SoundTracks(url, mimeType: mimeType, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Voices.rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            return try Voices(folder).turns(audio, progress: progress)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}

/// A file's sound: every audio track, mixed.
final class SoundTracks: @unchecked Sendable {
    let reader: AVAssetReader
    let output: AVAssetReaderAudioMixOutput
    /// In seconds; 0 when the file doesn't say.
    let duration: Double

    init(_ url: URL, mimeType: String?, settings: [String: Any]) async throws {
        let asset = AVURLAsset(url: url, options: mimeType.map { [AVURLAssetOverrideMIMETypeKey: $0] })
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch { throw TranscriptionError.unreadable }
        guard !tracks.isEmpty else { throw TranscriptionError.noAudio }
        guard let reader = try? AVAssetReader(asset: asset) else { throw TranscriptionError.unreadable }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw TranscriptionError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw TranscriptionError.unreadable }
        self.reader = reader
        self.output = output
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        duration = seconds.isFinite ? seconds : 0
    }
}

/// The four networks. Ten seconds of sound at a time, a second apart: who
/// talks when in it (three voices at most), then a print of each voice.
private struct Voices {
    static let rate = 16_000, window = 160_000, hop = 16_000, frames = 589
    /// The segmentation's seven answers: which of the three voices are heard.
    static let heard: [[Int]] = [[], [0], [1], [2], [0, 1], [0, 2], [1, 2]]
    /// In steps of 17 ms: less than this is no voice; at least this much alone is a clear one (2 s).
    static let least = 12, clear = 118

    struct BadModel: Error {}

    let segmentation, bank, embedding, plda: MLModel
    let spread: [Float]

    init(_ folder: URL) throws {
        func load(_ name: String) throws -> MLModel {
            let c = MLModelConfiguration()
            // Not the GPU: iOS takes that away from an app in the background.
            c.computeUnits = .cpuAndNeuralEngine
            return try MLModel(contentsOf: folder.appendingPathComponent(name + ".mlmodelc"), configuration: c)
        }
        segmentation = try load("Segmentation")
        bank = try load("FBank")
        embedding = try load("Embedding")
        plda = try load("PldaRho")
        struct Parameters: Decodable {
            struct Tensor: Decodable { var data_base64: String }
            var tensors: [String: Tensor]
        }
        let parameters = try JSONDecoder().decode(Parameters.self, from: Data(contentsOf: folder.appendingPathComponent("plda-parameters.json")))
        guard let data = parameters.tensors["psi"].flatMap({ Data(base64Encoded: $0.data_base64) }), data.count == 128 * 4 else { throw BadModel() }
        spread = data.withUnsafeBytes { raw in (0..<128).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
    }

    func turns(_ audio: SoundTracks, progress: (Double) -> Void) throws -> [SpeakerTurn] {
        var waiting: [Float] = [], voices: [SpeakerGrouping.Voice] = [], windows = 0, total = 0
        func next() throws {
            try Task.checkCancellation()
            var sound = Array(waiting.prefix(Self.window))
            sound += [Float](repeating: 0, count: Self.window - sound.count)
            voices += try autoreleasepool { try listen(sound, window: windows) }
            windows += 1
            waiting.removeFirst(min(Self.hop, waiting.count))
            if audio.duration > 0 { progress(min(1, Double(windows) / audio.duration)) }
        }
        while let sample = audio.output.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let block = CMSampleBufferGetDataBuffer(sample), CMBlockBufferGetDataLength(block) >= count * 4 else { continue }
            var part = [Float](repeating: 0, count: count)
            guard part.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: $0.baseAddress!) }) == noErr else { throw TranscriptionError.unreadable }
            waiting += part
            total += count
            while waiting.count >= Self.window { try next() }
        }
        guard audio.reader.status != .failed else { throw TranscriptionError.unreadable }
        // The last seconds, unless a window had them already.
        if total > 0, windows == 0 || waiting.count > Self.window - Self.hop { try next() }
        try Task.checkCancellation()
        let people = SpeakerGrouping.people(voices, spread: spread)
        return SpeakerGrouping.turns(voices, people: people, step: Double(Self.hop) / Double(Self.rate), length: Double(Self.window) / Double(Self.rate),
                                     duration: Double(total) / Double(Self.rate))
    }

    private func listen(_ sound: [Float], window: Int) throws -> [SpeakerGrouping.Voice] {
        let audio = try Self.array([1, 1, Self.window], sound)
        let chances = try Self.run(segmentation, ["audio": audio], "log_probs", count: Self.frames * 7)
        let best = (0..<Self.frames).map { f in Self.heard[(0..<7).max { chances[f * 7 + $0] < chances[f * 7 + $1] } ?? 0] }
        var features: MLMultiArray?
        var out: [SpeakerGrouping.Voice] = []
        for voice in 0..<3 {
            let active = best.map { $0.contains(voice) }, alone = best.map { $0 == [voice] }
            guard active.count(where: { $0 }) >= Self.least else { continue }
            let clean = alone.count { $0 }
            let sounds = try features ?? Self.array([1, 1, 80, 998], Self.run(bank, ["audio": audio], "fbank_features", count: 80 * 998))
            features = sounds
            let weights = try Self.array([1, Self.frames], (clean >= Self.least ? alone : active).map { $0 ? 1 : 0 })
            let raw = try Self.run(embedding, ["fbank_features": sounds, "weights": weights], "embedding", count: 256)
            let plain = try Self.run(plda, ["embeddings": Self.array([1, 256], raw)], "rho", count: 128)
            guard raw.allSatisfy(\.isFinite), plain.allSatisfy(\.isFinite) else { continue }
            out.append(.init(window: window, active: active, isClear: clean >= Self.clear, print: SpeakerGrouping.unit(raw), features: plain))
        }
        return out
    }

    private static func array(_ shape: [Int], _ values: [Float]) throws -> MLMultiArray {
        try MLMultiArray(MLShapedArray<Float>(scalars: values, shape: shape))
    }

    private static func run(_ model: MLModel, _ input: [String: MLMultiArray], _ name: String, count: Int) throws -> [Float] {
        guard let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: input)).featureValue(for: name)?.multiArrayValue, out.count == count else { throw BadModel() }
        return MLShapedArray<Float>(converting: out).scalars
    }
}
