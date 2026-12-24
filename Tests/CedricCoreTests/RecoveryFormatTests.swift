import Foundation
import Testing
@testable import CedricCore

/// A draft is dropped quietly only when saving it would write what the file holds: its encoding, BOM and
/// line endings count too, not only its text.
@Suite final class RecoveryFormatTests {
    private let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("owl-draft-format-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    private func store() -> RecoveryStore { RecoveryStore(directory: dir.appendingPathComponent("rec")) }

    /// The file on disk, and an older draft of it with the same text.
    private func leave(_ bytes: String, text: String, encoding: TextEncoding = .utf8, lineEnding: LineEnding = .lf) throws -> (URL, RecoveryRecord) {
        let f = dir.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(bytes.utf8).write(to: f)
        return (f, RecoveryRecord(documentPath: f.standardizedFileURL.path, displayName: "note.txt", bookmark: nil,
                                  savedAt: Date(timeIntervalSinceNow: -3600), text: text, encoding: encoding, lineEnding: lineEnding,
                                  fileIdentity: RecoveryRecord.identity(of: f)))
    }

    /// FIX: an encoding, BOM or line ending chosen and not yet saved is an unsaved change.
    @Test func launchOffersADraftThatOnlyChangesTheFormat() throws {
        for (encoding, ending) in [(TextEncoding.utf8BOM, LineEnding.lf), (.utf16LE, .lf), (.utf8, .crlf)] {
            let (f, r) = try leave("one\ntwo\n", text: "one\ntwo\n", encoding: encoding, lineEnding: ending)
            let s = store()
            try s.write(r)
            #expect(s.settleAtLaunch(r, at: f), "\(encoding) \(ending) offered")
            #expect(s.read(documentPath: r.documentPath) != nil, "\(encoding) \(ending) kept")
        }
    }

    /// GUARD: an encoding that writes the same bytes, and an older record of a mixed file, are nothing to offer.
    @Test func launchClearsADraftThatWouldWriteTheSameBytes() throws {
        for (bytes, text, encoding) in [("plain\n", "plain\n", TextEncoding.windows1252), ("a\nb\r\nc\n", "a\nb\nc\n", .utf8)] {
            let (f, r) = try leave(bytes, text: text, encoding: encoding)
            let s = store()
            try s.write(r)
            #expect(!s.settleAtLaunch(r, at: f), "\(encoding) not offered")
            #expect(s.read(documentPath: r.documentPath) == nil)
        }
    }
}
