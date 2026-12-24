import Foundation

/// Limits for reading an untrusted `.xlsx` or `.docx` (a zip of XML parts)
/// for the viewers. A hostile file must end in a clear "too large to
/// preview" error, never a crash, a hang or an out-of-memory kill.
///
/// The numbers are generous for real documents and safe on an iPhone:
///
/// - `maxFileBytes` 1 GiB: the file itself, checked from its size before
///   a byte is read (a file this big is not an Office document, and on a
///   volume that can't be memory-mapped it would be read whole).
/// - `maxEntries` 5,000: a real workbook or letter has tens of parts; a
///   zip with thousands is a stress file.
/// - `maxDeclaredTotalBytes` 512 MiB: the sum of the sizes the zip's
///   directory declares for all its parts. A zip bomb says so here; a real
///   document with big embedded images (which we never inflate) fits.
/// - `maxPartBytes` 32 MiB: one part, inflated (a sheet of 500,000 cells
///   is about 15 MiB of XML).
/// - `maxInflatedBytes` 64 MiB: everything actually inflated for one
///   read (`checkLimits()` starts a read), summed. The inflater enforces this while it runs, so a part
///   that lies about its size (declares 1 KB, inflates to 1 GB) is stopped
///   at the declared size, not trusted.
/// - `maxXMLDepth` 64: OOXML nests under 20 deep; deep nesting is how an
///   XML parser's stack is attacked.
/// - `maxRows` 100,000, `maxColumns` 2,000, `maxGridCells` 1,000,000: a
///   sheet's bounding grid is held in memory (rows × columns of strings,
///   about 16 MB at the limit) and then rendered as CSV. At the limits the
///   process holds the part (up to 32 MiB), its cells and the grid, which
///   stays well inside an iPhone's budget.
/// - `maxCells` 500,000: cells with a value.
/// - `maxSharedStrings` 500,000: the workbook's string table.
/// - `maxTextCharacters` 16 Mi: the text extracted from a `.docx` or the CSV rendered from an `.xlsx`.
///
/// External entities and DTDs are always refused (`SafeXML`): OOXML parts
/// never have a DOCTYPE.
public struct OfficeLimits: Sendable, Equatable {
    public var maxFileBytes = 1 << 30
    public var maxEntries = 5_000
    public var maxDeclaredTotalBytes = 512 << 20
    public var maxPartBytes = 32 << 20
    public var maxInflatedBytes = 64 << 20
    public var maxXMLDepth = 64
    public var maxRows = 100_000
    public var maxColumns = 2_000
    public var maxGridCells = 1_000_000
    public var maxCells = 500_000
    public var maxSharedStrings = 500_000
    public var maxTextCharacters = 16 << 20

    public static let standard = OfficeLimits()
    public init() {}
}

/// Which limit a file went past.
public enum OfficeLimit: String, Sendable, Equatable {
    case fileSize, entries, declaredTotalSize, partSize, inflatedSize, xmlDepth, rows, columns, cells, sharedStrings, text
}

/// A file that is too large (or too deeply nested) to preview safely, or
/// whose XML has a DTD / entity declaration. The viewers show "too large
/// to preview" and offer Quick Look.
public enum OfficeLimitError: Error, Equatable, CustomStringConvertible {
    case tooLarge(OfficeLimit)
    /// A DOCTYPE or entity declaration (or an encoding we won't screen).
    case unsafeXML

    public var description: String {
        switch self {
        case .tooLarge(let limit): return "too large to preview (\(limit.rawValue))"
        case .unsafeXML: return "its XML has a DTD or an unusual encoding"
        }
    }
}

extension OfficeLimitError {
    /// Why a workbook's first sheet can't open as text.
    public func asTextMessage(name: String) -> String {
        switch self {
        case .tooLarge: return String(localized: "“\(name)”’s first sheet is too large to open as text (\(reason())).")
        case .unsafeXML: return String(localized: "“\(name)”’s first sheet can’t be opened as text (\(reason())).")
        }
    }

    /// Why, in words for a person and without enum names: "more than 5,000
    /// parts". For `.unsafeXML`, what was found instead.
    public func reason(limits l: OfficeLimits = .standard) -> String {
        func n(_ v: Int) -> String {
            var s = String(v), out = ""
            while s.count > 3 { out = "," + s.suffix(3) + out; s = String(s.dropLast(3)) }
            return s + out
        }
        func size(_ bytes: Int) -> String { bytes >= 1 << 30 ? "\(bytes >> 30) GiB" : "\(bytes >> 20) MiB" }
        switch self {
        case .unsafeXML: return "it has a document type declaration or an encoding Owlink doesn’t read"
        case .tooLarge(let limit):
            switch limit {
            case .fileSize: return "the file is larger than \(size(l.maxFileBytes))"
            case .entries: return "more than \(n(l.maxEntries)) parts"
            case .declaredTotalSize: return "its parts add up to more than \(size(l.maxDeclaredTotalBytes))"
            case .partSize: return "one part is larger than \(size(l.maxPartBytes))"
            case .inflatedSize: return "it expands to more than \(size(l.maxInflatedBytes))"
            case .xmlDepth: return "its XML is nested more than \(l.maxXMLDepth) levels deep"
            case .rows: return "more than \(n(l.maxRows)) rows"
            case .columns: return "more than \(n(l.maxColumns)) columns"
            case .cells: return "more than \(n(l.maxCells)) cells, or a sheet area over \(n(l.maxGridCells)) cells"
            case .sharedStrings: return "more than \(n(l.maxSharedStrings)) shared strings"
            case .text: return "more than \(n(l.maxTextCharacters >> 20)) million characters of text"
            }
        }
    }
}

/// The XMLParser entry point for untrusted parts: refuses a DTD before
/// parsing, never resolves external entities, and lets the delegate's
/// depth and size checks abort the parse.
enum SafeXML {
    /// Throws `OfficeLimitError.unsafeXML` for a document with a DOCTYPE
    /// (the only place an entity can be declared), or whose first byte is
    /// not ASCII-compatible `<` after an optional UTF-8 BOM and white
    /// space (UTF-16 / UTF-32 / EBCDIC would hide a DOCTYPE from the
    /// screen below; OOXML is UTF-8).
    static func screen(_ xml: Data) throws {
        // Only the prolog matters; a prolog longer than 64 KiB is refused.
        let bytes = Array(xml.prefix(64 * 1024))
        let truncated = xml.count > bytes.count
        var i = 0
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { i = 3 }
        func has(_ s: String, at p: Int) -> Bool {
            let u = Array(s.utf8)
            return p + u.count <= bytes.count && Array(bytes[p..<(p + u.count)]) == u
        }
        func skip(past s: String, from p: Int) -> Int? {
            let u = Array(s.utf8)
            var q = p
            while q + u.count <= bytes.count {
                if bytes[q] == u[0], Array(bytes[q..<(q + u.count)]) == u { return q + u.count }
                q += 1
            }
            return nil
        }
        // Prolog: white space, <?xml ...?>, comments, then the root element.
        while true {
            while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
            guard i < bytes.count else { if truncated { throw OfficeLimitError.unsafeXML }; return } // empty: the parser reports it
            guard bytes[i] == 0x3C, i + 1 < bytes.count, bytes[i + 1] != 0 else { throw OfficeLimitError.unsafeXML }
            if has("<?", at: i) {
                if has("<?xml", at: i), let end = skip(past: "?>", from: i + 2) {
                    // Only UTF-8 is screened above: another declared encoding would
                    // make the parser switch decoders after the screen.
                    let decl = String(decoding: bytes[i..<end], as: UTF8.self).lowercased()
                    if let r = decl.range(of: "encoding") {
                        let rest = decl[r.upperBound...]
                        if let q = rest.firstIndex(where: { $0 == "\"" || $0 == "'" }) {
                            let after = rest[rest.index(after: q)...]
                            if let close = after.firstIndex(of: rest[q]), after[..<close] != "utf-8" { throw OfficeLimitError.unsafeXML }
                        } else { throw OfficeLimitError.unsafeXML }
                    }
                }
                guard let end = skip(past: "?>", from: i + 2) else { if truncated { throw OfficeLimitError.unsafeXML }; return }
                i = end
            } else if has("<!--", at: i) {
                guard let end = skip(past: "-->", from: i + 4) else { if truncated { throw OfficeLimitError.unsafeXML }; return }
                i = end
            } else if has("<!", at: i) {
                throw OfficeLimitError.unsafeXML // <!DOCTYPE, <!ENTITY, anything else
            } else {
                return // the root element
            }
        }
    }

    /// Parses `xml` into `delegate`, throwing what the screen or the
    /// delegate's limits found. Malformed XML is not an error here (the
    /// delegate keeps what it read), as before.
    static func parse(_ xml: Data, with delegate: GuardedXMLDelegate) throws {
        try screen(xml)
        let parser = XMLParser(data: xml)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        delegate.parser = parser
        parser.parse()
        delegate.parser = nil
        if let violation = delegate.violation { throw violation }
    }
}

/// An XMLParser delegate with a depth cap. Subclasses override `start`,
/// `end` and `characters`, and call `fail` to abort with a limit error.
class GuardedXMLDelegate: NSObject, XMLParserDelegate {
    let limits: OfficeLimits
    fileprivate(set) var violation: OfficeLimitError?
    fileprivate weak var parser: XMLParser?
    private var depth = 0

    init(limits: OfficeLimits) {
        self.limits = limits
        super.init()
    }

    final func fail(_ limit: OfficeLimit) {
        if violation == nil { violation = .tooLarge(limit) }
        parser?.abortParsing()
    }

    func start(_ name: String, _ attributes: [String: String]) {}
    func end(_ name: String) {}
    func characters(_ string: String) {}

    final func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        depth += 1
        guard depth <= limits.maxXMLDepth else { fail(.xmlDepth); return }
        start(name, attributes)
    }

    final func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        end(name)
    }

    final func parser(_ parser: XMLParser, foundCharacters string: String) { characters(string) }
}
