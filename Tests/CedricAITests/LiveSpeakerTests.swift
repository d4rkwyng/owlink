import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Downloads the real speaker model into a temporary folder and labels a real
/// recording. Only with CEDRIC_SPEAKER_LIVE=/path/to/recording set: it needs
/// the network, macOS 26 on Apple silicon and the English speech model.
@Suite struct LiveSpeakerTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CEDRIC_SPEAKER_LIVE"] != nil))
    func aRealRecordingIsLabeled() async throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CEDRIC_SPEAKER_LIVE"] ?? "")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speakers-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = SpeakerModel(directory: folder)
        var began = Date()
        func took() -> String { defer { began = Date() }; return String(format: "%.1f s", Date().timeIntervalSince(began)) }
        try await model.download()
        #expect(model.verified() != nil)
        print("speakers: downloaded in \(took())")
        let words = try await MediaTranscriber.transcribe(url, locale: Locale(identifier: "en-US"))
        let count = words.segments.reduce(0) { $0 + $1.words.count }
        print("speakers: transcribed in \(took()), \(words.segments.count) results, \(count) words, \(words.lines.count) paragraphs")
        #expect(count > words.segments.count, "each word has its own time")
        let turns = try await SpeakerFinder.turns(in: url, model: model)
        let labeled = words.labeled(turns)
        print("speakers: found in \(took()), \(labeled.speakers?.count ?? 0) speakers")
        for line in labeled.lines { print("speakers: \(String(format: "%6.1f", line.start ?? -1)) \(labeled.speaker(of: line) ?? "-"): \(line.text)") }
        #expect(labeled.lines.map(\.text).joined(separator: " ") == words.lines.map(\.text).joined(separator: " "))
        #expect((labeled.speakers?.count ?? 0) > 1)
    }
}
