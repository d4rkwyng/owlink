import Foundation
import Testing
@testable import CedricCore

/// astra-563: a binary property list with a carriage return in a string opened, but no edit could be saved.
/// Foundation writes the CR raw into the XML, and an XML parser reads a raw CR as a line feed.
@Suite struct PlistCarriageReturnTests {
    private func binary(_ object: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }

    @Test func fixAStringWithACarriageReturnCanBeEditedAndSaved() throws {
        let file = try binary(["text": "one\rtwo\r\nthree\nfour", "k\rey": "x", "other": "old"])
        let shown = try PlistFile.xmlText(fromBinary: file)
        #expect(!shown.utf8.contains(13), "no raw CR, which the editor would take for a line ending")
        #expect(shown.contains("one&#13;two&#13;\nthree\nfour"))
        let edited = shown.replacingOccurrences(of: "<string>old</string>", with: "<string>new</string>")
        #expect(edited != shown)
        let saved = try PlistFile.binaryData(fromXMLText: edited, original: (file, shown))
        let back = try PropertyListSerialization.propertyList(from: saved, options: [], format: nil) as? [String: String]
        #expect(back == ["text": "one\rtwo\r\nthree\nfour", "k\rey": "x", "other": "new"])
    }

    /// GUARD: unedited, the file keeps its bytes; text that spells out "&#13;" is not a carriage return.
    @Test func guardBytesAndSpelledOutReferencesStay() throws {
        let file = try binary(["a": "x\ry", "b": "&#13;"])
        let shown = try PlistFile.xmlText(fromBinary: file)
        #expect(shown.contains("&amp;#13;"))
        #expect(try PlistFile.binaryData(fromXMLText: shown, original: (file, shown)) == file)
        let again = try PlistFile.binaryData(fromXMLText: shown)
        #expect(try PropertyListSerialization.propertyList(from: again, options: [], format: nil) as? [String: String] == ["a": "x\ry", "b": "&#13;"])
    }
}
