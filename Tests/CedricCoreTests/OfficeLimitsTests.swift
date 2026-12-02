import Compression
import Foundation
import Testing
@testable import CedricCore

/// A zip writer for fixtures: stored or deflated parts, and sizes the
/// directory can lie about. (The reader doesn't check CRCs, so none are
/// written.) Lets a test build an oversized or hostile file in memory
/// instead of committing a binary.
enum MiniZip {
    struct Part {
        var name: String
        var data: Data
        var deflate = false
        /// What the directory and local header claim, when not the truth.
        var declaredSize: Int?
    }

    static func part(_ name: String, _ text: String, deflate: Bool = false) -> Part {
        Part(name: name, data: Data(text.utf8), deflate: deflate)
    }

    static func deflated(_ d: Data) -> Data {
        guard !d.isEmpty else { return Data() }
        var dst = [UInt8](repeating: 0, count: d.count + d.count / 8 + 1024)
        let n = d.withUnsafeBytes { src in
            compression_encode_buffer(&dst, dst.count, src.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB)
        }
        return Data(dst[0..<n])
    }

    static func build(_ parts: [Part]) -> Data {
        var out = Data(), central = Data()
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16((v >> 16) & 0xFFFF) }
        for p in parts {
            let body = p.deflate ? deflated(p.data) : p.data
            let size = p.declaredSize ?? p.data.count
            let method = p.deflate ? 8 : 0
            let name = Array(p.name.utf8)
            let offset = out.count
            out.append(contentsOf: u32(0x0403_4B50) + u16(20) + u16(0) + u16(method) + u16(0) + u16(0x21) + u32(0)
                       + u32(body.count) + u32(size) + u16(name.count) + u16(0) + name)
            out.append(body)
            central.append(contentsOf: u32(0x0201_4B50) + u16(20) + u16(20) + u16(0) + u16(method) + u16(0) + u16(0x21) + u32(0)
                           + u32(body.count) + u32(size) + u16(name.count) + u16(0) + u16(0) + u16(0) + u16(0) + u32(0) + u32(offset) + name)
        }
        let cdOffset = out.count
        out.append(central)
        out.append(contentsOf: u32(0x0605_4B50) + u16(0) + u16(0) + u16(parts.count) + u16(parts.count) + u32(central.count) + u32(cdOffset) + u16(0))
        return out
    }
}

enum Fixtures {
    static let ns = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
    static let workbook = """
    <?xml version="1.0" encoding="UTF-8"?><workbook \(ns) xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
    """
    static let rels = """
    <?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>
    """
    static func sheet(rows: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet \(ns)><sheetData>\(rows)</sheetData></worksheet>"
    }
    static let smallSheet = sheet(rows: "<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>")

    static func xlsx(sheet: String = smallSheet, shared: String? = nil, workbook: String = workbook, extra: [MiniZip.Part] = []) -> Data {
        var parts = [MiniZip.part("[Content_Types].xml", "<Types/>"), MiniZip.part("xl/workbook.xml", workbook),
                     MiniZip.part("xl/_rels/workbook.xml.rels", rels), MiniZip.part("xl/worksheets/sheet1.xml", sheet, deflate: true)]
        if let shared { parts.append(MiniZip.part("xl/sharedStrings.xml", shared, deflate: true)) }
        return MiniZip.build(parts + extra)
    }

    static func docxBody(_ inner: String) -> String {
        "<?xml version=\"1.0\"?><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(inner)</w:body></w:document>"
    }
    static let smallDocx = docxBody("<w:p><w:r><w:t>Hello</w:t></w:r></w:p>")

    static func docx(body: String = smallDocx, extra: [MiniZip.Part] = []) -> Data {
        MiniZip.build([MiniZip.part("[Content_Types].xml", "<Types/>"), MiniZip.part("word/document.xml", body, deflate: true)] + extra)
    }

    static func filler(_ n: Int) -> [MiniZip.Part] {
        (0..<n).map { MiniZip.part("media/f\($0).bin", "x") }
    }

    /// "A", "B", … "Z", "AA" for a 0-based column.
    static func column(_ n: Int) -> String {
        var n = n + 1, s = ""
        while n > 0 { n -= 1; s = String(UnicodeScalar(UInt8(65 + n % 26))) + s; n /= 26 }
        return s
    }

    static func csv(_ data: Data) throws -> String { try XLSXSheet.firstSheetCSV(ZipArchive(data: data)).csv }
    static func text(_ data: Data) throws -> String { try DocxText.text(ZipArchive(data: data)) }
}

/// Untrusted-input limits for the `.xlsx` and `.docx` readers
/// (`OfficeLimits`): each cap is hit by a fixture built here, and the
/// reader throws `OfficeLimitError` quickly, with no crash.
@Suite(.offPool) struct OfficeLimitsTests {
    typealias F = Fixtures

    @Test func ordinaryFilesReadUnderTheLimits() throws {
        #expect(try F.csv(F.xlsx()) == "1\n")
        #expect(try F.text(F.docx()) == "Hello\n")
    }

    // MARK: Entry count

    @Test func entryCountIsCapped() throws {
        let base = 4 // parts the minimal files already hold
        let xlsx = F.xlsx(extra: F.filler(OfficeLimits.standard.maxEntries - base + 1))
        #expect(try ZipArchive(data: xlsx).entries.count == OfficeLimits.standard.maxEntries + 1)
        #expect(throws: OfficeLimitError.tooLarge(.entries)) { try F.csv(xlsx) }
        let docx = F.docx(extra: F.filler(OfficeLimits.standard.maxEntries - 2 + 1))
        #expect(throws: OfficeLimitError.tooLarge(.entries)) { try F.text(docx) }
        // At the limit it still reads.
        #expect(try F.csv(F.xlsx(extra: F.filler(OfficeLimits.standard.maxEntries - base))) == "1\n")
        #expect(try F.text(F.docx(extra: F.filler(OfficeLimits.standard.maxEntries - 2))) == "Hello\n")
    }

    // MARK: Total uncompressed size

    @Test func declaredTotalSizeIsCapped() throws {
        // Two parts that declare 300 MiB each (a zip bomb's directory): refused before anything is inflated.
        let lies = (0..<2).map { MiniZip.Part(name: "media/big\($0).bin", data: Data("x".utf8), declaredSize: 300 << 20) }
        #expect(throws: OfficeLimitError.tooLarge(.declaredTotalSize)) { try F.csv(F.xlsx(extra: lies)) }
        #expect(throws: OfficeLimitError.tooLarge(.declaredTotalSize)) { try F.text(F.docx(extra: lies)) }
    }

    @Test func onePartOverTheCapIsNotInflated() throws {
        // 65 MiB of real zeros, deflated to a few dozen KB: a zip bomb in miniature.
        let zeros = String(repeating: " ", count: OfficeLimits.standard.maxPartBytes + (1 << 20))
        #expect(throws: OfficeLimitError.tooLarge(.partSize)) { try F.csv(F.xlsx(sheet: F.sheet(rows: zeros))) }
        #expect(throws: OfficeLimitError.tooLarge(.partSize)) { try F.text(F.docx(body: F.docxBody(zeros))) }
    }

    @Test func aPartThatLiesAboutItsSizeIsStoppedWhileInflating() throws {
        // Declares 1,000 bytes, inflates to 8 MiB.
        let real = Data(String(repeating: " ", count: 8 << 20).utf8)
        let liar = MiniZip.Part(name: "word/document.xml", data: real, deflate: true, declaredSize: 1_000)
        let docx = MiniZip.build([MiniZip.part("[Content_Types].xml", "<Types/>"), liar])
        #expect(throws: OfficeLimitError.tooLarge(.inflatedSize)) { try F.text(docx) }
        let sheetLiar = MiniZip.Part(name: "xl/worksheets/sheet1.xml", data: real, deflate: true, declaredSize: 1_000)
        let xlsx = MiniZip.build([MiniZip.part("xl/workbook.xml", F.workbook), MiniZip.part("xl/_rels/workbook.xml.rels", F.rels), sheetLiar])
        #expect(throws: OfficeLimitError.tooLarge(.inflatedSize)) { try F.csv(xlsx) }
    }

    @Test func theInflateBudgetIsSharedAcrossParts() throws {
        var small = OfficeLimits()
        small.maxInflatedBytes = 1 << 20
        let a = MiniZip.Part(name: "a.xml", data: Data(repeating: 0x20, count: 600_000), deflate: true)
        let b = MiniZip.Part(name: "b.xml", data: Data(repeating: 0x20, count: 600_000), deflate: true)
        let zip = try ZipArchive(data: MiniZip.build([a, b]), limits: small)
        #expect(try zip.contents(of: "a.xml").count == 600_000)
        #expect(throws: OfficeLimitError.tooLarge(.inflatedSize)) { try zip.contents(of: "b.xml") }
    }

    // MARK: XML nesting and DTDs

    @Test func xmlNestingIsCapped() throws {
        let deep = String(repeating: "<x>", count: 100) + String(repeating: "</x>", count: 100)
        #expect(throws: OfficeLimitError.tooLarge(.xmlDepth)) { try F.csv(F.xlsx(sheet: F.sheet(rows: deep))) }
        #expect(throws: OfficeLimitError.tooLarge(.xmlDepth)) { try F.csv(F.xlsx(shared: "<sst \(F.ns)>\(deep)</sst>")) }
        #expect(throws: OfficeLimitError.tooLarge(.xmlDepth)) { try F.text(F.docx(body: F.docxBody(deep))) }
    }

    static let lolz = """
    <?xml version="1.0"?>
    <!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">]>
    """

    @Test func dtdsAndEntitiesAreRefused() throws {
        let sheet = Self.lolz + "<worksheet \(F.ns)><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>&lol2;</t></is></c></row></sheetData></worksheet>"
        #expect(throws: OfficeLimitError.unsafeXML) { try F.csv(F.xlsx(sheet: sheet)) }
        #expect(throws: OfficeLimitError.unsafeXML) { try F.csv(F.xlsx(workbook: Self.lolz + F.workbook)) }
        #expect(throws: OfficeLimitError.unsafeXML) { try F.csv(F.xlsx(shared: Self.lolz + "<sst \(F.ns)><si><t>&lol2;</t></si></sst>")) }
        let xxe = "<?xml version=\"1.0\"?><!DOCTYPE d [<!ENTITY x SYSTEM \"file:///etc/passwd\">]>" + F.smallDocx.replacingOccurrences(of: "Hello", with: "&x;")
        #expect(throws: OfficeLimitError.unsafeXML) { try F.text(F.docx(body: xxe)) }
        // A comment ahead of the DOCTYPE doesn't hide it; neither does a long one past the screened prolog.
        #expect(throws: OfficeLimitError.unsafeXML) { try F.text(F.docx(body: "<!-- hi -->" + xxe)) }
        let longComment = "<!--" + String(repeating: "a", count: 70_000) + "-->"
        #expect(throws: OfficeLimitError.unsafeXML) { try F.text(F.docx(body: longComment + xxe)) }
        // UTF-16 can't be screened as bytes: refused.
        let utf16 = Data([0xFF, 0xFE]) + F.smallDocx.data(using: .utf16LittleEndian)!
        #expect(throws: OfficeLimitError.unsafeXML) { try F.text(MiniZip.build([MiniZip.Part(name: "word/document.xml", data: utf16)])) }
        // The public non-throwing readers read nothing from it, and never resolve the entity.
        #expect(DocxText.paragraphs(Data(xxe.utf8)) == "")
        #expect(XLSXSheet.cells(Data(sheet.utf8), shared: []) == [])
        // A plain comment and a declaration are fine.
        #expect(try F.text(F.docx(body: "<!-- fine -->" + F.smallDocx.replacingOccurrences(of: "<?xml version=\"1.0\"?>", with: ""))) == "Hello\n")
    }

    // MARK: Sheet size

    @Test func rowCountIsCapped() throws {
        func rows(_ n: Int) -> String { (1...n).map { "<row r=\"\($0)\"><c r=\"A\($0)\"><v>1</v></c></row>" }.joined() }
        let max = OfficeLimits.standard.maxRows
        #expect(throws: OfficeLimitError.tooLarge(.rows)) { try F.csv(F.xlsx(sheet: F.sheet(rows: rows(max + 1)))) }
        #expect(try F.csv(F.xlsx(sheet: F.sheet(rows: rows(max)))).split(separator: "\n").count == max)
        // A single cell far down is a million-row grid too.
        let far = "<row r=\"1000000\"><c r=\"A1000000\"><v>1</v></c></row>"
        #expect(throws: OfficeLimitError.tooLarge(.rows)) { try F.csv(F.xlsx(sheet: F.sheet(rows: far))) }
    }

    @Test func columnCountIsCapped() throws {
        let max = OfficeLimits.standard.maxColumns
        let wide = "<row r=\"1\">" + (0...max).map { "<c r=\"\(F.column($0))1\"><v>1</v></c>" }.joined() + "</row>"
        #expect(throws: OfficeLimitError.tooLarge(.columns)) { try F.csv(F.xlsx(sheet: F.sheet(rows: wide))) }
        // Cells with no references count along the row, too.
        let bare = "<row>" + String(repeating: "<c><v>1</v></c>", count: max + 1) + "</row>"
        #expect(throws: OfficeLimitError.tooLarge(.columns)) { try F.csv(F.xlsx(sheet: F.sheet(rows: bare))) }
    }

    @Test func theGridIsCappedByItsArea() throws {
        // Two cells in opposite corners of an allowed rows × columns box: 100,000 × 2,000 cells of grid.
        let l = OfficeLimits.standard
        let corners = "<row r=\"1\"><c r=\"A1\"><v>1</v></c></row><row r=\"\(l.maxRows)\"><c r=\"\(F.column(l.maxColumns - 1))\(l.maxRows)\"><v>1</v></c></row>"
        #expect(throws: OfficeLimitError.tooLarge(.cells)) { try F.csv(F.xlsx(sheet: F.sheet(rows: corners))) }
    }

    @Test func cellCountIsCapped() throws {
        var small = OfficeLimits()
        small.maxCells = 10
        let rows = (1...20).map { "<row r=\"\($0)\"><c r=\"A\($0)\"><v>1</v></c></row>" }.joined()
        #expect(throws: OfficeLimitError.tooLarge(.cells)) { try XLSXSheet.cells(Data(F.sheet(rows: rows).utf8), shared: [], limits: small) }
        #expect(OfficeLimits.standard.maxCells == 2_000_000)
    }

    @Test func sharedStringCountIsCapped() throws {
        let n = OfficeLimits.standard.maxSharedStrings
        let sst = "<sst \(F.ns)>" + String(repeating: "<si><t>a</t></si>", count: n + 1) + "</sst>"
        #expect(throws: OfficeLimitError.tooLarge(.sharedStrings)) { try F.csv(F.xlsx(shared: sst)) }
        let ok = "<sst \(F.ns)>" + String(repeating: "<si><t>a</t></si>", count: n) + "</sst>"
        #expect(try F.csv(F.xlsx(shared: ok)) == "1\n")
    }

    @Test func docxTextLengthIsCapped() throws {
        let big = String(repeating: "a", count: OfficeLimits.standard.maxTextCharacters + 1)
        #expect(throws: OfficeLimitError.tooLarge(.text)) { try F.text(F.docx(body: F.docxBody("<w:p><w:r><w:t>\(big)</w:t></w:r></w:p>"))) }
    }

    @Test func limitErrorsCarryAMessage() {
        #expect(String(describing: OfficeLimitError.tooLarge(.rows)).contains("too large to preview"))
        #expect(!String(describing: OfficeLimitError.unsafeXML).isEmpty)
    }
}

/// Opening a file for the viewers never changes it: the same bytes, the
/// same modification date, and no new file beside it, whether the read
/// succeeds or stops at a limit.
@Suite(.offPool) struct ViewerReadOnlyCoreTests {
    typealias F = Fixtures

    private func stamp(_ url: URL) throws -> (Data, Date?, [String]) {
        (try Data(contentsOf: url), try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
         try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).sorted())
    }

    /// Writes the file with a modification date long ago, so that a rewrite (even one with the same bytes) shows.
    private func write(_ data: Data, _ name: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: url.path)
        return url
    }

    private func unchanged(_ url: URL, _ label: String, _ body: () throws -> Void) throws {
        let before = try stamp(url)
        #expect(before.1 == Date(timeIntervalSince1970: 1_000_000_000), "\(label) fixture date")
        try? body()
        let after = try stamp(url)
        #expect(after.0 == before.0, "\(label) bytes")
        #expect(after.1 == before.1, "\(label) modification date")
        #expect(after.2 == before.2, "\(label) directory listing")
    }

    @Test func xlsxGridPathLeavesTheFileAlone() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ok = try write(F.xlsx(shared: "<sst \(F.ns)><si><t>a</t></si></sst>"), "book.xlsx", in: dir)
        try unchanged(ok, "xlsx plan") { _ = ViewerPlan.plan(url: ok) }
        try unchanged(ok, "xlsx grid") { _ = try XLSXSheet.firstSheetCSV(url: ok) }
        #expect(try XLSXSheet.firstSheetCSV(url: ok).csv == "1\n")
        let big = try write(F.xlsx(extra: F.filler(6_000)), "big.xlsx", in: dir)
        try unchanged(big, "xlsx past a limit") { _ = try XLSXSheet.firstSheetCSV(url: big) }
        let dtd = try write(F.xlsx(workbook: OfficeLimitsTests.lolz + F.workbook), "dtd.xlsx", in: dir)
        try unchanged(dtd, "xlsx with a DTD") { _ = try XLSXSheet.firstSheetCSV(url: dtd) }
    }

    @Test func docxOpenAsTextPathLeavesTheFileAlone() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ok = try write(F.docx(), "letter.docx", in: dir)
        try unchanged(ok, "docx plan") { _ = ViewerPlan.plan(url: ok) }
        try unchanged(ok, "docx text") { _ = try DocxText.text(url: ok) }
        #expect(try DocxText.text(url: ok) == "Hello\n")
        let big = try write(F.docx(extra: F.filler(6_000)), "big.docx", in: dir)
        try unchanged(big, "docx past a limit") { _ = try DocxText.text(url: big) }
    }

    @Test func routingEveryKindLeavesTheFileAlone() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files: [(String, Data)] = [("a.pdf", Data("%PDF-1.7\n%%EOF\n".utf8)), ("b.png", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + [UInt8](repeating: 0, count: 32))),
                                       ("c.txt", Data("hi".utf8)), ("d.bin", Data([0, 1, 2, 3, 0xFF, 0xFE, 0, 0]))]
        for (name, data) in files {
            let url = try write(data, name, in: dir)
            try unchanged(url, name) { _ = ViewerPlan.plan(url: url) }
        }
    }
}
