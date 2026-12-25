import Foundation
import Testing
@testable import CedricCore

/// astra-161: Reflow Paragraph filled a table with no pipes at its line starts as if it were a paragraph.
@Suite struct HardWrapTableTests {
    @Test(arguments: [
        "Name | What it is\n--- | ---\nowl | a bird that is awake at night and asleep by day\nfox | red\n",
        "Name | What it is\n:-- | --:\nowl | a bird that is awake at night\na row with no pipe is a row too\n",
        "> Name | What it is\n> --- | ---\n> owl | a bird that is awake at night\n",
        "- Name | What it is\n  --- | ---\n  owl | a bird that is awake at night\n",
        "| Name | What it is |\n|---|---|\n| owl | a bird that is awake at night |\n",
    ])
    func aTableStaysAsWritten(_ table: String) {
        #expect(HardWrap.reflow(table, columns: 20) == table)
    }

    @Test func theTextAroundATableIsStillFilled() {
        let text = "one two three four five six\nName | What\n--- | ---\nowl | bird\n\none two three four five six\n"
        #expect(HardWrap.reflow(text, columns: 14)
            == "one two three\nfour five six\nName | What\n--- | ---\nowl | bird\n\none two three\nfour five six\n")
        // A list right after the rows ends the table.
        let list = "a | b\n--- | ---\n1 | 2\n- one two three four\n"
        #expect(HardWrap.reflow(list, columns: 14) == "a | b\n--- | ---\n1 | 2\n- one two\n  three four\n")
    }

    /// GUARD: a pipe alone makes no table.
    @Test func aParagraphWithAPipeIsFilled() {
        #expect(HardWrap.reflow("a | b two three four five\nsix\n", columns: 14) == "a | b two\nthree four\nfive six\n")
    }
}
