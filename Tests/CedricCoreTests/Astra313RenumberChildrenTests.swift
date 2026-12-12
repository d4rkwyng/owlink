import Foundation
import Testing
@testable import CedricCore

/// Return before an ordered item whose marker grows (9 -> 10, 99 -> 100)
/// has to shift that item's children by the extra column. A marker that
/// stays the same width, or gets narrower, leaves them where they are.
@Suite struct Astra313RenumberChildrenTests {
    func ret(_ s: String) -> String? {
        let (t, sel) = caretText(s)
        guard let edit = MarkdownLists.newline(in: t, selection: sel, language: .markdown, tabWidth: 4, useTabs: false) else {
            return nil
        }
        return edit.applied(to: t as String)
    }

    // FIX: "9. " is 3 columns and "10. " is 4, so the child moves 3 -> 4.
    @Test func astra313ReturnBeforeItem9ShiftsItsChildOneColumn() {
        #expect(ret("8. a‸\n9. b\n   - child") == "8. a\n9. \n10. b\n    - child")
    }

    // FIX: "99. " is 4 columns and "100. " is 5, so the child moves 4 -> 5.
    @Test func astra313ReturnBeforeItem99ShiftsItsChild() {
        #expect(ret("98. a‸\n99. b\n    - child") == "98. a\n99. \n100. b\n     - child")
    }

    // FIX: 9 -> 10 grows by one column; 10 -> 11 stays 4 columns wide.
    // "   - c1" (3) becomes 4; "    - c2" (4) stays 4.
    @Test func astra313LaterSiblingsOfTheShiftedItemKeepTheirChildren() {
        let text = "8. a‸\n9. b\n   - c1\n10. d\n    - c2"
        #expect(ret(text) == "8. a\n9. \n10. b\n    - c1\n11. d\n    - c2")
    }

    // FIX: both levels under item 9 move with that item's marker, 6 -> 7.
    @Test func astra313ADeeperDescendantShiftsWithItsParent() {
        let text = "8. a‸\n9. b\n   - child\n      - grand"
        #expect(ret(text) == "8. a\n9. \n10. b\n    - child\n       - grand")
    }

    // GUARD: 2 -> 3 does not change the marker width, so the child stays at 3.
    @Test func astra313NoWidthChangeLeavesChildrenAlone() {
        #expect(ret("1. a‸\n2. b\n   - child") == "1. a\n2. \n3. b\n   - child")
    }

    // GUARD: Return inserts one item, so the following "9." is renumbered to
    // "8.". Both markers are one digit wide, and the child stays at 3 spaces.
    @Test func astra313AShorterMarkerDoesNotMoveChildren() {
        let text = "1. a‸\n2. b\n3. c\n4. d\n5. e\n6. f\n9. g\n   - child"
        #expect(ret(text) == "1. a\n2. \n3. b\n4. c\n5. d\n6. e\n7. f\n8. g\n   - child")
    }

    // GUARD: the blank line and the paragraph at column 0 are past the item.
    // The child under "10. b" is at 4 spaces (the marker grew).
    @Test func astra313TheLineAfterTheItemAtItsOwnLevelIsNotShifted() {
        let text = "8. a‸\n9. b\n   - child\n\nparagraph"
        #expect(ret(text) == "8. a\n9. \n10. b\n    - child\n\nparagraph")
    }
}
