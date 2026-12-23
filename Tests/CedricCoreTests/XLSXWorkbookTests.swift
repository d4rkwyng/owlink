import Foundation
import Testing
@testable import CedricCore

/// Every sheet of a workbook, by its tab.
@Suite struct XLSXWorkbookTests {
    private static func sheet(_ text: String) -> String {
        "<worksheet><sheetData><row><c t=\"s\"><v>0</v></c><c t=\"inlineStr\"><is><t>\(text)</t></is></c></row></sheetData></worksheet>"
    }

    /// Tabs in an order unlike the parts' numbers, one hidden, one chart, one whose part is gone.
    private static func book(states: [String] = ["", " state=\"hidden\"", "", "", ""], rels: Bool = true, limits: OfficeLimits = .standard) throws -> XLSXWorkbook {
        let names = ["Second part", "Secret", "First part", "Chart", "Gone"]
        let targets = ["worksheets/sheet2.xml", "worksheets/sheet3.xml", "/xl/worksheets/sheet1.xml", "chartsheets/sheet1.xml", "worksheets/sheet9.xml"]
        var parts = [
            MiniZip.part("xl/workbook.xml", "<workbook><sheets>" + names.indices.map { "<sheet name=\"\(names[$0])\"\(states[$0]) r:id=\"r\($0)\"/>" }.joined() + "</sheets></workbook>"),
            MiniZip.part("xl/sharedStrings.xml", "<sst><si><t>shared</t></si></sst>"),
            MiniZip.part("xl/worksheets/sheet1.xml", sheet("one"), deflate: true),
            MiniZip.part("xl/worksheets/sheet2.xml", sheet("two"), deflate: true),
            MiniZip.part("xl/worksheets/sheet3.xml", sheet("three"), deflate: true),
            MiniZip.part("xl/chartsheets/sheet1.xml", "<chartsheet/>"),
        ]
        if rels {
            parts.append(MiniZip.part("xl/_rels/workbook.xml.rels", "<Relationships>" + targets.indices.map {
                "<Relationship Id=\"r\($0)\" Type=\"http://x/\($0 == 3 ? "chartsheet" : "worksheet")\" Target=\"\(targets[$0])\"/>" }.joined() + "</Relationships>"))
        }
        return try XLSXWorkbook(ZipArchive(data: MiniZip.build(parts), limits: limits))
    }

    @Test func sheetsAreInTabOrderWithoutHiddenOnes() throws {
        let book = try Self.book()
        #expect(book.sheets.map(\.name) == ["Second part", "First part", "Chart", "Gone"])
        #expect(book.sheets.map(\.isChart) == [false, false, true, false])
        #expect(try book.csv(book.sheets[0]) == "shared,two\n")
        #expect(try book.csv(book.sheets[1]) == "shared,one\n")
        #expect(try book.csv(book.sheets[2]) == "")
        #expect(throws: XLSXSheet.XLSXError.noSheet) { try book.csv(book.sheets[3]) }
        // A sheet that failed doesn't spoil the next read.
        #expect(try book.csv(book.sheets[0]) == "shared,two\n")
    }

    @Test func allHiddenShowsThemAll() throws {
        let book = try Self.book(states: Array(repeating: " state=\"veryHidden\"", count: 5))
        #expect(book.sheets.count == 5)
    }

    @Test func withoutRelationshipsThePartsAreTakenByNumber() throws {
        let book = try Self.book(rels: false)
        #expect(try book.csv(book.sheets[0]) == "shared,one\n")
        #expect(try book.csv(book.sheets[1]) == "shared,three\n")
    }

    @Test func aZipWithNoWorkbookPartStillGivesItsSheet() throws {
        let book = try XLSXWorkbook(ZipArchive(data: MiniZip.build([MiniZip.part("xl/worksheets/sheet1.xml", Self.sheet("one"))])))
        #expect(book.sheets.map(\.name) == ["Sheet1"])
        #expect(try book.csv(book.sheets[0]) == ",one\n")
        #expect(throws: XLSXSheet.XLSXError.noSheet) { try XLSXWorkbook(ZipArchive(data: MiniZip.build([MiniZip.part("a", "b")]))) }
    }

    /// The inflate budget is per sheet: reading many in turn doesn't use it up.
    @Test func eachSheetIsReadUnderTheWholeBudget() throws {
        var limits = OfficeLimits()
        limits.maxInflatedBytes = 2_000
        let book = try Self.book(limits: limits)
        for _ in 0..<20 { #expect(try book.csv(book.sheets[0]) == "shared,two\n") }
    }
}
