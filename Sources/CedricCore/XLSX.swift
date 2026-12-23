import Foundation

/// An `.xlsx` workbook's first sheet as CSV (File › Open Sheet as CSV),
/// read with ZipArchive and Foundation's XMLParser: no third-party code.
///
/// Cells: shared strings (`t="s"`), inline strings (`t="inlineStr"`),
/// formula strings (`t="str"`), booleans (TRUE / FALSE), errors (#DIV/0!)
/// and numbers, written as stored (`3.5`, `1E-3`; a date is its serial
/// number, since number formats aren't applied). A formula's cached value
/// is used; a formula with no cached value is an empty cell. Rows and
/// columns keep their places (gaps are empty cells), and every row is as
/// wide as the widest.
///
/// The file is untrusted: `OfficeLimits` caps the zip's entries and sizes,
/// the XML's depth, and the sheet's rows, columns, cells and shared
/// strings, and a DTD is refused. Past a cap the read throws
/// `OfficeLimitError` ("too large to preview"), never crashes or hangs.
public enum XLSXSheet {
    public enum XLSXError: Error, Equatable { case noSheet }

    /// The first sheet's name and its CSV.
    public static func firstSheetCSV(_ zip: ZipArchive) throws -> (name: String, csv: String) {
        try zip.checkLimits()
        let (name, path) = try firstSheet(zip)
        guard let path, zip.entry(path) != nil else { throw XLSXError.noSheet }
        return (name ?? "Sheet1", try csv(zip, path: path, shared: sharedStrings(zip)))
    }

    /// The workbook's string table; empty when it has none.
    static func sharedStrings(_ zip: ZipArchive) throws -> [String] {
        try part(zip, "xl/sharedStrings.xml").map { try sharedStrings($0, limits: zip.limits) } ?? []
    }

    /// The sheet in the part at `path`, as CSV.
    static func csv(_ zip: ZipArchive, path: String, shared: [String]) throws -> String {
        try csv(cells(zip.contents(of: path), shared: shared, limits: zip.limits)) { size in
            guard size <= zip.limits.maxTextCharacters else { throw OfficeLimitError.tooLarge(.text) }
        }
    }

    public static func firstSheetCSV(url: URL) throws -> (name: String, csv: String) {
        try firstSheetCSV(ZipArchive(url: url))
    }

    /// The workbook's first `<sheet>` and its part, through the workbook's
    /// relationships; else `xl/worksheets/sheet1.xml`.
    static func firstSheet(_ zip: ZipArchive) throws -> (String?, String?) {
        let fallback = zip.entry("xl/worksheets/sheet1.xml") != nil ? "xl/worksheets/sheet1.xml"
            : zip.entries.map(\.name).filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }.sorted().first
        guard let wb = try part(zip, "xl/workbook.xml") else { return (nil, fallback) }
        let sheets = try XMLScan.elements(wb, named: "sheet", limits: zip.limits)
        guard let first = sheets.first else { return (nil, fallback) }
        let name = first["name"]
        guard let rid = relationshipID(first), let rels = try part(zip, "xl/_rels/workbook.xml.rels"),
              let target = try XMLScan.elements(rels, named: "Relationship", limits: zip.limits).first(where: { $0["Id"] == rid })?["Target"] else {
            return (name, fallback)
        }
        return (name, partPath(target))
    }

    /// A `<sheet>`'s r:id, whatever the prefix is bound to.
    static func relationshipID(_ sheet: [String: String]) -> String? {
        sheet.first { $0.key == "r:id" || $0.key.hasSuffix(":id") }?.value
    }

    /// A workbook relationship's target as a part name in the zip.
    static func partPath(_ target: String) -> String {
        normalize(target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target)
    }

    /// A part's bytes; nil when it is missing or damaged (as before), but a
    /// limit or unsafe-XML error is the caller's.
    static func part(_ zip: ZipArchive, _ name: String) throws -> Data? {
        guard zip.entry(name) != nil else { return nil }
        do { return try zip.contents(of: name) } catch let e as OfficeLimitError { throw e } catch { return nil }
    }

    /// "xl/worksheets/../worksheets/sheet1.xml" → "xl/worksheets/sheet1.xml".
    static func normalize(_ path: String) -> String {
        var out: [Substring] = []
        for part in path.split(separator: "/") {
            if part == ".." { _ = out.popLast() } else if part != "." { out.append(part) }
        }
        return out.joined(separator: "/")
    }

    /// The shared strings, in order (rich text runs joined). A part past
    /// the limits gives what was read before them; `sharedStrings(_:limits:)`
    /// throws instead.
    public static func sharedStrings(_ xml: Data) -> [String] {
        let d = SharedStringsParser(limits: .standard)
        try? SafeXML.parse(xml, with: d)
        return d.strings
    }

    public static func sharedStrings(_ xml: Data, limits: OfficeLimits) throws -> [String] {
        let d = SharedStringsParser(limits: limits)
        try SafeXML.parse(xml, with: d)
        return d.strings
    }

    /// The sheet's cells as rows of strings (empty when past the limits;
    /// `cells(_:shared:limits:)` throws instead).
    public static func cells(_ xml: Data, shared: [String]) -> [[String]] {
        (try? cells(xml, shared: shared, limits: .standard)) ?? []
    }

    public static func cells(_ xml: Data, shared: [String], limits: OfficeLimits) throws -> [[String]] {
        let d = SheetParser(shared: shared, limits: limits)
        try SafeXML.parse(xml, with: d)
        let width = (d.cells.keys.map(\.col).max() ?? -1) + 1
        let height = (d.cells.keys.map(\.row).max() ?? -1) + 1
        guard width > 0 else { return [] }
        // The grid is rows × columns of strings, so a lone far-away cell
        // is as costly as a full sheet.
        guard height * width <= limits.maxGridCells else { throw OfficeLimitError.tooLarge(.cells) }
        var rows = Array(repeating: Array(repeating: "", count: width), count: height)
        for (k, v) in d.cells { rows[k.row][k.col] = v }
        return rows
    }

    /// "B12" → (row 11, column 1); nil for anything else.
    public static func cellRef(_ s: String) -> (row: Int, col: Int)? {
        var col = 0, row = 0, letters = 0, digits = 0
        for u in s.utf8 {
            switch u {
            case 65...90 where digits == 0: col = col * 26 + Int(u - 64); letters += 1
            case 97...122 where digits == 0: col = col * 26 + Int(u - 96); letters += 1
            case 48...57: row = row * 10 + Int(u - 48); digits += 1
            case 36: continue // $A$1
            default: return nil
            }
            if letters > 3 || digits > 7 { return nil }
        }
        guard letters > 0, digits > 0, row > 0 else { return nil }
        return (row - 1, col - 1)
    }

    /// Rows as CSV: commas, LF line endings. A field with a comma, a quote,
    /// a line break, a semicolon, a tab, or a pipe is quoted (quotes doubled).
    public static func csv(_ rows: [[String]]) -> String {
        csv(rows) { _ in }
    }

    private static func csv(_ rows: [[String]], checkSize: (Int) throws -> Void) rethrows -> String {
        var out = ""
        var size = 0
        var firstRow = true
        for row in rows {
            defer { firstRow = false }
            // Account for the commas and final LF, including the LF of an empty row.
            size += max(1, row.count)
            try checkSize(size)
            var first = true
            for f in row {
                let startsFirstLine = firstRow && first
                if !first { out += "," }
                first = false
                try checkSize(size + f.utf8.count)
                let field = quote(f, startsFirstLine: startsFirstLine)
                size += field.utf8.count
                try checkSize(size)
                out += field
            }
            out += "\n"
        }
        return out
    }

    /// A field is quoted when it contains a comma, a quote, a line break,
    /// a semicolon, a tab, or a pipe (quotes inside are doubled). The check
    /// and the doubling walk Unicode scalars: a delimiter or a quote joined
    /// to a combining mark is one Character, and so is CRLF, while the
    /// sniffer reads UTF-16 units. The sheet viewers sniff the delimiter of
    /// this text (file name "sheet.csv": comma, tab, semicolon, and pipe,
    /// quotes respected). A bare semicolon, tab, or pipe in a cell is read
    /// as another column. `startsFirstLine`: the field opens the text; if it
    /// starts with `sep=` (any case, after an optional BOM) it is quoted too,
    /// because `CSV.dialect` takes a first line of `sep=X` (X may be the
    /// joining comma, as in `sep=,`) for Excel's delimiter hint and drops it.
    static func quote(_ f: String, startsFirstLine: Bool = false) -> String {
        let scalars = f.unicodeScalars
        guard scalars.contains(where: {
            $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == ";" || $0 == "\t" || $0 == "|"
        }) || (startsFirstLine && startsWithSepHint(scalars)) else { return f }
        var out = String.UnicodeScalarView()
        out.append("\"")
        for u in scalars {
            if u == "\"" { out.append("\"") }
            out.append(u)
        }
        out.append("\"")
        return String(out)
    }

    /// `sep=` at the start (after an optional BOM), compared by scalar:
    /// `sepHint` reads UTF-16 units, so `sep=` plus a combining mark counts.
    private static func startsWithSepHint(_ scalars: String.UnicodeScalarView) -> Bool {
        var it = scalars.makeIterator()
        var u = it.next()
        if u == "\u{FEFF}" { u = it.next() }
        for want in "sep=".unicodeScalars {
            guard let c = u, c.value < 128, Character(c).lowercased() == String(want) else { return false }
            u = it.next()
        }
        return true
    }
}

private final class SharedStringsParser: GuardedXMLDelegate {
    var strings: [String] = []
    private var current = ""
    private var inSI = false, inT = false, inRPh = false

    override func start(_ name: String, _ attributes: [String: String]) {
        switch local(name) {
        case "si": inSI = true; current = ""
        case "t" where inSI && !inRPh: inT = true
        case "rPh": inRPh = true // phonetic hints, not the text
        default: break
        }
    }

    override func end(_ name: String) {
        switch local(name) {
        case "si":
            inSI = false
            strings.append(current)
            if strings.count > limits.maxSharedStrings { fail(.sharedStrings) }
        case "t": inT = false
        case "rPh": inRPh = false
        default: break
        }
    }

    override func characters(_ string: String) { if inT { current += string } }
}

private final class SheetParser: GuardedXMLDelegate {
    struct Key: Hashable { var row: Int; var col: Int }
    let shared: [String]
    var cells: [Key: String] = [:]
    private var row = -1, col = -1, nextCol = 0
    private var type = "n"
    private var value: String?, inline: String?
    private var inV = false, inIS = false, inT = false, inRPh = false
    private var text = ""

    init(shared: [String], limits: OfficeLimits) {
        self.shared = shared
        super.init(limits: limits)
    }

    override func start(_ name: String, _ a: [String: String]) {
        switch local(name) {
        case "row":
            // `r` is untrusted: any Int, so no arithmetic before the range check.
            // A value below 1 (0, negative) is as good as none: the next row.
            if let r = a["r"].flatMap(Int.init), r >= 1 {
                if r > limits.maxRows { fail(.rows); return }
                row = r - 1
            } else {
                row += 1
            }
            nextCol = 0
            if row >= limits.maxRows { fail(.rows) }
        case "c":
            if let r = a["r"], let ref = XLSXSheet.cellRef(r) {
                row = ref.row
                col = ref.col
            } else {
                col = nextCol
            }
            nextCol = col + 1
            if col >= limits.maxColumns { fail(.columns); return }
            if row >= limits.maxRows { fail(.rows); return }
            type = a["t"] ?? "n"
            value = nil
            inline = nil
        case "v": inV = true; text = ""
        case "is": inIS = true; inline = ""
        case "t" where inIS && !inRPh: inT = true
        case "rPh": inRPh = true
        default: break
        }
    }

    override func end(_ name: String) {
        switch local(name) {
        case "v": inV = false; value = text
        case "t": inT = false
        case "is": inIS = false
        case "rPh": inRPh = false
        case "c":
            guard row >= 0, col >= 0 else { return }
            let out: String?
            switch type {
            case "s": out = value.flatMap(Int.init).flatMap { $0 >= 0 && $0 < shared.count ? shared[$0] : nil }
            case "inlineStr": out = inline ?? value
            case "b": out = value.map { $0 == "1" ? "TRUE" : "FALSE" }
            default: out = value // n, str, e: as stored (a formula's cached value)
            }
            if let out, !out.isEmpty {
                cells[Key(row: row, col: col)] = out
                if cells.count > limits.maxCells { fail(.cells) }
            }
        default: break
        }
    }

    override func characters(_ string: String) {
        if inV { text += string } else if inT { inline? += string }
    }
}

private func local(_ name: String) -> Substring {
    name.split(separator: ":").last ?? Substring(name)
}

/// The attributes of every element with this (local) name.
enum XMLScan {
    static func elements(_ xml: Data, named: String) -> [[String: String]] {
        (try? elements(xml, named: named, limits: .standard)) ?? []
    }

    static func elements(_ xml: Data, named: String, limits: OfficeLimits) throws -> [[String: String]] {
        final class D: GuardedXMLDelegate {
            let want: String
            var found: [[String: String]] = []
            init(_ w: String, limits: OfficeLimits) {
                want = w
                super.init(limits: limits)
            }
            override func start(_ name: String, _ a: [String: String]) {
                if local(name) == want { found.append(a) }
                if found.count > limits.maxSharedStrings { fail(.sharedStrings) }
            }
        }
        let d = D(named, limits: limits)
        try SafeXML.parse(xml, with: d)
        return d.found
    }
}
