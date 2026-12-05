import XCTest
import UIKit
import CedricCore

/// Astra round 3, item 1: typing while a save is in flight must not change the kind of a line break
/// the user never touched. The save's completion put the line-break map captured when the write began
/// back over the live one, dropping edits noted while the write ran, so the next save wrote an
/// untouched CRLF as LF in a file with mixed endings.
@MainActor
final class SaveWhileTypingLineBreaksTests: XCTestCase {
    private func wait(_ what: String, _ start: (@escaping (Bool) -> Void) -> Void) {
        let done = expectation(description: what)
        var ok = false
        start { ok = $0; done.fulfill() }
        wait(for: [done], timeout: 20)
        XCTAssertTrue(ok, what)
    }

    func testAnEditDuringASaveKeepsAnUntouchedCRLF() throws {
        let original = Data("a\r\nb\nc\n".utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("mixed.txt")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.write(to: url)
        let doc = TextDocument(fileURL: url)
        try doc.load(fromContents: original, ofType: nil)
        XCTAssertTrue(doc.mixedLineEndings)
        // First edit: "!" before "c" (a text with one CRLF among LFs).
        doc.text = "a\nb\n!c\n"
        doc.noteTextReplacement(NSRange(location: 4, length: 0), newLength: 1)
        // Save; while the write runs, the user types "X" at the very start.
        let done = expectation(description: "save in flight")
        var ok = false
        doc.save(to: url, for: .forOverwriting) { ok = $0; done.fulfill() }
        doc.text = "X" + doc.text
        doc.noteTextReplacement(NSRange(location: 0, length: 0), newLength: 1)
        wait(for: [done], timeout: 20)
        XCTAssertTrue(ok, "first save")
        XCTAssertEqual([UInt8](try Data(contentsOf: url)), Array("a\r\nb\n!c\n".utf8), "the first save wrote the text it started with")
        // The next save writes the text with the typed X: the CRLF after "a" is still a CRLF.
        wait("second save") { doc.save(to: url, for: .forOverwriting, completionHandler: $0) }
        XCTAssertEqual([UInt8](try Data(contentsOf: url)), Array("Xa\r\nb\n!c\n".utf8), "the untouched CRLF stays CRLF")
        XCTAssertEqual([UInt8](try doc.serialized(doc.text)), Array("Xa\r\nb\n!c\n".utf8))
        wait("close") { doc.close(completionHandler: $0) }
    }
}
