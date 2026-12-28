import Foundation

/// Binary property lists (`bplist00`): shown and edited as XML text, saved
/// back as binary so the file keeps its format. Foundation does the parsing
/// and writing (PropertyListSerialization); this adds the checks around it.
///
/// A file that can't be shown as XML without loss (a date with fractions
/// of a second, which XML keeps to the whole second) is not converted: it
/// stays a binary file, in the hex view, so a save can never change what
/// the file says. (XML spells a keyed archive's UIDs as `CF$UID`
/// dictionaries, which read back as UIDs.)
public enum PlistFile {
    public static let magic: [UInt8] = Array("bplist00".utf8)
    /// Larger files stay in the hex view.
    public static let maxBytes = 32 * 1024 * 1024

    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
        public var failureReason: String? { message }
    }

    public static func isBinaryPlist<D: Collection>(_ prefix: D) -> Bool where D.Element == UInt8 {
        prefix.count >= magic.count && zip(prefix, magic).allSatisfy { $0 == $1 }
    }

    /// HEAD's text for Compare with Last Commit and the gutter marks: a
    /// binary property list as the XML text the editor shows for it, so an
    /// unchanged one compares equal (astra-389); any other blob decoded as
    /// the tab's text is. Nil when the bytes aren't text.
    public static func gitBaseText(_ data: Data, encoding: TextEncoding) -> String? {
        if isBinaryPlist(data.prefix(magic.count)), data.count <= maxBytes, let xml = try? xmlText(fromBinary: data) {
            return xml
        }
        return (TextCodec.decode(data, as: encoding) ?? TextCodec.decode(data))?.text
    }

    /// The XML property list text (LF line endings) for a binary plist.
    public static func xmlText(fromBinary data: Data) throws -> String {
        var format = PropertyListSerialization.PropertyListFormat.binary
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        } catch {
            throw Failure(message: String(localized: "This isn’t a valid binary property list."))
        }
        guard format == .binary else { throw Failure(message: String(localized: "This isn’t a binary property list.")) }
        var xml: Data
        do {
            xml = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        } catch {
            throw Failure(message: String(localized: "This property list has a value XML can’t show."))
        }
        // A carriage return is only ever inside a string or key here, and
        // Foundation writes it raw. XML reads a raw one as a line feed, so a
        // later save was refused as inexact; as a reference it stays one.
        if xml.contains(13) { xml = Data(String(decoding: xml, as: UTF8.self).utf8.flatMap { $0 == 13 ? Array("&#13;".utf8) : [$0] }) }
        // The XML must read back as the same property list. A date with
        // fractions of a second, for one, comes back cut to the whole second.
        var back = PropertyListSerialization.PropertyListFormat.xml
        // Compared bit for bit (isEqual accepts -0.0 for 0.0, and more).
        guard let again = try? PropertyListSerialization.propertyList(from: xml, options: [], format: &back),
              PlistExact.identical(object, again) else {
            throw Failure(message: String(localized: "This property list can’t be shown as XML without losing part of it."))
        }
        return String(decoding: xml, as: UTF8.self)
    }

    /// The binary property list for XML text, or a failure saying what is
    /// wrong with the text. Only XML property lists are accepted: the
    /// older NeXT-style text (`{ a = b; }`) is not what this file was.
    /// `original`: the file as it was read and the XML text shown for it.
    /// Text still equal to that is saved as the original bytes (a save that
    /// changed nothing changes no byte; Foundation orders a dictionary's
    /// keys differently from run to run).
    public static func binaryData(fromXMLText text: String, original: (data: Data, text: String)? = nil) throws -> Data {
        // Byte-for-byte, not String ==: that is canonical equivalence, so an
        // edit from é (U+00E9) to e + U+0301 would count as no change and
        // the file would keep the old bytes.
        if let original, original.text.utf8.elementsEqual(text.utf8) { return original.data }
        if isNoPlist(text) {
            throw Failure(message: String(localized: "The file is a binary property list, and this text isn’t a property list, so nothing was written and the file is unchanged. To keep the text, save it in another file with Save As."))
        }
        // Foundation's parser stops at </plist> and ignores whatever follows,
        // so typed-in junk would be dropped on save without a word.
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("</plist>") else {
            throw Failure(message: String(localized: "This isn’t a valid XML property list: it must end with </plist>, so nothing was written and the file is unchanged."))
        }
        // One plist only: Foundation reads the first and ignores a second
        // pasted after it, which a save would then drop without a word.
        if hasContentAfterFirstPlist(text) {
            throw Failure(message: String(localized: "This XML holds more than one property list (there is more after the first </plist>), so nothing was written and the file is unchanged. Remove the extra one or save it in its own file."))
        }
        let bytes = Data(text.utf8)
        var format = PropertyListSerialization.PropertyListFormat.xml
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: bytes, options: [], format: &format)
        } catch {
            throw Failure(message: String(localized: "This isn’t a valid XML property list, so nothing was written and the file is unchanged. \(detail(error).trimmingCharacters(in: .whitespaces))"))
        }
        guard format == .xml else {
            throw Failure(message: String(localized: "This must be an XML property list (it starts with <?xml …>), so nothing was written and the file is unchanged."))
        }
        let expected = try requireExact(text, object: object)
        let out: Data
        do {
            out = try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
        } catch {
            throw Failure(message: String(localized: "This property list can’t be saved in binary form, so nothing was written and the file is unchanged. \(detail(error).trimmingCharacters(in: .whitespaces))"))
        }
        try requireWritten(out, matches: expected)
        return out
    }

    /// Backstop on the writer: the binary bytes about to be written must read
    /// back as exactly the values the text says (an integer past Int64.max,
    /// -0.0), or nothing is written.
    static func requireWritten(_ out: Data, matches expected: PlistExact.Node) throws {
        var format = PropertyListSerialization.PropertyListFormat.binary
        let path: [String]?
        if let back = try? PropertyListSerialization.propertyList(from: out, options: [], format: &format),
           format == .binary, let node = try? PlistExact.node(of: back) {
            path = PlistExact.firstDifference(expected, node)
        } else {
            path = ["root"]
        }
        if let path { throw refuseInexact(PlistExact.describe(path)) }
    }

    private static func refuseInexact(_ what: String) -> Failure {
        Failure(message: String(localized: "Owlink can’t save this exactly as written (\(what)), so nothing was written and the file is unchanged."))
    }

    /// Whether anything but white space or comments follows the first
    /// `</plist>` (comments and CDATA are cut first: either may hold the tag as text).
    static func hasContentAfterFirstPlist(_ text: String) -> Bool {
        let bare = text.replacingOccurrences(of: "<!--[\\s\\S]*?-->|<!\\[CDATA\\[[\\s\\S]*?\\]\\]>", with: "", options: .regularExpression)
        guard let end = bare.range(of: "</plist>") else { return false }
        return !bare[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Refuses text Foundation read differently from what it says (see PlistExact):
    /// the file is never changed by a normalization nobody asked for.
    private static func requireExact(_ text: String, object: Any) throws -> PlistExact.Node {
        let refuse = refuseInexact
        if let enc = PlistExact.declaredEncoding(text), enc.uppercased() != "UTF-8" {
            throw refuse(String(localized: "the XML declares encoding \(enc), not UTF-8"))
        }
        do {
            let expected = try PlistExact.expected(fromXML: Data(text.utf8))
            if let diff = PlistExact.firstDifference(expected, try PlistExact.node(of: object)) {
                throw refuse(PlistExact.describe(diff))
            }
            return expected
        } catch let m as PlistExact.Mismatch {
            throw refuse(PlistExact.describe(m.path))
        }
    }

    /// Foundation's own words for what failed (it names the line).
    private static func detail(_ error: Error) -> String {
        let ns = error as NSError
        let said = ((ns.userInfo[NSDebugDescriptionErrorKey] as? String) ?? ns.localizedDescription).trimmingCharacters(in: .whitespacesAndNewlines)
        // A sentence of its own: the alert goes on with another one.
        return said.hasSuffix(".") || said.hasSuffix("!") || said.hasSuffix("?") ? said : said + "."
    }

    /// What a binary plist's text becomes once it is saved: the XML
    /// regenerated from the bytes just written. A binary plist keeps no
    /// comments or formatting, so the tab must show what the file now says
    /// (else the tab differs from the disk and looks saved). Nil when the
    /// text is already that. `range` is the part of `shown` to replace
    /// (common prefix and suffix kept, so the caret and undo stay small).
    public struct Regenerated: Equatable, Sendable {
        public let range: NSRange
        public let replacement: String
        public let text: String

        /// Where a caret at `offset` of the old text goes.
        public func caret(_ offset: Int) -> Int {
            if offset <= range.location { return offset }
            if offset >= NSMaxRange(range) { return offset + (replacement as NSString).length - range.length }
            return range.location + (replacement as NSString).length
        }
    }

    public static func regenerated(fromSaved data: Data, shown: String) -> Regenerated? {
        guard let text = try? xmlText(fromBinary: data), text != shown else { return nil }
        let a = Array(shown.utf16), b = Array(text.utf16)
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var q = 0
        while q < a.count - p, q < b.count - p, a[a.count - 1 - q] == b[b.count - 1 - q] { q += 1 }
        let rep = String(decoding: b[p..<(b.count - q)], as: UTF16.self)
        return Regenerated(range: NSRange(location: p, length: a.count - p - q), replacement: rep, text: text)
    }

    public static var formattingNote: String {
        String(localized: "Comments and formatting aren’t kept in a binary property list.")
    }

    /// Whether the file starts with the `bplist00` magic.
    public static func hasMagic(_ url: URL) -> Bool {
        isBinaryPlist(SpecialFile.head(of: url, count: magic.count))
    }

    /// The save-time backstop: a tab that is not a binary-plist tab must
    /// never replace a file that is a binary plist on disk with text,
    /// however the tab came to hold its text (an encoding reopen, Follow
    /// File, a path nobody thought of). Throws before anything is written.
    public static func guardSave(to url: URL, tabIsBinaryPlist: Bool) throws {
        guard !tabIsBinaryPlist, hasMagic(url) else { return }
        throw Failure(message: String(localized: "“\(url.lastPathComponent)” is a binary property list; Owlink won’t overwrite it as text. Nothing was written."))
    }

    /// Whether a save of `text` to `url` writes a binary plist: a binary-plist tab does, but for text that is no
    /// property list at all, saved to another file than the tab's own. Undo of a reload brings such text back when
    /// another app turned the file into a binary plist, and it could then be saved nowhere (astra-215). Over the
    /// tab's own file it stays refused, and `guardSave` keeps it off any other binary plist.
    public static func savesAsBinary(tabIsBinaryPlist: Bool, text: String, to url: URL, tabFile: URL?) -> Bool {
        guard tabIsBinaryPlist else { return false }
        guard let tabFile, isNoPlist(text) else { return true }
        return url.resolvingSymlinksInPath().path == tabFile.resolvingSymlinksInPath().path
    }

    private static func isNoPlist(_ text: String) -> Bool {
        (text as NSString).range(of: "<plist", options: .literal).location == NSNotFound
    }

    /// Whether a restored tab saves as a binary plist. The format comes from
    /// the file as read just now (`fromRead`, DecodedText.binaryPlist != nil),
    /// never from the session alone: the file may have been converted while
    /// Owlink was quit. Only unsaved text restored from a buffer (no read
    /// backed it) takes the saved flag, and only if the file on disk is
    /// still a binary plist, or is gone: Save then makes it again as it was
    /// (astra-105: it came back as XML).
    public static func restoredFormat(fromRead: Bool, savedAsBinary: Bool, hasBuffer: Bool, url: URL?) -> Bool {
        if fromRead { return true }
        guard savedAsBinary, hasBuffer, let url else { return false }
        if hasMagic(url) { return true }
        // Gone, not only unreadable. A link that leads nowhere counts as gone, as a save through it does.
        var st = stat()
        return stat(url.path, &st) != 0 && errno == ENOENT
    }

    /// A binary plist file, read for opening: its XML text and the stamp
    /// of the file those bytes came from. Nil when the file isn't a
    /// binary plist that converts (it then stays a binary file).
    public static func load(_ url: URL) -> (text: String, data: Data, stamp: DiskStamp)? {
        // The header first: any other file isn't read for this.
        guard hasMagic(url),
              let (data, read) = try? TextCodec.snapshotStamped(of: url, maxBytes: maxBytes),
              isBinaryPlist(data), let text = try? xmlText(fromBinary: data) else { return nil }
        var stamp = read
        stamp.digest = ContentHasher.digest(of: data)
        return (text, data, stamp)
    }
}
