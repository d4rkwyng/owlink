import Compression
import Foundation
import Testing
import zlib
@testable import CedricCore

/// A zip writer for fixtures: stored or deflated parts, and sizes the
/// directory can lie about. Lets a test build an oversized or hostile file in memory
/// instead of committing a binary.
enum MiniZip {
    struct Part {
        var name: String
        var data: Data
        var deflate = false
        /// What the directory and local header claim, when not the truth.
        var declaredSize: Int?
        /// The CRC the directory claims, when not the true one.
        var crc: UInt32?
        var flags = 0
        /// A Unix mode (the entry is then marked as made on Unix).
        var mode: Int?
        /// MS-DOS date and time.
        var dosDate = 0x21, dosTime = 0
        /// Extra field bytes for the directory.
        var extra: [UInt8] = []
        /// The name's bytes, when not UTF-8.
        var rawName: [UInt8]?
        /// The directory's 32-bit sizes and offset say "see the zip64 field".
        var zip64 = false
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

    static func build(_ parts: [Part], zip64: Bool = false) -> Data {
        var out = Data(), central = Data()
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16((v >> 16) & 0xFFFF) }
        func u64(_ v: Int) -> [UInt8] { u32(v & 0xFFFF_FFFF) + u32(v >> 32) }
        for p in parts {
            let body = p.deflate ? deflated(p.data) : p.data
            let size = p.declaredSize ?? p.data.count
            let method = p.deflate ? 8 : 0
            let name = p.rawName ?? Array(p.name.utf8)
            let offset = out.count
            let crc = Int(p.crc ?? p.data.withUnsafeBytes { UInt32(truncatingIfNeeded: zlib.crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))) })
            let extra = p.zip64 ? u16(1) + u16(24) + u64(size) + u64(body.count) + u64(offset) + p.extra : p.extra
            func field(_ v: Int) -> [UInt8] { u32(p.zip64 ? 0xFFFF_FFFF : v) }
            out.append(contentsOf: u32(0x0403_4B50) + u16(20) + u16(p.flags) + u16(method) + u16(p.dosTime) + u16(p.dosDate) + u32(crc)
                       + u32(body.count) + u32(size) + u16(name.count) + u16(0) + name)
            out.append(body)
            var record: [UInt8] = u32(0x0201_4B50) + u16(p.mode == nil ? 20 : 20 | 3 << 8) + u16(20) + u16(p.flags) + u16(method)
            record += u16(p.dosTime) + u16(p.dosDate) + u32(crc) + field(body.count) + field(size)
            record += u16(name.count) + u16(extra.count) + u16(0) + u16(0) + u16(0) + u32((p.mode ?? 0) << 16) + field(offset)
            central.append(contentsOf: record + name + extra)
        }
        let cdOffset = out.count
        out.append(central)
        if zip64 {
            let at = out.count
            out.append(contentsOf: u32(0x0606_4B50) + u64(44) + u16(45) + u16(45) + u32(0) + u32(0) + u64(parts.count) + u64(parts.count))
            out.append(contentsOf: u64(central.count) + u64(cdOffset) + u32(0x0706_4B50) + u32(0) + u64(at) + u32(1))
            out.append(contentsOf: u32(0x0605_4B50) + u32(0) + u32(0xFFFF_FFFF) + u32(0xFFFF_FFFF) + u32(0xFFFF_FFFF) + u16(0))
            return out
        }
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
        // And at the default (500,000), with real cells: 501 rows of 1,000 cells, one over.
        let row = "<row>" + String(repeating: "<c><v>1</v></c>", count: 1_000) + "</row>"
        let max = OfficeLimits.standard.maxCells
        #expect(max == 500_000)
        #expect(throws: OfficeLimitError.tooLarge(.cells)) { try F.csv(F.xlsx(sheet: F.sheet(rows: String(repeating: row, count: 500) + "<row><c><v>1</v></c></row>"))) }
        #expect(try F.csv(F.xlsx(sheet: F.sheet(rows: String(repeating: row, count: 500)))).split(separator: "\n").count == 500)
    }

    @Test func sharedStringCountIsCapped() throws {
        let n = OfficeLimits.standard.maxSharedStrings
        let sst = "<sst \(F.ns)>" + String(repeating: "<si><t>a</t></si>", count: n + 1) + "</sst>"
        #expect(throws: OfficeLimitError.tooLarge(.sharedStrings)) { try F.csv(F.xlsx(shared: sst)) }
        let ok = "<sst \(F.ns)>" + String(repeating: "<si><t>a</t></si>", count: n) + "</sst>"
        #expect(try F.csv(F.xlsx(shared: ok)) == "1\n")
    }

    @Test func repeatedSharedStringExceedsCSVTextLimit() throws {
        let text = String(repeating: "é", count: 128)
        let shared = "<sst \(F.ns)><si><t>\(text)&quot;</t></si></sst>"
        let cells = String(repeating: #"<c t="s"><v>0</v></c>"#, count: 32)
        let data = F.xlsx(sheet: F.sheet(rows: "<row>\(cells)</row>"), shared: shared)
        let field = "\"\(text)\"\"\""
        var small = OfficeLimits()
        // Each quoted field is followed by either a comma or the final LF.
        small.maxTextCharacters = 32 * (field.utf8.count + 1) - 1
        let zip = try ZipArchive(data: data, limits: small)
        #expect(throws: OfficeLimitError.tooLarge(.text)) { try XLSXSheet.firstSheetCSV(zip) }
    }

    @Test func csvWithinTextLimitIsUnchanged() throws {
        let sheet = F.sheet(rows: #"<row><c r="B2" t="str"><v>é,"x"</v></c></row>"#)
        let data = F.xlsx(sheet: sheet)
        let expected = ",\n,\"é,\"\"x\"\"\"\n"
        for cap in [expected.utf8.count, expected.utf8.count + 1] {
            var small = OfficeLimits()
            small.maxTextCharacters = cap
            let zip = try ZipArchive(data: data, limits: small)
            #expect(try XLSXSheet.firstSheetCSV(zip).csv == expected)
        }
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

/// The second review's findings (hostile attribute values, big files, the
/// stored-size lie, encodings, the budget per read, and test gaps).
@Suite(.offPool) struct OfficeLimitsReviewTests {
    typealias F = Fixtures

    private func oneRow(_ r: String) -> Data {
        F.xlsx(sheet: F.sheet(rows: "<row r=\"\(r)\"><c><v>1</v></c></row>"))
    }

    @Test func hostileRowNumbersNeverTrap() throws {
        // Int.min and 0 and negatives are "no row number": the row follows the last.
        #expect(try F.csv(oneRow("-9223372036854775808")) == "1\n")
        #expect(try F.csv(oneRow("0")) == "1\n")
        #expect(try F.csv(oneRow("-1")) == "1\n")
        // Int.max and anything past the cap are too large; a number that isn't an Int is no number.
        #expect(throws: OfficeLimitError.tooLarge(.rows)) { try F.csv(oneRow("9223372036854775807")) }
        #expect(throws: OfficeLimitError.tooLarge(.rows)) { try F.csv(oneRow("100001")) }
        #expect(try F.csv(oneRow("99999999999999999999")) == "1\n")
        #expect(try F.csv(oneRow("abc")) == "1\n")
        // Cell references and shared-string indexes with huge numbers.
        let cells = "<row r=\"1\"><c r=\"A99999999999999999999\"><v>1</v></c><c r=\"ZZZZ1\"><v>2</v></c><c t=\"s\"><v>9223372036854775807</v></c><c t=\"s\"><v>-9223372036854775808</v></c></row>"
        #expect(try F.csv(F.xlsx(sheet: F.sheet(rows: cells), shared: "<sst \(F.ns)><si><t>a</t></si></sst>")) == "1,2\n")
    }

    @Test func aHugeFileIsRefusedBeforeItIsRead() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A sparse file one byte over 1 GiB that starts like a zip: no disk used, nothing may read it.
        let big = dir.appendingPathComponent("huge.xlsx")
        FileManager.default.createFile(atPath: big.path, contents: Data([0x50, 0x4B, 3, 4]))
        let h = try FileHandle(forWritingTo: big)
        try h.truncate(atOffset: UInt64(OfficeLimits.standard.maxFileBytes + 1))
        try h.close()
        #expect(throws: OfficeLimitError.tooLarge(.fileSize)) { try ZipArchive(url: big) }
        #expect(throws: OfficeLimitError.tooLarge(.fileSize)) { try XLSXSheet.firstSheetCSV(url: big) }
        #expect(throws: OfficeLimitError.tooLarge(.fileSize)) { try DocxText.text(url: big) }
        // The sniffers use ZipArchive(url:) with try?, so a huge zip with no telling name is simply not Office.
        let bare = dir.appendingPathComponent("download")
        try FileManager.default.moveItem(at: big, to: bare)
        #expect(DocumentKind.detect(url: bare) == .archive)
        #expect(OfficeFormat.detect(url: bare) == nil)
        // A file at the limit (here a small custom one) is not refused.
        var small = OfficeLimits()
        small.maxFileBytes = 10
        let ok = dir.appendingPathComponent("ok.xlsx")
        try F.xlsx().write(to: ok)
        #expect(throws: OfficeLimitError.tooLarge(.fileSize)) { try ZipArchive(url: ok, limits: small) }
        #expect(try ZipArchive(url: ok).entries.count == 4)
    }

    @Test func aStoredEntryMustBeItsDeclaredSize() throws {
        let liar = MiniZip.Part(name: "word/document.xml", data: Data(F.smallDocx.utf8), declaredSize: 5)
        let zip = try ZipArchive(data: MiniZip.build([MiniZip.part("[Content_Types].xml", "<Types/>"), liar]))
        #expect(throws: ZipArchive.ZipError.damaged) { try zip.contents(of: "word/document.xml") }
        #expect(throws: ZipArchive.ZipError.damaged) { try DocxText.text(zip) }
        // The compressed size counts toward the declared total even when the size says 0.
        let hidden = (0..<2).map { MiniZip.Part(name: "m\($0)", data: Data(), declaredSize: 0) }
        #expect(try ZipArchive(data: MiniZip.build(hidden)).entries.count == 2)
    }

    @Test func onlyUTF8DeclarationsAreRead() throws {
        for enc in ["UTF-16", "utf-16le", "ISO-8859-1", "IBM037", "US-ASCII", ""] {
            let body = "<?xml version=\"1.0\" encoding=\"\(enc)\"?>" + F.smallDocx.replacingOccurrences(of: "<?xml version=\"1.0\"?>", with: "")
            #expect(throws: OfficeLimitError.unsafeXML) { try F.text(F.docx(body: body)) }
        }
        for enc in ["UTF-8", "utf-8", "Utf-8"] {
            let body = "<?xml version=\"1.0\" encoding='\(enc)'?>" + F.smallDocx.replacingOccurrences(of: "<?xml version=\"1.0\"?>", with: "")
            #expect(try F.text(F.docx(body: body)) == "Hello\n")
        }
        // No encoding declared is UTF-8 by definition.
        #expect(try F.text(F.docx()) == "Hello\n")
    }

    @Test func theBudgetStartsAgainForEachRead() throws {
        // A budget that holds one read of this workbook, not two.
        let data = F.xlsx(shared: "<sst \(F.ns)><si><t>a</t></si></sst>")
        var small = OfficeLimits()
        small.maxInflatedBytes = F.workbook.utf8.count + F.rels.utf8.count + F.smallSheet.utf8.count + 80 + 70
        let zip = try ZipArchive(data: data, limits: small)
        for _ in 0..<3 { #expect(try XLSXSheet.firstSheetCSV(zip).csv == "1\n") }
        let docx = try ZipArchive(data: F.docx(), limits: small)
        for _ in 0..<3 { #expect(try DocxText.text(docx) == "Hello\n") }
        // Within one read the budget still binds.
        small.maxInflatedBytes = 10
        let tight = try ZipArchive(data: data, limits: small)
        #expect(throws: OfficeLimitError.self) { try XLSXSheet.firstSheetCSV(tight) }
    }

    @Test func prologTricksDoNotHideADoctype() throws {
        let doctype = "<!DOCTYPE d [<!ENTITY x \"y\">]>"
        let doc = F.smallDocx.replacingOccurrences(of: "<?xml version=\"1.0\"?>", with: "")
        #expect(throws: OfficeLimitError.unsafeXML) { try F.text(F.docx(body: "\u{FEFF}" + doctype + doc)) }
        #expect(throws: OfficeLimitError.unsafeXML) { try F.text(F.docx(body: "<?pi some data?>" + doctype + doc)) }
        #expect(throws: OfficeLimitError.unsafeXML) { try F.text(F.docx(body: "\u{FEFF}<?xml version=\"1.0\"?><?pi x?><!-- c -->" + doctype + doc)) }
        #expect(throws: OfficeLimitError.unsafeXML) { try SafeXML.screen(Data([0xEF, 0xBB, 0xBF]) + Data((doctype + doc).utf8)) }
        // A BOM and a PI with no DOCTYPE are fine.
        #expect(try F.text(F.docx(body: "\u{FEFF}<?pi x?>" + doc)) == "Hello\n")
    }

    @Test func duplicateEntryNames() throws {
        // The first of two same-named parts is the one read; both count toward the totals.
        let first = MiniZip.part("word/document.xml", F.smallDocx, deflate: true)
        let second = MiniZip.part("word/document.xml", F.docxBody("<w:p><w:r><w:t>Second</w:t></w:r></w:p>"), deflate: true)
        let both = MiniZip.build([MiniZip.part("[Content_Types].xml", "<Types/>"), first, second])
        #expect(try ZipArchive(data: both).entries.count == 3)
        #expect(try F.text(both) == "Hello\n")
        let lies = (0..<2).map { _ in MiniZip.Part(name: "same.bin", data: Data("x".utf8), declaredSize: 300 << 20) }
        #expect(throws: OfficeLimitError.tooLarge(.declaredTotalSize)) { try F.text(F.docx(extra: lies)) }
        var tight = OfficeLimits()
        tight.maxEntries = 2
        let zip = try ZipArchive(data: both, limits: tight)
        #expect(throws: OfficeLimitError.tooLarge(.entries)) { try DocxText.text(zip) }
    }
}

@Suite(.offPool) struct OfficeLimitsReasonAndSheetTests {
    typealias F = Fixtures

    @Test func inlineStringHeaderWithNumericRowsParses() throws {
        let head = "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\" s=\"1\"><is><t>#</t></is></c><c r=\"B1\" t=\"inlineStr\"><is><t>Item</t></is></c><c r=\"C1\" t=\"inlineStr\"><is><t>Qty</t></is></c><c r=\"D1\" t=\"inlineStr\"><is><t>Price</t></is></c></row>"
        let rows = (2...6).map { "<row r=\"\($0)\"><c r=\"A\($0)\"><v>\($0 - 1)</v></c><c r=\"B\($0)\" t=\"inlineStr\"><is><t>Item \($0)</t></is></c><c r=\"C\($0)\"><v>\($0 * 3)</v></c><c r=\"D\($0)\"><v>\($0).5</v></c></row>" }.joined()
        let csv = try F.csv(F.xlsx(sheet: F.sheet(rows: head + rows)))
        #expect(csv == "#,Item,Qty,Price\n1,Item 2,6,2.5\n2,Item 3,9,3.5\n3,Item 4,12,4.5\n4,Item 5,15,5.5\n5,Item 6,18,6.5\n")
    }

    @Test func everyLimitHasAPlainReason() {
        let all: [OfficeLimit] = [.fileSize, .entries, .declaredTotalSize, .partSize, .inflatedSize, .xmlDepth, .rows, .columns, .cells, .sharedStrings, .text]
        for limit in all {
            let r = OfficeLimitError.tooLarge(limit).reason()
            #expect(!r.isEmpty && !r.contains("tooLarge") && !r.contains("OfficeLimit"), "\(r)")
            #expect(r.first?.isLowercase == true, "\(r)")
        }
        #expect(OfficeLimitError.tooLarge(.entries).reason() == "more than 5,000 parts")
        #expect(OfficeLimitError.tooLarge(.fileSize).reason() == "the file is larger than 1 GiB")
        #expect(OfficeLimitError.tooLarge(.rows).reason() == "more than 100,000 rows")
        #expect(OfficeLimitError.tooLarge(.partSize).reason() == "one part is larger than 32 MiB")
        #expect(OfficeLimitError.unsafeXML.reason().contains("document type declaration"))
    }
}
