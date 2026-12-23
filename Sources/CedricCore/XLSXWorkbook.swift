import Foundation

/// An open `.xlsx`: its sheets in tab order, and any one of them as CSV
/// (see `XLSXSheet` for what is read, and the limits on untrusted files).
///
/// The file stays open while this is in use. Reads are one at a time and
/// can come from any thread; the string table is read once and kept.
public final class XLSXWorkbook: @unchecked Sendable {
    public struct Sheet: Sendable, Equatable {
        public var name: String
        /// A sheet that is one chart and has no cells.
        public var isChart: Bool
        /// Its part in the zip; nil when the workbook doesn't say.
        var path: String?
    }

    /// Never empty. Sheets hidden in Excel are left out, as Excel does
    /// (unless every one is hidden).
    public let sheets: [Sheet]
    private let zip: ZipArchive
    private let lock = NSLock()
    private var shared: [String]?

    public convenience init(url: URL) throws { try self.init(ZipArchive(url: url)) }

    public init(_ zip: ZipArchive) throws {
        try zip.checkLimits()
        self.zip = zip
        sheets = try XLSXSheet.sheets(zip)
        guard !sheets.isEmpty else { throw XLSXSheet.XLSXError.noSheet }
    }

    /// One sheet as CSV: "" for one with no cells.
    public func csv(_ sheet: Sheet) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        // Starts a new read: each sheet has the whole inflate budget.
        try zip.checkLimits()
        if sheet.isChart { return "" }
        guard let path = sheet.path, zip.entry(path) != nil else { throw XLSXSheet.XLSXError.noSheet }
        let strings = try shared ?? XLSXSheet.sharedStrings(zip)
        shared = strings
        return try XLSXSheet.csv(zip, path: path, shared: strings)
    }
}

extension XLSXSheet {
    /// The workbook's visible sheets, through its relationships. A workbook
    /// that lists none, or can't be read, still gives its first sheet part.
    static func sheets(_ zip: ZipArchive) throws -> [XLSXWorkbook.Sheet] {
        let listed = try part(zip, "xl/workbook.xml").map { try XMLScan.elements($0, named: "sheet", limits: zip.limits) } ?? []
        guard !listed.isEmpty else {
            let (name, path) = try firstSheet(zip)
            return path.map { [.init(name: name ?? "Sheet1", isChart: false, path: $0)] } ?? []
        }
        var relationships: [String: [String: String]] = [:]
        for r in try part(zip, "xl/_rels/workbook.xml.rels").map({ try XMLScan.elements($0, named: "Relationship", limits: zip.limits) }) ?? [] {
            if let id = r["Id"], relationships[id] == nil { relationships[id] = r }
        }
        let parts = Set(zip.entries.map(\.name))
        let all = listed.enumerated().map { i, sheet in
            let relationship = relationshipID(sheet).flatMap { relationships[$0] }
            let numbered = "xl/worksheets/sheet\(i + 1).xml"
            return (hidden: sheet["state"].map { $0 != "visible" } ?? false,
                    sheet: XLSXWorkbook.Sheet(name: sheet["name"] ?? "Sheet\(i + 1)",
                                              isChart: relationship?["Type"]?.hasSuffix("/chartsheet") ?? false,
                                              path: relationship?["Target"].map(partPath) ?? (parts.contains(numbered) ? numbered : nil)))
        }
        let visible = all.filter { !$0.hidden }
        return (visible.isEmpty ? all : visible).map(\.sheet)
    }
}
