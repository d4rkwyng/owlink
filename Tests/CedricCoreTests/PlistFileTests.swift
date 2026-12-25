import Foundation
import Testing
@testable import CedricCore

/// Binary property lists open as XML text and save back as binary
/// (PlistFile, DocumentRead). Real files in a temp folder.
@Suite struct PlistFileTests {
    static var sample: [String: Any] { [
        "Name": "Owlink", "Count": 42, "Big": Int64(1) << 40, "Pi": 3.14159, "On": true,
        "List": ["a", 1, false, Data([0, 1, 2, 0xFF])], "Nested": ["k": "é😀 <&>", "empty": [String]()],
        "When": Date(timeIntervalSinceReferenceDate: 600_000_000),
    ] }

    static func binary(_ object: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }

    static func parse(_ data: Data) throws -> NSObject {
        var f = PropertyListSerialization.PropertyListFormat.binary
        return try PropertyListSerialization.propertyList(from: data, options: [], format: &f) as! NSObject
    }

    static func file(_ data: Data, name: String = "t.plist") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test func detectsTheHeader() {
        #expect(PlistFile.isBinaryPlist(Array("bplist00xyz".utf8)))
        #expect(!PlistFile.isBinaryPlist(Array("bplist0".utf8)))
        #expect(!PlistFile.isBinaryPlist(Array("<?xml version".utf8)))
    }

    @Test func roundTripBinaryToTextToBinaryKeepsTheData() throws {
        let original = try Self.binary(Self.sample)
        let text = try PlistFile.xmlText(fromBinary: original)
        #expect(text.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        #expect(text.contains("<key>Name</key>") && text.contains("é😀 &lt;&amp;&gt;"))
        #expect(!text.contains("\r"))
        // Edited or not, what comes back is the same property list.
        let back = try PlistFile.binaryData(fromXMLText: text)
        #expect(PlistFile.isBinaryPlist(back))
        #expect(try Self.parse(back).isEqual(Self.parse(original)))
        // Unchanged text: the very bytes of the file.
        #expect(try PlistFile.binaryData(fromXMLText: text, original: (original, text)) == original)
    }

    @Test func anEditedTextIsWrittenAsBinary() throws {
        let original = try Self.binary(Self.sample)
        let text = try PlistFile.xmlText(fromBinary: original)
        let edited = text.replacingOccurrences(of: "<integer>42</integer>", with: "<integer>43</integer>")
        #expect(edited != text)
        let back = try PlistFile.binaryData(fromXMLText: edited, original: (original, text))
        #expect(back != original)
        #expect(PlistFile.isBinaryPlist(back))
        let dict = try #require(Self.parse(back) as? NSDictionary)
        #expect(dict["Count"] as? Int == 43)
        #expect(dict["Name"] as? String == "Owlink")
    }

    @Test func invalidTextIsRefusedWithAMessage() throws {
        let text = try PlistFile.xmlText(fromBinary: Self.binary(Self.sample))
        for bad in [text.replacingOccurrences(of: "</dict>", with: ""), "", "just words",
                    text.replacingOccurrences(of: "<integer>42</integer>", with: "<integer>forty-two</integer>")] {
            do {
                _ = try PlistFile.binaryData(fromXMLText: bad)
                Issue.record("accepted: \(bad.prefix(40))")
            } catch let e as PlistFile.Failure {
                #expect(e.message.contains("unchanged"))
                #expect(SaveFailure.text(for: e, saving: URL(fileURLWithPath: "/tmp/a.plist"), offer: .saveAs).detail.contains("nothing was written"))
            }
        }
        // The old NeXT text form is a plist too, but not this file's form.
        #expect(throws: PlistFile.Failure.self) { try PlistFile.binaryData(fromXMLText: "{ a = b; }") }
    }

    @Test func opensThroughDocumentReadAsXmlAndKeepsTheOriginalBytes() throws {
        let original = try Self.binary(Self.sample)
        let url = try Self.file(original)
        for forOpen in [true, false] {
            let (d, stamp) = try DocumentRead.read(url, forOpen: forOpen)
            #expect(d.looksBinary == false)
            #expect(d.binaryPlist == original)
            #expect(d.text.contains("<key>Count</key>") && d.encoding == .utf8 && d.lineEnding == .lf)
            #expect(stamp?.size == original.count)
        }
        // Reload passes the tab's encoding: still the plist.
        let (again, _) = try DocumentRead.read(url, encoding: .utf8)
        #expect(again.binaryPlist == original)
    }

    @Test func textAndOtherBinaryFilesAreNotPlists() throws {
        let xml = try PropertyListSerialization.data(fromPropertyList: Self.sample, format: .xml, options: 0)
        let (x, _) = try DocumentRead.read(Self.file(xml), forOpen: true)
        #expect(x.binaryPlist == nil && x.text.hasPrefix("<?xml"))
        let (b, _) = try DocumentRead.read(Self.file(Data([0x89, 0x50, 0, 0, 1, 2, 3, 0, 0, 9])), forOpen: true)
        #expect(b.binaryPlist == nil && b.looksBinary)
        // bplist00 magic with garbage after: stays a binary file.
        let (g, _) = try DocumentRead.read(Self.file(Data("bplist00".utf8) + Data([0, 0, 0, 1, 2, 3])), forOpen: true)
        #expect(g.binaryPlist == nil && g.looksBinary)
    }

    @Test func aPlistXmlCannotShowStaysBinary() throws {
        // Fractions of a second would be cut by the XML form.
        let frac = try Self.binary(["d": Date(timeIntervalSinceReferenceDate: 600_000_000.25)])
        #expect(throws: PlistFile.Failure.self) { try PlistFile.xmlText(fromBinary: frac) }
        let (d, _) = try DocumentRead.read(Self.file(frac), forOpen: true)
        #expect(d.binaryPlist == nil && d.looksBinary)
    }

    @Test func aKeyedArchiveStaysBinaryBecauseXMLCannotKeepItsUIDs() throws {
        // XML spells a UID as a CF$UID dictionary, which reads back as a
        // dictionary, so a save would change the archive: not converted.
        let archive = try NSKeyedArchiver.archivedData(withRootObject: ["a": "b"] as NSDictionary, requiringSecureCoding: true)
        #expect(PlistFile.isBinaryPlist(archive))
        #expect(throws: PlistFile.Failure.self) { try PlistFile.xmlText(fromBinary: archive) }
        let (d, _) = try DocumentRead.read(Self.file(archive, name: "a.archive"), forOpen: true)
        #expect(d.binaryPlist == nil && d.looksBinary)
    }

    /// A bplist whose first 8 KB look like text (a 10,000-character first
    /// string; the NUL-heavy trailer is at the end) used to open as text.
    @Test func aPlistWhoseFirstBytesLookLikeTextStillOpensAsAPlist() throws {
        let long = String(repeating: "abcdefghij", count: 1000)
        let original = try Self.binary(["Long": long, "N": 1])
        #expect(!TextCodec.looksBinary(original), "the fixture's first 8 KB look like text")
        let url = try Self.file(original)
        for forOpen in [true, false] {
            let (d, _) = try DocumentRead.read(url, forOpen: forOpen)
            #expect(d.binaryPlist == original, "forOpen \(forOpen)")
            #expect(d.text.contains(long) && !d.looksBinary)
            // Round trip: an edit saves as binary and parses back.
            let back = try PlistFile.binaryData(fromXMLText: d.text.replacingOccurrences(of: "<integer>1</integer>", with: "<integer>2</integer>"))
            #expect(PlistFile.isBinaryPlist(back))
            #expect((try Self.parse(back) as? NSDictionary)?["N"] as? Int == 2)
        }
    }

    @Test func aTextFileThatStartsWithTheMagicIsNotASaveableTextTab() throws {
        let url = try Self.file(Data(("bplist00" + String(repeating: " just ascii text\n", count: 500)).utf8))
        for forOpen in [true, false] {
            let (d, _) = try DocumentRead.read(url, forOpen: forOpen)
            #expect(d.binaryPlist == nil)
            #expect(d.looksBinary, "held: no text tab, so no save (forOpen \(forOpen))")
        }
        // Without the magic, the same text is an ordinary text file.
        let plain = try Self.file(Data(String(repeating: "just ascii text\n", count: 500).utf8))
        #expect(try DocumentRead.read(plain, forOpen: true).0.looksBinary == false)
    }

    @Test func aRestoredTabTakesItsFormatFromTheFileRead() throws {
        let bin = try Self.file(Self.binary(Self.sample))
        let xml = try Self.file(PropertyListSerialization.data(fromPropertyList: Self.sample, format: .xml, options: 0))
        // Fresh read of a file converted to XML while Owlink was quit: not binary, whatever the session says.
        #expect(PlistFile.restoredFormat(fromRead: false, savedAsBinary: true, hasBuffer: false, url: xml) == false)
        #expect(PlistFile.restoredFormat(fromRead: false, savedAsBinary: true, hasBuffer: true, url: xml) == false)
        // A fresh read of a binary plist is binary.
        #expect(PlistFile.restoredFormat(fromRead: true, savedAsBinary: false, hasBuffer: false, url: bin))
        // Unsaved text from a buffer, file still a binary plist: binary.
        #expect(PlistFile.restoredFormat(fromRead: false, savedAsBinary: true, hasBuffer: true, url: bin))
        #expect(!PlistFile.restoredFormat(fromRead: false, savedAsBinary: false, hasBuffer: true, url: bin))
        #expect(!PlistFile.restoredFormat(fromRead: false, savedAsBinary: true, hasBuffer: true, url: nil))
        // The file is gone (astra-105): its unsaved text is still a binary plist's, and saves as one.
        let gone = bin.deletingLastPathComponent().appendingPathComponent("gone-\(UUID().uuidString).plist")
        #expect(PlistFile.restoredFormat(fromRead: false, savedAsBinary: true, hasBuffer: true, url: gone))
        #expect(!PlistFile.restoredFormat(fromRead: false, savedAsBinary: false, hasBuffer: true, url: gone))
        #expect(!PlistFile.restoredFormat(fromRead: false, savedAsBinary: true, hasBuffer: false, url: gone))
        // The file as read after the conversion is XML text, which saves as it is.
        let (d, _) = try DocumentRead.read(xml)
        #expect(d.binaryPlist == nil && d.text.hasPrefix("<?xml"))
    }

    @Test func aPlistWithUTF16StringsOpensAsAPlist() throws {
        // A long run of é is stored as UTF-16BE: the file passes for UTF-16 text.
        let long = String(repeating: "é", count: 6000)
        let original = try Self.binary(["S": long])
        let url = try Self.file(original)
        print("premise: looksBinary=\(TextCodec.looksBinary(original)) guessUTF16 text=\(TextCodec.decode(original)?.encoding as Any)")
        for forOpen in [true, false] {
            let (d, _) = try DocumentRead.read(url, forOpen: forOpen)
            #expect(d.binaryPlist == original, "forOpen \(forOpen)")
            #expect(d.text.contains(long))
        }
        let (d, _) = try DocumentRead.read(url)
        let edited = d.text.replacingOccurrences(of: "<key>S</key>", with: "<key>T</key>")
        let back = try PlistFile.binaryData(fromXMLText: edited)
        #expect((try Self.parse(back) as? NSDictionary)?["T"] as? String == long)
    }

    @Test func reopeningAPlistWithAnEncodingKeepsItAPlistOrHeld() throws {
        let long = String(repeating: "abcdefghij", count: 1000)
        let original = try Self.binary(["Long": long, "N": 1])
        let url = try Self.file(original)
        for enc in TextEncoding.allCases {
            let r = try? DocumentRead.read(url, encoding: enc)
            if let (d, _) = r {
                #expect(d.binaryPlist == original || d.looksBinary, "\(enc): a text tab that could save")
            }
        }
    }

    @Test func savingTextOverABinaryPlistIsRefused() throws {
        let original = try Self.binary(Self.sample)
        let url = try Self.file(original)
        #expect(PlistFile.hasMagic(url))
        // A text tab, whatever way it got its text: refused, file untouched.
        #expect(throws: PlistFile.Failure.self) { try PlistFile.guardSave(to: url, tabIsBinaryPlist: false) }
        do { try PlistFile.guardSave(to: url, tabIsBinaryPlist: false) } catch let e as PlistFile.Failure {
            #expect(e.message.contains("binary property list") && e.message.contains("Nothing was written"))
        }
        #expect(try Data(contentsOf: url) == original)
        // A plist tab, a new path, an ordinary text file, a missing file: allowed.
        try PlistFile.guardSave(to: url, tabIsBinaryPlist: true)
        try PlistFile.guardSave(to: url.deletingLastPathComponent().appendingPathComponent("new.txt"), tabIsBinaryPlist: false)
        try PlistFile.guardSave(to: Self.file(Data("hello".utf8), name: "a.txt"), tabIsBinaryPlist: false)
    }

    @Test func followIsRefusedForABinaryPlist() throws {
        // The app refuses Follow File on hasMagic (EditorTools.toggleFollow).
        #expect(try PlistFile.hasMagic(Self.file(Self.binary(Self.sample))))
        #expect(try !PlistFile.hasMagic(Self.file(Data("a log line\n".utf8), name: "a.log")))
        #expect(!PlistFile.hasMagic(URL(fileURLWithPath: "/nonexistent/x")))
    }

    /// Foundation stops at </plist>: text typed after it used to be dropped
    /// by a "successful" save (the VM's `<oops`).
    @Test func textAfterTheClosingTagIsRefusedNotDropped() throws {
        let original = try Self.binary(Self.sample)
        let text = try PlistFile.xmlText(fromBinary: original)
        // The save sequence: a valid edit saved, then junk typed at the end.
        let first = text.replacingOccurrences(of: "<integer>42</integer>", with: "<integer>43</integer>")
        let saved = try PlistFile.binaryData(fromXMLText: first, original: (original, text))
        for junk in ["<oops", "oops", "<!-- c -->", "</dict>"] {
            do {
                _ = try PlistFile.binaryData(fromXMLText: first + junk, original: (saved, first))
                Issue.record("accepted trailing \(junk)")
            } catch let e as PlistFile.Failure {
                #expect(e.message.contains("</plist>") || e.message.contains("unchanged"))
            }
        }
        // Trailing whitespace is fine.
        _ = try PlistFile.binaryData(fromXMLText: first + "\n\n  \n", original: (saved, first))
    }

    @Test func refusalTextIsWholeSentences() throws {
        let text = try PlistFile.xmlText(fromBinary: Self.binary(Self.sample))
        do { _ = try PlistFile.binaryData(fromXMLText: text.replacingOccurrences(of: "</dict>", with: "")) } catch let e as PlistFile.Failure {
            let t = SaveFailure.text(for: e, saving: URL(fileURLWithPath: "/tmp/a.plist"), offer: .saveAs)
            #expect(t.detail.contains(". Your text"), "\(t.detail)")
        }
    }

    /// A comment typed into the XML is not in the binary file: after the save
    /// the tab must show what the file says (the VM's `<!-- note -->`).
    @Test func afterASaveTheTabShowsWhatTheBinaryFileSays() throws {
        let original = try Self.binary(Self.sample)
        let text = try PlistFile.xmlText(fromBinary: original)
        let commented = text.replacingOccurrences(of: "<key>Name</key>", with: "<!-- note -->\n\t<key>Name</key>")
        #expect(commented != text)
        let saved = try PlistFile.binaryData(fromXMLText: commented, original: (original, text))
        let r = try #require(PlistFile.regenerated(fromSaved: saved, shown: commented))
        // Applying the replacement gives the XML of the written bytes, without the comment.
        let applied = (commented as NSString).replacingCharacters(in: r.range, with: r.replacement)
        #expect(applied == r.text && !applied.contains("note"))
        #expect(applied == (try PlistFile.xmlText(fromBinary: saved)))
        // Only the comment's span is replaced.
        #expect(r.range.length == ("<!-- note -->\n\t" as NSString).length && r.replacement.isEmpty)
        // Carets: before stays, after shifts back, inside lands at the edit.
        #expect(r.caret(3) == 3)
        #expect(r.caret(NSMaxRange(r.range) + 10) == r.range.location + 10)
        #expect(r.caret(r.range.location + 2) == r.range.location)
        // Nothing to change when the text is already what the file says (no note, no edit).
        #expect(PlistFile.regenerated(fromSaved: saved, shown: r.text) == nil)
        #expect(PlistFile.regenerated(fromSaved: original, shown: text) == nil)
        // Bytes that aren't a plist: no change either.
        #expect(PlistFile.regenerated(fromSaved: Data([1, 2, 3]), shown: text) == nil)
    }

    /// astra-215: ⌘Z after a reload into a binary plist can bring back text that is no plist. It is refused over that
    /// file, byte for byte unchanged, and saved as text in another one, but never over another binary plist.
    @Test func textThatIsNoPlistIsSavedInAnotherFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("noplist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let own = dir.appendingPathComponent("a.plist"), link = dir.appendingPathComponent("link.plist")
        let other = dir.appendingPathComponent("b.txt"), third = dir.appendingPathComponent("c.plist")
        let bytes = try PropertyListSerialization.data(fromPropertyList: ["who": "beta"], format: .binary, options: 0)
        try bytes.write(to: own)
        try bytes.write(to: third)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: own)
        let read = try #require(PlistFile.load(own))
        let notes = "plain notes\n"
        /// As EditorDocument.write does it; whether the tab is a binary plist after it.
        func save(_ text: String, to url: URL) throws -> Bool {
            let asPlist = PlistFile.savesAsBinary(tabIsBinaryPlist: true, text: text, to: url, tabFile: own)
            try BinaryHeldPolicy.checkBeforeWrite(to: url, tabFile: own, binaryBlocksSave: false, confirmedReplace: url != own,
                                                  editingAllowed: false, tabIsBinaryPlist: asPlist)
            try PlistFile.guardSave(to: url, tabIsBinaryPlist: asPlist)
            let data = asPlist ? try PlistFile.binaryData(fromXMLText: text, original: (read.data, read.text)) : Data(text.utf8)
            try DocumentWrite.write(data, to: url)
            return asPlist
        }
        for url in [own, link] {
            let e = #expect(throws: PlistFile.Failure.self) { _ = try save(notes, to: url) }
            #expect(e?.message.contains("Save As") == true)
        }
        #expect(throws: PlistFile.Failure.self) { _ = try save(notes, to: third) }
        #expect(try Data(contentsOf: own) == bytes && Data(contentsOf: third) == bytes)
        #expect(try !save(notes, to: other), "the tab is a text file now")
        #expect(try Data(contentsOf: other) == Data(notes.utf8))
        // XML, whole or being edited, is still a binary plist's.
        #expect(throws: PlistFile.Failure.self) { _ = try save("<plist><dict>", to: dir.appendingPathComponent("d.plist")) }
        #expect(try save(read.text, to: dir.appendingPathComponent("e.plist")))
        #expect(!PlistFile.savesAsBinary(tabIsBinaryPlist: false, text: notes, to: own, tabFile: own))
    }

    @Test func sessionRemembersTheFormat() throws {
        var tab = SessionTab()
        tab.binaryPlist = true
        let data = try JSONEncoder().encode(tab)
        #expect(try JSONDecoder().decode(SessionTab.self, from: data).binaryPlist == true)
        tab.binaryPlist = nil
        #expect(try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(tab)).binaryPlist == nil)
    }
}
