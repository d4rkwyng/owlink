import Foundation
import Testing
@testable import CedricCore

/// Sheet viewers sniff the delimiter of `XLSXSheet.csv` under the name
/// "sheet.csv". A cell that holds `;`, `|`, or a tab has to survive that.
@Suite struct XLSXCsvQuotingTests {
    /// Generated CSV, sniffed as "sheet.csv", then parsed. Nothing else is dropped.
    private func roundTrip(_ rows: [[String]]) -> [[String]] {
        let text = XLSXSheet.csv(rows)
        let dialect = CSV.dialect(for: text as NSString, fileName: "sheet.csv")
        return CSV.parse(text as NSString, dialect: dialect).rows
    }

    // One column whose cells hold ";". Unquoted, the sniffer picks ";" and shows two columns.
    @Test func oneColumnWithSemicolonsKeepsOneColumn_FIX() {
        let rows = [["note"], ["a;b"], ["c;d"], ["e;f"]]
        #expect(roundTrip(rows) == rows)
    }

    // Same shape with "|". Unquoted, the sniffer picks a pipe and splits each cell.
    @Test func oneColumnWithPipesKeepsOneColumn_FIX() {
        let rows = [["note"], ["x|y"], ["p|q"], ["r|s"]]
        #expect(roundTrip(rows) == rows)
    }

    // Same shape with a tab. Unquoted, the sniffer picks a tab and splits each cell.
    @Test func oneColumnWithTabsKeepsOneColumn_FIX() {
        let rows = [["note"], ["p\tq"], ["r\ts"], ["u\tv"]]
        #expect(roundTrip(rows) == rows)
    }

    // Two columns, three rows, second cell "1;2". The first cell also holds one
    // semicolon, so each line has two semicolons and one joining comma. A single
    // "1;2" would tie the comma, and a tie keeps the comma. Unquoted, ";" wins
    // and each row comes back as three fields.
    @Test func multiColumnSemicolonCellsKeepColumns_FIX() {
        let rows = [["a;b", "1;2"], ["c;d", "1;2"], ["e;f", "1;2"]]
        #expect(roundTrip(rows) == rows)
    }

    // Cells that contain ";", "|", or a tab are quoted. The base writer leaves them bare.
    @Test func quotedFieldsAreExactlyAsExpected_FIX() {
        #expect(XLSXSheet.csv([["a;b", "c"]]) == "\"a;b\",c\n")
        #expect(XLSXSheet.csv([["x|y"]]) == "\"x|y\"\n")
        #expect(XLSXSheet.csv([["p\tq"]]) == "\"p\tq\"\n")
    }

    // ";" plus a combining acute is one Swift Character, so a Character scan
    // misses the delimiter. The sniffer reads UTF-16 units and splits the cell.
    @Test func combiningMarkAfterDelimiterIsStillQuoted_FIX() {
        let rows = [["note"], ["a;\u{0301}b"], ["c;\u{0301}d"], ["e;\u{0301}f"]]
        #expect(roundTrip(rows) == rows)
        #expect(XLSXSheet.csv([["a;\u{0301}b"]]) == "\"a;\u{0301}b\"\n")
    }

    // "\r\n" is one Swift Character, equal to neither "\n" nor "\r". Inside
    // quotes CSV.parse keeps both units (see crlfAndCrLineEnds), so the cell
    // comes back as "a\r\nb".
    @Test func crlfInsideACellIsQuoted_FIX() {
        #expect(XLSXSheet.csv([["a\r\nb"]]) == "\"a\r\nb\"\n")
        #expect(roundTrip([["a\r\nb"]]) == [["a\r\nb"]])
    }

    // A one-column sheet whose first cell is "sep=:" writes the line "sep=:".
    // CSV.dialect reads that as Excel's delimiter hint, drops the line, and
    // splits on ":". Quoted, the line starts with a quote and is not a hint.
    @Test func sepHintFirstCellIsQuoted_FIX() {
        let rows = [["sep=:"], ["a:b"], ["c:d"]]
        #expect(XLSXSheet.csv([["sep=:"]]) == "\"sep=:\"\n")
        #expect(roundTrip(rows) == rows)
        #expect(roundTrip([["SEP=x"], ["y"]]) == [["SEP=x"], ["y"]])
        #expect(roundTrip([["\u{FEFF}sep=:"], ["y"]]) == [["\u{FEFF}sep=:"], ["y"]])
    }

    // "sep=" plus a combining mark is one Swift Character, but the sniffer's
    // hint check reads UTF-16 units and still takes U+0301 as the delimiter.
    @Test func sepHintWithCombiningMarkIsQuoted_FIX() {
        let rows = [["sep=\u{0301}"], ["a\u{0301}b"]]
        #expect(XLSXSheet.csv([["sep=\u{0301}"]]) == "\"sep=\u{0301}\"\n")
        #expect(roundTrip(rows) == rows)
    }

    // A quote plus a combining mark is one Character, which Foundation's
    // replacingOccurrences does not match, so the quote went undoubled and
    // closed the field early, exposing the ";".
    @Test func quoteBeforeCombiningMarkIsDoubled_FIX() {
        let rows = [["x\"\u{0301};y"], ["z"]]
        #expect(XLSXSheet.csv([["x\"\u{0301};y"]]) == "\"x\"\"\u{0301};y\"\n")
        #expect(roundTrip(rows) == rows)
    }

    // First row of two cells, "sep=" and "": the line is "sep=,", which the sniffer takes
    // as a hint with comma as the delimiter, dropping the row.
    @Test func sepEqualsCommaFirstRowIsQuoted_FIX() {
        let rows = [["sep=", ""], ["a", "b"]]
        #expect(XLSXSheet.csv(rows) == "\"sep=\",\na,b\n")
        #expect(roundTrip(rows) == rows)
    }

    // Text that only resembles a hint, or is not the first cell of the
    // first row, stays bare.
    @Test func nonHintTextIsUnchanged_GUARD() {
        #expect(XLSXSheet.csv([["sep"], ["x sep=:"], ["a", "sep=:"], ["sep=:"]]) == "sep\nx sep=:\na,sep=:\nsep=:\n")
        #expect(XLSXSheet.csv([["x", "sep=:"], ["sep=:", "b"]]) == "x,sep=:\nsep=:,b\n")
        #expect(XLSXSheet.csv([["sep:"], ["b"]]) == "sep:\nb\n")
    }

    // No comma, quote, line break, semicolon, tab, or pipe: the bytes stay as the base writes them.
    @Test func plainFieldsAreUnchanged_GUARD() {
        #expect(XLSXSheet.csv([["a", "b c", "1.5"], ["", "x"]]) == "a,b c,1.5\n,x\n")
    }

    // A comma, a doubled quote, a line feed, and a carriage return keep the old quoting, and parse back.
    @Test func commaQuoteNewlineQuotingUnchanged_GUARD() {
        let rows = [["a,b", "plain"], ["say \"hi\""], ["line1\nline2"], ["cr\rhere"]]
        let expected = "\"a,b\",plain\n\"say \"\"hi\"\"\"\n\"line1\nline2\"\n\"cr\rhere\"\n"
        #expect(XLSXSheet.csv(rows) == expected)
        #expect(roundTrip(rows) == rows)
    }

    // Ordinary sheets have no sniffed delimiter in the cells, so the columns come back.
    @Test func plainOneColumnRoundTrips_GUARD() {
        let one = [["hello"], ["world"], ["owl"]]
        let three = [["a", "b", "c"], ["d", "e", "f"], ["g", "h", "i"]]
        #expect(roundTrip(one) == one)
        #expect(roundTrip(three) == three)
    }

    // An empty sheet is an empty string. One empty cell is only the row's line feed.
    @Test func emptyAndSingleCellSheets_GUARD() {
        #expect(XLSXSheet.csv([]) == "")
        #expect(XLSXSheet.csv([[""]]) == "\n")
    }
}
