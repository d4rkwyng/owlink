import Foundation
import Testing
@testable import CedricCore

/// A `.vcf` file is contact cards or a table of genetic variants (Variant
/// Call Format). The content tells which: variants open as a table.
@Suite struct VariantCallTests {
    static let variants = "##fileformat=VCFv4.2\n##INFO=<ID=DP,Number=1,Description=\"Depth, total\">\n"
        + "#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tS1\n"
        + "chr1\t8810\t.\tA\tC\t5883.03\t.\tDP=188;TYPE=snp\tGT:DP\t1/1:188\n"
        + "chr1\t73082\t.\tN\t.\t.\t.\t.\tGT\t./.\n"
    static let card = "BEGIN:VCARD\nVERSION:3.0\nFN:Olive Barn\nEND:VCARD\n"

    @Test func theContentTellsVariantsFromContacts() {
        for name in ["a.vcf", "A.VCF", "a.vcard"] {
            #expect(LanguageDetector.detect(fileName: name, content: Self.variants) == .csv, "\(name)")
            #expect(LanguageDetector.detect(fileName: name, content: Self.card) == .contact, "\(name)")
            #expect(LanguageDetector.detect(fileName: name, content: "") == .contact, "\(name)")
        }
        #expect(LanguageDetector.detect(fileName: "a.vcf", content: "\u{FEFF}" + Self.variants) == .csv)
        #expect(LanguageDetector.detect(fileName: "a.vcf", content: "\r\n" + Self.variants.replacingOccurrences(of: "\n", with: "\r\n")) == .csv)
        // Its description lines were stripped: the header row is enough.
        #expect(LanguageDetector.detect(fileName: "a.vcf", content: "#CHROM\tPOS\tID\n1\t2\t.\n") == .csv)
        // A note that mentions the format is still a contact, and other names keep their language.
        #expect(LanguageDetector.detect(fileName: "a.vcf", content: "BEGIN:VCARD\nNOTE:##fileformat=VCFv4.2\nEND:VCARD\n") == .contact)
        #expect(LanguageDetector.detect(fileName: "a.md", content: Self.variants) == .markdown)
        #expect(LanguageDetector.sniff(Self.variants) == .csv)
        #expect(LanguageDetector.sniff("## CHROM\n\n- a list\n- of things\n") == .markdown)
    }

    @Test func savingKeepsTheTable() {
        var file = LanguageChoice.forFile(named: "a.vcf", content: Self.variants)
        #expect(file.language == .csv && file.source == .file)
        let changed = file.saved(fileName: "b.vcf", content: { Issue.record("a save copied the text"); return "" }())
        #expect(!changed && file.language == .csv)
        // Pasted into an untitled tab, then saved.
        var pasted = LanguageChoice.untitled(content: Self.variants)
        pasted.saved(fileName: "a.vcf", content: Self.variants)
        #expect(pasted.language == .csv && pasted.source == .file)
        var contact = LanguageChoice.untitled(content: Self.card)
        contact.saved(fileName: "a.vcf", content: Self.card)
        #expect(contact.language == .contact)
    }

    @Test func theHeaderRowIsTheTablesHeader() {
        for eol in ["\n", "\r\n", "\r"] {
            let text = Self.variants.replacingOccurrences(of: "\n", with: eol) as NSString
            let t = CSV.parse(text, dialect: CSV.dialect(for: text, fileName: "a.vcf"))
            #expect(t.delimiter == 9)
            #expect(t.rows.count == 3 && t.columnCount == 10)
            #expect(t.rows.first?.first == "#CHROM" && t.rows.first?.last == "S1")
            #expect(t.rows.last?.prefix(2) == ["chr1", "73082"])
            #expect(t.rowLines == [2, 3, 4])
            guard t.rowStarts.count == 3 else { continue }
            let at = CSV.fieldOffset(in: text, rowStart: t.rowStarts[1], column: 7, dialect: t.dialect)
            #expect(text.substring(from: at).hasPrefix("DP=188;"))
        }
    }

    /// A human genome's file lists thousands of contigs first, more than the
    /// 64 K the delimiter is read from.
    @Test func aLongDescriptionIsSkippedWhole() {
        let meta = (0..<4_000).map { "##contig=<ID=chrUn_\($0),length=\($0 + 1000)>\n" }.joined()
        let text = Self.variants.replacingOccurrences(of: "#CHROM", with: meta + "#CHROM") as NSString
        #expect(text.length > 65_536)
        let t = CSV.parse(text, dialect: CSV.dialect(for: text, fileName: "a.vcf"), maxRows: 2)
        #expect(t.rows.first?.first == "#CHROM")
        #expect(t.rowLines.first == 4_002)
        #expect(t.rows.count == 2 && t.truncated)
    }

    /// The format has no quoting: a quote is a character like any other.
    @Test func aQuoteIsJustACharacter() {
        let text = "##fileformat=VCFv4.2\n#CHROM\tPOS\tINFO\tEND\nchr1\t1\t\"a\t9\nchr1\t2\tb\t8\n" as NSString
        let t = CSV.parse(text, dialect: CSV.dialect(for: text, fileName: "a.vcf"))
        #expect(t.rows.dropFirst() == [["chr1", "1", "\"a", "9"], ["chr1", "2", "b", "8"]])
        #expect(t.unclosedQuoteLine == nil)
        guard t.rowStarts.count == 3 else { return }
        let at = CSV.fieldOffset(in: text, rowStart: t.rowStarts[1], column: 3, dialect: t.dialect)
        #expect(text.substring(from: at).hasPrefix("9\n"))
    }

    @Test func aFileWithNoVariantsAndOneWithOnlyItsDescription() {
        for (text, rows) in [("##fileformat=VCFv4.2\n#CHROM\tPOS\n", 1), ("##fileformat=VCFv4.2\n##source=x", 0)] {
            let t = CSV.parse(text as NSString, dialect: CSV.dialect(for: text as NSString, fileName: "a.vcf"))
            #expect(t.rows.count == rows, "\(text)")
        }
    }

    /// An ordinary table whose first cell starts with ## keeps every row.
    @Test func otherTablesKeepTheirHashRows() {
        let text = "##note,x\na,b\n1,2\n" as NSString
        #expect(CSV.parse(text, dialect: CSV.dialect(for: text, fileName: "a.csv")).rows.count == 3)
    }
}
