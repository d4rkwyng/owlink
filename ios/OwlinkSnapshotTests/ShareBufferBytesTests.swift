import XCTest
import UIKit
import CedricCore

/// Bug pattern: Share / export sends stale disk bytes, not the buffer (Textastic fixed "recent changes to
/// open files could be missing from exported, shared, or zipped files"). Share… on iOS sends
/// `TextDocument.shareBytes(textView.text)`, which must be exactly what Save would write for the text on
/// screen, in the file's own encoding, BOM and line endings, whether or not the buffer was saved.
@MainActor
final class ShareBufferBytesTests: XCTestCase {
    private func writeTemp(_ data: Data, name: String = "note.txt") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func opened(_ data: Data) throws -> (TextDocument, URL) {
        let url = try writeTemp(data)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: data, ofType: nil)
        return (doc, url)
    }

    func testUnsavedEditsAreWhatGetsShared() throws {
        let cases: [(String, Data, String, Data)] = [
            ("UTF-8", Data("one\ntwo\n".utf8), "one\ntwo\nunsaved\n", Data("one\ntwo\nunsaved\n".utf8)),
            ("UTF-8 CRLF", Data("one\r\ntwo\r\n".utf8), "one\ntwo\nunsaved\n", Data("one\r\ntwo\r\nunsaved\r\n".utf8)),
            ("UTF-8 BOM", Data([0xEF, 0xBB, 0xBF]) + Data("one\n".utf8), "one\nmore\n", Data([0xEF, 0xBB, 0xBF]) + Data("one\nmore\n".utf8)),
            ("Latin-1", Data("caf".utf8) + Data([0xE9, 0x0A]), "caf\u{E9}\nna\u{EF}ve\n", Data("caf".utf8) + Data([0xE9, 0x0A]) + Data("na".utf8) + Data([0xEF]) + Data("ve\n".utf8)),
            ("UTF-16 LE BOM", Data([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00]), "hi!", Data([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00, 0x21, 0x00])),
        ]
        for (name, onDisk, buffer, expected) in cases {
            let (doc, url) = try opened(onDisk)
            let shared = try XCTUnwrap(try doc.shareBytes(buffer), name)
            XCTAssertEqual(shared, expected, "\(name): shared bytes are not the buffer as Save would write it")
            XCTAssertEqual(try Data(contentsOf: url), onDisk, "\(name): sharing must not write the file")
            XCTAssertNotEqual(shared, onDisk, "\(name): the shared copy equals the stale disk bytes")
        }
    }

    func testAnUnencodableBufferIsRefusedNotSharedLossy() throws {
        let (doc, _) = try opened(Data("caf".utf8) + Data([0xE9, 0x0A]))      // Latin-1 (guessed)
        XCTAssertThrowsError(try doc.shareBytes("caf\u{E9} \u{1F600}\n"), "a lossy Latin-1 copy must not be shared") { error in
            guard case TextDocument.OpenError.unencodable = error else { return XCTFail("expected .unencodable, got \(error)") }
        }
    }
}
