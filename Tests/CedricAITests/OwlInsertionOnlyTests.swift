import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// cedric-use-19: "Add a row for a Team plan ... right after the Pro row" came back from Apple's on-device model as
/// propose_edit(find: the Pro row, replace: the Team row): a valid row, so the structure check passed it, and applying
/// it deleted the Pro plan. For a request that asks to add lines, the proposal must keep every line it covers
/// (a pure insertion); otherwise the gate sends it back once, then marks it (Apply off). A replace request is untouched.
@Suite struct OwlInsertionOnlyTests {
    /// The request from the 2026-12-14 run (use4 tb-insert).
    static let addAfterPro = "Add a row for a Team plan, price 49, 25 seats, Chat support, right after the Pro row, and propose the edit."
    /// Apple's proposal from the raw log: find / replace.
    static let proRow = "| Pro | 29 | 10 | Email |"
    static let teamRow = "| Team | 49 | 25 | Chat |"

    static var plans: OwlDocumentSnapshot { OwlProposalStructureTests.plans }

    static func box(_ s: OwlDocumentSnapshot, _ request: String?) -> OwlToolbox {
        OwlToolbox(snapshot: s, allowed: [.proposeEdit, .getLines], request: request)
    }

    static func call(_ b: OwlToolbox, _ find: String, _ replace: String) -> OwlToolResult {
        OwlProposalStructureTests.call(b, find, replace)
    }

    /// Sent back to the model.
    static func refused(_ r: OwlToolResult) -> Bool { OwlProposalStructureTests.refused(r) }
    /// Shown with Apply on.
    static func offered(_ r: OwlToolResult) -> Bool { OwlProposalStructureTests.offered(r) }

    static func doc(_ text: String) -> OwlDocumentSnapshot { OwlProposalStructureTests.snap(text, "plans.md", "markdown") }

    // MARK: FIX: the observed damage (2026-12-14, Apple, main af99f5c4)

    /// The exact case: the Pro row replaced by the Team row.
    @Test func fixApplesReplaceOfProRowIsRefused() {
        #expect(Self.refused(Self.call(Self.box(Self.plans, Self.addAfterPro), Self.proRow, Self.teamRow)))
    }

    /// After the retry a still-damaging edit is kept but marked: the card says why and Apply stays off.
    @Test func fixSecondAttemptIsMarkedNotApplicable() {
        let b = Self.box(Self.plans, Self.addAfterPro)
        #expect(Self.refused(Self.call(b, Self.proRow, Self.teamRow)))
        let again = Self.call(b, Self.proRow, Self.teamRow)
        #expect(again.ok && again.proposal?.check.failsValidation == true)
        #expect(again.proposal?.check.failureTitle == "Would damage the text")
    }

    /// The verdict survives a refresh against the live document (another card applied, the user typed): the
    /// proposal keeps asking for a pure insertion, so Apply cannot come back on.
    @Test func fixVerdictSurvivesRevalidation() {
        let b = Self.box(Self.plans, Self.addAfterPro)
        _ = Self.call(b, Self.proRow, Self.teamRow)
        guard let p = Self.call(b, Self.proRow, Self.teamRow).proposal else { Issue.record("no proposal"); return }
        #expect(p.insertionOnly)
        let live = Self.plans.text as NSString
        let r = p.revalidated(text: live, generation: p.generation + 1, language: "markdown", fileName: "plans.md", script: nil)
        #expect(r.check.failsValidation)
    }

    /// An add whose result puts existing rows in another order.
    @Test func fixAddThatReordersRowsIsRefused() {
        let find = "| Solo | 9 | 1 | Email |\n| Pro | 29 | 10 | Email |"
        let replace = "| Pro | 29 | 10 | Email |\n| Solo | 9 | 1 | Email |\n\(Self.teamRow)"
        #expect(Self.refused(Self.call(Self.box(Self.plans, Self.addAfterPro), find, replace)))
    }

    /// A multi-row add that still drops one of the rows it covers.
    @Test func fixMultiRowAddThatDropsARowIsRefused() {
        let find = "| Solo | 9 | 1 | Email |\n| Pro | 29 | 10 | Email |"
        let replace = "| Solo | 9 | 1 | Email |\n| Team | 49 | 25 | Chat |\n| Team2 | 59 | 30 | Chat |"
        #expect(Self.refused(Self.call(Self.box(Self.plans, "Insert two rows for Team and Team2 after the Solo row."), find, replace)))
    }

    /// An add at the end of a document with no trailing newline, written as a replace of the last row.
    @Test func fixLastRowReplacedAtEndOfTextIsRefused() {
        let s = Self.doc("| Plan | Price |\n|------|-------|\n| Free | 0 |\n| Pro | 29 |")
        #expect(Self.refused(Self.call(Self.box(s, "Add a row for Team at the end of the table."), "| Pro | 29 |", "| Team | 49 |")))
    }

    /// An add answered with a plain removal.
    @Test func fixRemovedRowIsRefused() {
        #expect(Self.refused(Self.call(Self.box(Self.plans, Self.addAfterPro), Self.proRow + "\n", "")))
    }

    /// A short item made into another word is a replaced item.
    @Test func fixItemMadeLongerIsRefused() {
        #expect(Self.refused(Self.call(Self.box(Self.doc("- b\n- c\n"), "Add a bullet for bread."), "- b", "- bread")))
    }

    // MARK: GUARD: correct edits still pass

    /// The line before a new last item needs a comma: its text stays.
    @Test func guardNewLastItemMayAddACommaBefore() {
        let s = OwlProposalStructureTests.snap("[\n  \"a\",\n  \"b\"\n]\n", "list.json", "json")
        #expect(Self.offered(Self.call(Self.box(s, "Add an item \"c\" at the end of the list."), "  \"b\"", "  \"b\",\n  \"c\"")))
    }

    /// A list written on one line grows in place.
    @Test func guardItemInAOneLineList() {
        let s = OwlProposalStructureTests.snap("sizes = [1, 2]\n", "a.py", "python")
        #expect(Self.offered(Self.call(Self.box(s, "Add an item 3 to the list."), "sizes = [1, 2]", "sizes = [1, 2, 3]")))
    }

    /// The same request, done right: the Pro row kept, the Team row after it.
    @Test func guardAddAfterProKeepsProRow() {
        #expect(Self.offered(Self.call(Self.box(Self.plans, Self.addAfterPro), Self.proRow, Self.proRow + "\n" + Self.teamRow)))
    }

    /// A genuine replace request is not an add: replacing a price still works.
    @Test func guardReplaceRequestStillWorks() {
        let b = Self.box(Self.plans, "Change the Pro price to 39.")
        #expect(Self.offered(Self.call(b, Self.proRow, "| Pro | 39 | 10 | Email |")))
    }

    /// A request that adds and also changes something is not held to insertion only.
    @Test func guardAddAndChangeRequestIsNotRestricted() {
        let b = Self.box(Self.plans, "Add a row for Team after Pro and change the Pro price to 39.")
        #expect(Self.offered(Self.call(b, Self.proRow, "| Pro | 39 | 10 | Email |\n" + Self.teamRow)))
    }

    /// No request given (the quick actions, the tool eval): no extra rule.
    @Test func guardNoRequestNoRule() {
        #expect(Self.offered(Self.call(Self.box(Self.plans, nil), Self.proRow, Self.teamRow)))
    }

    /// An add at the start of the table (above the first data row).
    @Test func guardAddAtStartOfTable() {
        let free = "| Free | 0 | 1 | Community |"
        let b = Self.box(Self.plans, "Insert a new row for a Trial plan at the top of the table, before Free.")
        #expect(Self.offered(Self.call(b, free, "| Trial | 0 | 1 | None |\n" + free)))
    }

    /// An add at the very start of the text.
    @Test func guardAddAtStartOfText() {
        let s = Self.doc("- b\n- c\n")
        #expect(Self.offered(Self.call(Self.box(s, "Add a bullet a at the top of the list."), "- b", "- a\n- b")))
    }

    /// An add after the last line, which has no trailing newline.
    @Test func guardAddAtEndWithoutTrailingNewline() {
        let s = Self.doc("| Plan | Price |\n|------|-------|\n| Free | 0 |\n| Pro | 29 |")
        let b = Self.box(s, "Add a row for Team at the end of the table.")
        #expect(Self.offered(Self.call(b, "| Pro | 29 |", "| Pro | 29 |\n| Team | 49 |")))
    }

    /// The same at the end of a text that does end in a newline (the find covers it).
    @Test func guardAddAtEndWithTrailingNewline() {
        let s = Self.doc("| Plan | Price |\n|------|-------|\n| Free | 0 |\n| Pro | 29 |\n")
        let b = Self.box(s, "Add a row for Team at the end of the table.")
        #expect(Self.offered(Self.call(b, "| Pro | 29 |\n", "| Pro | 29 |\n| Team | 49 |\n")))
    }

    /// A multi-row add.
    @Test func guardMultiRowAdd() {
        let b = Self.box(Self.plans, "Add rows for Team and Team2 right after the Pro row.")
        #expect(Self.offered(Self.call(b, Self.proRow, Self.proRow + "\n" + Self.teamRow + "\n| Team2 | 59 | 30 | Chat |")))
    }

    /// A find that spans two rows, with the new row between them: both rows stay, in order.
    @Test func guardAddBetweenTwoRowsOfOneFind() {
        let find = "| Solo | 9 | 1 | Email |\n| Pro | 29 | 10 | Email |"
        let replace = "| Solo | 9 | 1 | Email |\n| Duo | 19 | 2 | Email |\n| Pro | 29 | 10 | Email |"
        #expect(Self.offered(Self.call(Self.box(Self.plans, "Insert a Duo row between Solo and Pro."), find, replace)))
    }

    // MARK: Intent

    @Test func intentRecognisesAdds() {
        #expect(OwlInsertionIntent.isInsertion(Self.addAfterPro))
        #expect(OwlInsertionIntent.isInsertion("Insert a new line after line 4."))
        #expect(OwlInsertionIntent.isInsertion("append a bullet about milk"))
        #expect(OwlInsertionIntent.isInsertion("Create a new row for Team."))
    }

    @Test func intentLeavesOtherRequestsAlone() {
        #expect(!OwlInsertionIntent.isInsertion("Change the Pro price to 39."))
        #expect(!OwlInsertionIntent.isInsertion("Replace the Pro row with a Team row."))
        #expect(!OwlInsertionIntent.isInsertion("Add a row for Team and remove the Solo row."))
        #expect(!OwlInsertionIntent.isInsertion("Add up the rows and tell me the total."))
        #expect(!OwlInsertionIntent.isInsertion("Add a discount parameter to apply_discount."))
        #expect(!OwlInsertionIntent.isInsertion("Fix the off-by-one on line 12."))
        // Something put into lines that are there.
        for q in ["Add a comment to line 12.", "Add a comma at the end of each line.", "Add a line break after the title.",
                  "Add row numbers to the table.", "Add bold to the first heading.", "Add each item's total."] {
            #expect(!OwlInsertionIntent.isInsertion(q), "\(q)")
        }
    }
}
