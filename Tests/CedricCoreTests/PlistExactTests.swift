import Foundation
import Testing
@testable import CedricCore

/// A binary plist's save must be exact: Foundation silently normalizes some
/// XML (duplicate keys, a re-decoded encoding, short base64, impossible
/// dates), so the save compares the user's XML with what Foundation made.
@Suite struct PlistExactTests {
    static func wrap(_ body: String, decl: String = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>") -> String {
        "\(decl)\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n\(body)\n</plist>\n"
    }

    /// A saved binary plist on disk and the XML text it opens as.
    static func opened(_ object: Any) throws -> (url: URL, data: Data, text: String) {
        let data = try PlistFileTests.binary(object)
        return (try PlistFileTests.file(data), data, try PlistFile.xmlText(fromBinary: data))
    }

    /// The save of `text` over a file that held `object` must be refused, the file untouched.
    static func expectRefused(_ text: String, over object: Any = ["k": "v"], sourceLocation: SourceLocation = #_sourceLocation) throws {
        let (url, data, shown) = try opened(object)
        var message = ""
        do {
            _ = try PlistFile.binaryData(fromXMLText: text, original: (data, shown))
            Issue.record("saved text that Foundation would change", sourceLocation: sourceLocation)
        } catch let f as PlistFile.Failure {
            message = f.message
        }
        #expect(message.contains("save this exactly as written"), "message: \(message)", sourceLocation: sourceLocation)
        #expect(message.contains("nothing was written and the file is unchanged"), sourceLocation: sourceLocation)
        #expect(try Data(contentsOf: url) == data, sourceLocation: sourceLocation)
    }

    // MARK: FIX

    @Test func fixDuplicateKeyIsRefused() throws {
        try Self.expectRefused(Self.wrap("<dict><key>a</key><string>1</string><key>a</key><string>2</string></dict>"))
        // The message names where: root › a.
        let (_, data, shown) = try Self.opened(["k": "v"])
        do { _ = try PlistFile.binaryData(fromXMLText: Self.wrap("<dict><key>a</key><array><string>1</string><string>2</string><data>AQIDBA=</data></array></dict>"), original: (data, shown)) }
        catch let f as PlistFile.Failure { #expect(f.message.contains("(root › a › [2])"), "\(f.message)") }
    }

    @Test func fixLatin1DeclarationIsRefused() throws {
        try Self.expectRefused(Self.wrap("<dict><key>k</key><string>café</string></dict>", decl: "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>"))
    }

    @Test func fixIncompleteBase64IsRefused() throws {
        try Self.expectRefused(Self.wrap("<dict><key>d</key><data>AQIDBA=</data></dict>"))
    }

    @Test func fixImpossibleDateIsRefused() throws {
        try Self.expectRefused(Self.wrap("<dict><key>d</key><date>2024-04-31T12:00:00Z</date></dict>"))
    }

    @Test func fixNegativeZeroStaysInTheHexView() throws {
        let data = try PlistFileTests.binary(["r": -0.0])
        #expect(PlistFile.isBinaryPlist(data))
        #expect(throws: PlistFile.Failure.self) { try PlistFile.xmlText(fromBinary: data) }
        let (d, _) = try DocumentRead.read(PlistFileTests.file(data), forOpen: true)
        #expect(d.binaryPlist == nil && d.looksBinary)
    }

    // MARK: GUARD

    /// astra-564: refused although Foundation reads exactly what it says.
    @Test func anotherSpellingOfAnIntegerIsSaved() throws {
        for (typed, value) in [("+8", 8), ("008", 8), ("-08", -8), ("0", 0)] {
            let data = try PlistFile.binaryData(fromXMLText: Self.wrap("<integer>\(typed)</integer>"))
            #expect(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? Int == value, "\(typed)")
        }
        for bad in ["0x10", "8.0", "1 2", "", "99999999999999999999999"] {
            #expect(throws: (any Error).self, "\(bad)") { try PlistFile.binaryData(fromXMLText: Self.wrap("<integer>\(bad)</integer>")) }
        }
    }

    /// astra-565: text that holds a property list was taken for a second one.
    @Test func aPlistInsideCDATAIsSaved() throws {
        let inner = "<plist version=\"1.0\"><string>x</string></plist> after"
        let data = try PlistFile.binaryData(fromXMLText: Self.wrap("<string><![CDATA[\(inner)]]></string>"))
        #expect(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? String == inner)
        // A second one after the first is still refused, whatever comes before it.
        #expect(throws: (any Error).self) {
            try PlistFile.binaryData(fromXMLText: Self.wrap("<string><![CDATA[\(inner)]]></string>") + "\n" + Self.wrap("<string>y</string>"))
        }
    }

    /// Foundation keeps an integer above Int64.max exactly (an unsigned 64-bit number).
    @Test func guardIntegerAboveInt64MaxSavesExactly() throws {
        let (_, data, shown) = try Self.opened(["k": "v"])
        let text = Self.wrap("<dict><key>n</key><integer>9223372036854775808</integer></dict>")
        let saved = try PlistFile.binaryData(fromXMLText: text, original: (data, shown))
        let again = try PlistFile.xmlText(fromBinary: saved)
        #expect(again.contains("<integer>9223372036854775808</integer>"))
        #expect(try PlistFileTests.parse(saved).isEqual(["n": NSNumber(value: UInt64(9223372036854775808))] as NSDictionary))
    }

    /// Foundation keeps a string's whitespace and entities exactly.
    @Test func guardStringWhitespaceAndEntitiesRoundTrip() throws {
        let (_, data, shown) = try Self.opened(["k": "v"])
        let text = Self.wrap("<dict><key>a</key><string>  pad  </string><key>b</key><string>x &amp; y &lt;z&gt;</string><key>c</key><string><![CDATA[<raw> & ]]></string></dict>")
        let saved = try PlistFile.binaryData(fromXMLText: text, original: (data, shown))
        let o = try PlistFileTests.parse(saved) as! [String: String]
        #expect(Array(o["a"]!.unicodeScalars) == Array("  pad  ".unicodeScalars))
        #expect(Array(o["b"]!.unicodeScalars) == Array("x & y <z>".unicodeScalars))
        #expect(Array(o["c"]!.unicodeScalars) == Array("<raw> & ".unicodeScalars))
    }

    @Test func guardOrdinaryEditSavesAndReopensAsTheSameText() throws {
        let (_, data, shown) = try Self.opened(["Items": ["alpha", ["k": "v"], Data([1, 2, 3])] as [Any]])
        let edited = shown.replacingOccurrences(of: "alpha", with: "alpha beta")
        #expect(edited != shown)
        let saved = try PlistFile.binaryData(fromXMLText: edited, original: (data, shown))
        #expect(PlistFile.isBinaryPlist(saved))
        #expect(try PlistFile.xmlText(fromBinary: saved) == edited)
    }

    @Test func fixDecomposedEditSavesTheNewScalars() throws {
        let (_, data, shown) = try Self.opened(["k": "caf\u{E9}"])
        let edited = shown.replacingOccurrences(of: "\u{E9}", with: "e\u{301}")
        #expect(!edited.utf8.elementsEqual(shown.utf8))
        let saved = try PlistFile.binaryData(fromXMLText: edited, original: (data, shown))
        #expect(saved != data)
        let value = try #require(PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: String])
        #expect(Array(value["k"]!.unicodeScalars) == Array("cafe\u{301}".unicodeScalars))
    }

    @Test func fixPrecomposedEditSavesTheNewScalars() throws {
        let (_, data, shown) = try Self.opened(["k": "cafe\u{301}"])
        let edited = shown.replacingOccurrences(of: "e\u{301}", with: "\u{E9}")
        #expect(!edited.utf8.elementsEqual(shown.utf8))
        let saved = try PlistFile.binaryData(fromXMLText: edited, original: (data, shown))
        let value = try #require(PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: String])
        #expect(Array(value["k"]!.unicodeScalars) == Array("caf\u{E9}".unicodeScalars))
    }

    @Test func fixRealThatOverflowsIsRefused() throws {
        try Self.expectRefused(Self.wrap("<dict>\n\t<key>k</key>\n\t<real>1e999</real>\n</dict>"), over: ["k": 1.5])
    }

    @Test func fixNegativeRealThatOverflowsIsRefused() throws {
        try Self.expectRefused(Self.wrap("<dict>\n\t<key>k</key>\n\t<real>-1e999</real>\n</dict>"), over: ["k": 1.5])
    }

    @Test func fixRealThatUnderflowsIsRefused() throws {
        try Self.expectRefused(Self.wrap("<dict>\n\t<key>k</key>\n\t<real>1e-999</real>\n</dict>"), over: ["k": 1.5])
    }

    @Test func guardRealsInRangeSaveExactly() throws {
        for (text, value) in [("0.0", 0.0), ("-0.0", -0.0), ("1.5e300", 1.5e300), ("5e-324", 5e-324)] {
            let (_, data, shown) = try Self.opened(["k": 1.5])
            let edited = Self.wrap("<dict>\n\t<key>k</key>\n\t<real>\(text)</real>\n</dict>")
            let saved = try PlistFile.binaryData(fromXMLText: edited, original: (data, shown))
            let got = try #require((PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: Any])?["k"] as? Double)
            #expect(got.bitPattern == value.bitPattern, "\(text)")
        }
    }

    /// A file that already holds infinity must stay editable: the shown
    /// literal saves back as the same infinity, bit for bit.
    @Test func guardStoredInfinitySurvivesAnUnrelatedEdit() throws {
        let (_, data, shown) = try Self.opened(["k": Double.infinity, "s": "alpha"])
        #expect(shown.contains("alpha"))
        let edited = shown.replacingOccurrences(of: "alpha", with: "beta")
        let saved = try PlistFile.binaryData(fromXMLText: edited, original: (data, shown))
        let value = try #require(PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: Any])
        let k = try #require(value["k"] as? Double)
        #expect(k.bitPattern == Double.infinity.bitPattern)
        #expect(value["s"] as? String == "beta")
    }

    @Test func guardRealLiteralsClassify() {
        #expect(PlistExact.isZeroLiteral("0") && PlistExact.isZeroLiteral("-0.0") && PlistExact.isZeroLiteral("0e5"))
        #expect(!PlistExact.isZeroLiteral("1e-999") && !PlistExact.isZeroLiteral("0.5") && !PlistExact.isZeroLiteral("e5"))
        #expect(PlistExact.isNonFiniteLiteral("+infinity") && PlistExact.isNonFiniteLiteral("-inf") && PlistExact.isNonFiniteLiteral("nan"))
        #expect(!PlistExact.isNonFiniteLiteral("1e999"))
    }

    @Test func guardUnchangedTextWritesTheOriginalBytes() throws {
        let (_, data, shown) = try Self.opened(PlistFileTests.sample)
        #expect(try PlistFile.binaryData(fromXMLText: shown, original: (data, shown)) == data)
    }

    @Test func guardNestedValuesRoundTrip() throws {
        let object: [String: Any] = [
            "d": ["x": [1, 2.5, true, false, "s", Data([9, 8, 7]), Date(timeIntervalSinceReferenceDate: 700_000_000),
                       ["deep": [Int64.min, Int64.max, 0, -1, 1e300, -2.5e-300]] as [String: Any]] as [Any]],
            "empty": [Data](), "emptyData": Data(), "emptyString": "", "unicode": "e\u{301} é 😀",
        ]
        let (_, data, shown) = try Self.opened(object)
        let saved = try PlistFile.binaryData(fromXMLText: shown + "\n", original: (data, shown))
        #expect(try PlistFileTests.parse(saved).isEqual(PlistFileTests.parse(data)))
    }

    /// The writer backstop: 2^63 and -0.0 saved into binary read back exactly.
    @Test func guardWrittenBinaryReadsBackExactly() throws {
        let text = Self.wrap("<dict>\n\t<key>big</key>\n\t<integer>9223372036854775808</integer>\n\t<key>z</key>\n\t<real>-0.0</real>\n</dict>")
        let out = try PlistFile.binaryData(fromXMLText: text)
        let back = try PropertyListSerialization.propertyList(from: out, options: [], format: nil) as? [String: Any]
        let big = try #require(back?["big"] as? NSNumber)
        #expect(big.stringValue == "9223372036854775808")
        let z = try #require(back?["z"] as? NSNumber)
        #expect(z.doubleValue.bitPattern == (-0.0 as Double).bitPattern)
    }

    /// The writer backstop refuses bytes that don't read back as the text says.
    @Test func writerBackstopRefusesAMismatchingReread() throws {
        let expected = try PlistExact.expected(fromXML: Data(Self.wrap("<dict>\n\t<key>z</key>\n\t<real>-0.0</real>\n</dict>").utf8))
        let wrong = try PropertyListSerialization.data(fromPropertyList: ["z": 0.0], format: .binary, options: 0)
        var message = ""
        do { try PlistFile.requireWritten(wrong, matches: expected) } catch let f as PlistFile.Failure { message = f.message }
        #expect(message.contains("save this exactly as written (root › z)"), "message: \(message)")
        let garbage = Data("bplist00 not really".utf8)
        message = ""
        do { try PlistFile.requireWritten(garbage, matches: expected) } catch let f as PlistFile.Failure { message = f.message }
        #expect(message.contains("save this exactly as written (root)"), "message: \(message)")
    }
}
