import XCTest
import UIKit
import CedricCore

/// A binary property list on iOS: this open path (`TextDocument.load`) does not decode it to XML
/// (the Mac's DocumentRead does), so it must never be editable text that a save writes over the
/// file. Two layers: the open refuses it (or shows it read-only), and a save never overwrites it.
@MainActor
final class BinaryPlistSafetyTests: XCTestCase {
    /// A binary plist holding one long string: no NUL or control byte in the first 8 KB, so the
    /// binary-looking check alone does not catch it (the case that matters).
    private func plistBytes(length: Int = 9000) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: String(repeating: "a", count: length), format: .binary, options: 0)
    }

    private func writeTemp(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("p.plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func testPrecondition_theLongStringPlistLooksLikeText() throws {
        let data = try plistBytes()
        XCTAssertTrue(PlistFile.isBinaryPlist(data.prefix(8)))
        XCTAssertFalse(TextCodec.looksBinary(data), "if this ever fails, the test no longer covers the magic check")
    }

    func testOpenRefusesABinaryPlistThatLooksLikeText() throws {
        let data = try plistBytes()
        let doc = TextDocument(fileURL: try writeTemp(data))
        XCTAssertThrowsError(try doc.load(fromContents: data, ofType: nil)) { error in
            guard case TextDocument.OpenError.binary = error else { return XCTFail("expected .binary, got \(error)") }
        }
    }

    func testOpenAsTextAnywayIsNeverEditable() throws {
        let data = try plistBytes()
        let doc = TextDocument(fileURL: try writeTemp(data))
        doc.openBinaryAnyway = true
        try doc.load(fromContents: data, ofType: nil)
        XCTAssertFalse(EditGate(readModeOnOpen: false, binary: doc.openBinaryAnyway).isEditable)
    }

    /// Opened as text, edited and saved through UIDocument: nothing is written and the file is
    /// still the same valid binary plist (also covers the ordinary NUL-bearing plist).
    func testSaveNeverWritesTextOverABinaryPlist() async throws {
        for length in [9000, 100] {
            let data = try plistBytes(length: length)
            let url = try writeTemp(data)
            let doc = TextDocument(fileURL: url)
            doc.openBinaryAnyway = true
            try doc.load(fromContents: data, ofType: nil)
            doc.text = "edited text, not a property list"
            let ok = await withCheckedContinuation { c in doc.save(to: url, for: .forOverwriting) { c.resume(returning: $0) } }
            XCTAssertFalse(ok, "the save is refused (length \(length))")
            let after = try Data(contentsOf: url)
            XCTAssertEqual(after, data, "file bytes unchanged (length \(length))")
            var format = PropertyListSerialization.PropertyListFormat.xml
            let object = try PropertyListSerialization.propertyList(from: after, options: [], format: &format)
            XCTAssertEqual(format, .binary)
            XCTAssertEqual(object as? String, String(repeating: "a", count: length))
        }
    }
}
