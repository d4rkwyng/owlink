import Foundation
import Testing
@testable import CedricCore

/// cedric-use-06: counts and sums over a table are worked out here, not guessed by a model.
@Suite struct TableFiguresTests {
    static let sales = """
    date,region,product,units,price
    2026-01-02,West,Widget,12,"1,200.50"
    2026-01-03,North,Gadget,7,80
    2026-01-04,South,Widget,9,75.25
    2026-01-05,West,Gadget,14,60
    2026-01-06,North,Widget,3,1.10
    2026-01-07,East,Widget,,2.20

    """

    static func ask(_ q: String, after: String? = nil, _ text: String = sales, _ name: String = "sales.csv") -> String? {
        TableFigures.text(for: q, after: after, in: text as NSString, language: nil, fileName: name)
    }

    @Test func countsAndSumsForAValue() throws {
        let north = try #require(Self.ask("How many rows are for the North region?"))
        #expect(north.contains("Rows where region is North: 2 rows"))
        #expect(north.contains("All rows: 6 rows") && !north.contains("Not taken"))
        let west = try #require(Self.ask("What is the total number of units sold in the West region?"))
        #expect(west.contains("Rows where region is West: 2 rows; units: sum 26, average 13"))
        #expect(west.contains("Not taken into account: the question's words sold."))
        let both = try #require(Self.ask("How many units of the Widget in West?"))
        #expect(both.contains("Rows where region is West and product is Widget: 1 row; units: sum 12"))
    }

    @Test func exactMoneyAndBlankCells() throws {
        #expect(try #require(Self.ask("What is the total price?")).contains("price: sum 1419.05, average 236.51"))
        #expect(try #require(Self.ask("What is the sum of units?")).contains("units: sum 45, average 9 (1 blank)"))
        let euro = "name;amount\na;1.234,50\nb;3,5\n"
        #expect(try #require(Self.ask("What is the total amount?", euro)).contains("amount: sum 1238, average 619"))
    }

    @Test func groupsDifferentValuesAndLimits() throws {
        let per = try #require(Self.ask("How many units per region?"))
        #expect(per.contains("Different values of region: 4") && per.contains("region North: 2 rows; units: sum 10") && per.contains("region South: 1 row"))
        #expect(try #require(Self.ask("How many different products are there?")).contains("Different values of product: 2"))
        #expect(try #require(Self.ask("How many rows have more than 9 units?")).contains("Rows where units more than 9: 2 rows"))
        #expect(try #require(Self.ask("How many West rows have at least 14 units?")).contains("region is West and units at least 14: 1 row"))
        let two = try #require(Self.ask("How many units in North and South?"))
        #expect(two.contains("region is North: 2 rows; units: sum 10") && two.contains("region is South: 1 row; units: sum 9"))
    }

    @Test func theNextQuestionAsksForTheSameAgain() throws {
        let first = "How many units were sold in the West?"
        #expect(try #require(Self.ask("And in the North?", after: first)).contains("region is North: 2 rows; units: sum 10"))
        #expect(Self.ask("And in the North?") == nil)
        #expect(Self.ask("And in the North?", after: "Who wrote this?") == nil)
    }

    /// A condition the figures can't hold gets none: the count of all rows would look like the answer.
    @Test(arguments: ["How many rows are not for the North?", "How many rows before 2026-01-04?", "How many units excluding West?",
                      "How many rows between 5 and 10 units?", "How many rows over 5?", "How many rows aren't West?",
                      "How many words are in this?", "What percentage of the total is West?", "How many units per salesperson?",
                      "Which region is best?", "Explain this file."])
    func noFiguresForWhatTheyCantHold(question: String) {
        #expect(Self.ask(question) == nil)
    }

    @Test func aWordNoCellHasIsSaid() throws {
        #expect(try #require(Self.ask("How many rows are for Nevada?")).contains("Not taken into account: the question's words nevada."))
        // Part of a cell isn't the cell.
        let t = "city,n\nNew York,1\nYork,2\nNew York,3\n"
        #expect(try #require(Self.ask("How many rows for New York?", t)).contains("city is New York: 2 rows"))
        #expect(try #require(Self.ask("How many rows for York?", t)).contains("city is York: 1 row"))
        // The same word in two columns, and no column named.
        let u = "from,to\nA1,B1\nB1,A1\n"
        #expect(Self.ask("How many rows with A1?", u) == nil)
    }

    @Test func markdownTablesTotalsRowsAndCode() throws {
        let md = "# Budget\n\n| Item | Cost |\n|---|---:|\n| Paint | $40 |\n| Wood | $60 |\n| **Total** | $100 |\n\n```\n| Item | Cost |\n|---|---|\n| Fake | 1 |\n| Fake | 2 |\n```\n"
        let s = try #require(Self.ask("What is the total cost?", md, "budget.md"))
        #expect(s.contains("Table on lines 3-7") && s.contains("All rows: 2 rows; Cost: sum 100, average 50") && s.contains("Left out: 1 row of totals."))
        #expect(Self.ask("How many items are there?", "Just | some text\n", "a.md") == nil)
        #expect(Self.ask("How many rows?", md, "budget.txt") == nil)
    }

    @Test func noHeaderAndBrokenQuotes() throws {
        #expect(try #require(Self.ask("How many rows are there?", "a,1\nb,2\nc,3\n")).contains("All rows: 3 rows"))
        #expect(Self.ask("How many rows are there?", "a,b\n\"x,1\ny,2\n") == nil)
    }
}
