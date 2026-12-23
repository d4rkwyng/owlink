import CedricCore
import Foundation

// Speech to text for an audio or video file, with Apple's SpeechAnalyzer
// (macOS 26, iOS 26). It runs on the device: the recording isn't sent
// anywhere. The language's speech model is part of the system, or
// downloaded from Apple once, which the caller asks about first.
//
// macOS 14 and 15 only have SFSpeechRecognizer, which is made for a minute
// of audio and may use a server, so there is no transcription there.
//
// Toolchain note: CI builds against the macOS 15 SDK, which has no
// SpeechAnalyzer. FoundationModels came with the same SDK, so
// `canImport(FoundationModels)` tells them apart (as in
// AppleFoundationModelsProvider.swift).

/// Whether a file can be transcribed on this device, in the user's language.
public enum TranscriptionAvailability: Equatable, Sendable {
    case ready(Locale)
    /// The language's model has to come from Apple first.
    case needsDownload(Locale)
    case osTooOld
    case unsupportedDevice
    case unsupportedLanguage
}

public enum TranscriptionError: Error, Equatable, Sendable {
    case noAudio
    case unreadable
    case unavailable
}

#if canImport(FoundationModels) && arch(arm64)
import AVFoundation
import Speech

public enum MediaTranscriber {
    /// Whether this version of the system has it at all (for menus: no wait).
    public static var isSupportedOS: Bool {
        if #available(macOS 26.0, iOS 26.0, *) { return true }
        return false
    }

    /// The first of `languages` (BCP 47, the user's order) that can be transcribed.
    public static func availability(languages: [String] = Locale.preferredLanguages) async -> TranscriptionAvailability {
        guard #available(macOS 26.0, iOS 26.0, *) else { return .osTooOld }
        guard await Engine.isAnyAvailable else { return .unsupportedDevice }
        for language in languages {
            guard let engine = await Engine.make(for: Locale(identifier: language)) else { continue }
            switch await AssetInventory.status(forModules: [engine.module]) {
            case .installed: return .ready(engine.locale)
            case .unsupported: continue
            default:
                // Installed models still say "supported" until this app has
                // reserved the language.
                return await engine.isInstalled ? .ready(engine.locale) : .needsDownload(engine.locale)
            }
        }
        return .unsupportedLanguage
    }

    /// Gets the language's model from Apple. Nothing about the file is sent.
    public static func download(_ locale: Locale) async throws {
        guard #available(macOS 26.0, iOS 26.0, *), let engine = await Engine.make(for: locale) else { throw TranscriptionError.unavailable }
        try await reserve(engine.locale)
        try await AssetInventory.assetInstallationRequest(supporting: [engine.module])?.downloadAndInstall()
    }

    /// The words said in `url`. `mimeType`: what the file is, when its name
    /// doesn't say. `progress` is from 0 to 1. Cancelling the task stops it
    /// and throws CancellationError. Only reads the file.
    public static func transcribe(_ url: URL, mimeType: String? = nil, locale: Locale,
                                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
        guard #available(macOS 26.0, iOS 26.0, *), let engine = await Engine.make(for: locale) else { throw TranscriptionError.unavailable }
        try await reserve(engine.locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [engine.module]) else {
            throw TranscriptionError.unavailable
        }
        let audio = try await AudioInput(url, mimeType: mimeType, format: format, progress: progress)
        let analyzer = SpeechAnalyzer(modules: [engine.module])
        return try await withTaskCancellationHandler {
            async let segments = engine.segments()
            do {
                if let end = try await analyzer.analyzeSequence(audio) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                try Task.checkCancellation()
                if audio.failed { throw TranscriptionError.unreadable }
            } catch {
                await analyzer.cancelAndFinishNow()
                try Task.checkCancellation()
                throw error
            }
            return TranscriptText.join(try await segments)
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    /// The system lets an app hold a few languages; this one needs one.
    @available(macOS 26.0, iOS 26.0, *)
    private static func reserve(_ locale: Locale) async throws {
        let held = await AssetInventory.reservedLocales
        if held.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) { return }
        for old in held { await AssetInventory.release(reservedLocale: old) }
        try await AssetInventory.reserve(locale: locale)
    }
}

/// SpeechTranscriber, or on devices that can't run its model
/// DictationTranscriber (Apple's advice), behind one face.
@available(macOS 26.0, iOS 26.0, *)
private enum Engine: Sendable {
    case speech(SpeechTranscriber, Locale)
    case dictation(DictationTranscriber, Locale)

    static var isAnyAvailable: Bool {
        get async {
            if SpeechTranscriber.isAvailable { return true }
            return await !DictationTranscriber.supportedLocales.isEmpty
        }
    }

    static func make(for locale: Locale) async -> Engine? {
        if SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            return .speech(SpeechTranscriber(locale: l, preset: .transcription), l)
        }
        if let l = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            return .dictation(DictationTranscriber(locale: l, preset: .longDictation), l)
        }
        return nil
    }

    var module: any SpeechModule {
        switch self {
        case .speech(let t, _): t
        case .dictation(let t, _): t
        }
    }

    var locale: Locale {
        switch self {
        case .speech(_, let l), .dictation(_, let l): l
        }
    }

    var isInstalled: Bool {
        get async {
            let id = locale.identifier(.bcp47)
            let installed = switch self {
            case .speech: await SpeechTranscriber.installedLocales
            case .dictation: await DictationTranscriber.installedLocales
            }
            return installed.contains { $0.identifier(.bcp47) == id }
        }
    }

    func segments() async throws -> [TranscriptText.Segment] {
        var out: [TranscriptText.Segment] = []
        func add(_ text: AttributedString, _ range: CMTimeRange) {
            out.append(.init(text: String(text.characters), start: range.start.seconds, end: range.end.seconds))
        }
        switch self {
        case .speech(let t, _): for try await r in t.results where r.isFinal { add(r.text, r.range) }
        case .dictation(let t, _): for try await r in t.results where r.isFinal { add(r.text, r.range) }
        }
        return out
    }
}

/// A file's sound (every audio track, mixed) in the analyzer's format, read
/// as the analyzer asks for it, so a long recording is never all in memory.
@available(macOS 26.0, iOS 26.0, *)
private final class AudioInput: AsyncSequence, AsyncIteratorProtocol, @unchecked Sendable {
    typealias Element = AnalyzerInput
    private let reader: AVAssetReader
    private let output: AVAssetReaderAudioMixOutput
    private let format: AVAudioFormat
    private let duration: Double
    private let progress: @Sendable (Double) -> Void
    /// The file ended in an error, not at its end. Read after the sequence is done.
    private(set) var failed = false

    init(_ url: URL, mimeType: String?, format: AVAudioFormat, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: url, options: mimeType.map { [AVURLAssetOverrideMIMETypeKey: $0] })
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch { throw TranscriptionError.unreadable }
        guard !tracks.isEmpty else { throw TranscriptionError.noAudio }
        guard let reader = try? AVAssetReader(asset: asset) else { throw TranscriptionError.unreadable }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: format.settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw TranscriptionError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw TranscriptionError.unreadable }
        self.reader = reader
        self.output = output
        self.format = format
        self.progress = progress
        duration = (try? await asset.load(.duration).seconds) ?? 0
    }

    func makeAsyncIterator() -> AudioInput { self }

    func next() async -> AnalyzerInput? {
        guard !Task.isCancelled, let sample = output.copyNextSampleBuffer() else {
            failed = reader.status == .failed
            reader.cancelReading()
            return nil
        }
        let frames = CMSampleBufferGetNumSamples(sample)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr else {
            failed = true
            return nil
        }
        if duration > 0 { progress(Swift.min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration)) }
        return AnalyzerInput(buffer: buffer)
    }
}
#else
/// Built without SpeechAnalyzer (Intel, or CI's macOS 15 SDK).
public enum MediaTranscriber {
    public static var isSupportedOS: Bool { false }
    public static func availability(languages: [String] = Locale.preferredLanguages) async -> TranscriptionAvailability { .osTooOld }
    public static func download(_ locale: Locale) async throws { throw TranscriptionError.unavailable }
    public static func transcribe(_ url: URL, mimeType: String? = nil, locale: Locale,
                                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
        throw TranscriptionError.unavailable
    }
}
#endif
