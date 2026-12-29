import Foundation
import Testing
@testable import CedricCore

/// astra-655: "valid XML but not a valid plist" names the tag a plist does not have, and is gone once it is fixed.
@Suite struct OwlPlistTagNameTests {
    private func plist(_ body: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n\(body)\n</dict>\n</plist>\n"
    }
    private func hint(_ text: String) -> OwlHint? {
        OwlLanguageRulesTests.check(text, language: "xml", fileName: "a.plist", facts: OwlDocumentFacts()).first { $0.id == ConfigRules.xmlInvalidID }
    }

    @Test func theWarningNamesTheTagAPlistDoesNotHave() throws {
        let h = try #require(hint(plist("  <key>Age</key>\n  <number>30</number>")))
        #expect(h.title == "This plist is valid XML but not a valid plist.")
        #expect(h.detail?.contains("<number>") == true, "\(String(describing: h.detail))")
        // Show Me goes to it, and a comment before it doesn't shift the place.
        let text = plist("  <!-- <number> -->\n  <key>Age</key>\n  <number>30</number>")
        let r = try #require(hint(text)?.range)
        #expect(r == (text as NSString).range(of: "number", options: .backwards, range: NSRange(location: 0, length: (text as NSString).range(of: "</number>").location)))
    }

    @Test func theWarningIsGoneOnceTheTagIsFixed() {
        #expect(hint(plist("  <key>Age</key>\n  <integer>30</integer>")) == nil)
    }

    @Test func aKeyWithoutAValueKeepsTheGeneralWording() throws {
        let h = try #require(hint(plist("  <key>Age</key>")))
        #expect(h.detail?.contains("a <key> without a value") == true, "\(String(describing: h.detail))")
    }

    @Test func tagsInCommentsAndRealPlistTagsAreNotNamed() {
        #expect(ConfigRules.unknownPlistTag(in: plist("<!-- <number>1</number> -->\n<key>A</key><true/>")) == nil)
        #expect(ConfigRules.unknownPlistTag(in: plist("<key>A</key><data>AAEC</data><date>2026-12-15T00:00:00Z</date><real>1.5</real>")) == nil)
        #expect(ConfigRules.unknownPlistTag(in: plist("<key>A</key><float>1.5</float>"))?.name == "float")
    }
}
