import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// cedric-use-05: a propose_edit proposal that damages the line's structure (a table row losing its
/// pipes, a whole row replaced by a bare value, a replacement that repeats the lines after the
/// replaced range) fails validation (hard: the gate sends it back once, then the card shows why and
/// Apply stays off). Correct edits of the same lines still pass.
@Suite struct OwlProposalStructureTests {
    static let table = """
    # Plans

    Pick the plan that fits your team.

    | Plan | Price per month | Seats | Support |
    |------|-----------------|-------|---------|
    | Free | 0 | 1 | Community |
    | Solo | 9 | 1 | Email |
    | Pro | 29 | 10 | Email |
    | Business | 79 | 50 | Phone |
    | Enterprise | 199 | 500 | Dedicated |

    Prices are in euros. Annual billing gives two months free.
    """

    static let py = """
    def dedupe(items):
        seen = set()
        result = []
        for item in items:
            if item not in seen:
                seen.add(item)
                result.append(item)
        return result


    def average(nums):
        total = 0
        for n in nums:
            total += n
        return total / (len(nums) - 1)


    def largest(nums):
        best = nums[0]
    """

    static let list = """
    # Todo

    - buy milk
    - call Ana
      - about the invoice
    1. first step
    2. second step
    """

    static func snap(_ text: String, _ name: String, _ lang: String) -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: text, generation: 1, fileName: name, language: lang)
    }

    static func call(_ box: OwlToolbox, _ find: String, _ replace: String) -> OwlToolResult {
        box.run(OwlToolCall(name: "propose_edit", arguments: .object(
            ["find": .string(find), "replace": .string(replace), "reason": .string("r")])))
    }

    /// propose_edit's result for find/replace as the first edit of an Ask (the toolbox runs OwlEditGate.screen).
    static func run(_ s: OwlDocumentSnapshot, _ find: String, _ replace: String) -> OwlToolResult {
        call(OwlToolbox(snapshot: s, allowed: [.proposeEdit, .getLines]), find, replace)
    }

    /// Sent back to the model with the reason.
    static func refused(_ r: OwlToolResult) -> Bool { !r.ok && r.proposal == nil && r.text.contains("would damage the text") }
    /// Shown, with nothing wrong with it.
    static func offered(_ r: OwlToolResult) -> Bool { r.ok && r.proposal != nil && r.proposal?.check.failsValidation == false }

    static var plans: OwlDocumentSnapshot { snap(table, "plans.md", "markdown") }
    static var stats: OwlDocumentSnapshot { snap(py, "stats.py", "python") }

    // MARK: FIX: the observed damage (2026-12-11, main 5e99d308)

    /// Apple replaced the whole row with `35`.
    @Test func fixWholeRowReplacedByBareValue() {
        #expect(Self.refused(Self.run(Self.plans, "| Pro | 29 | 10 | Email |", "35")))
    }

    /// qwen3 replaced the whole row with the same cells and no outer pipes.
    @Test func fixRowLosesOuterPipes() {
        #expect(Self.refused(Self.run(Self.plans, "| Pro | 29 | 10 | Email |", "Pro | 35 | 10 | Email")))
    }

    /// qwen3's "fix average()": lines 12-13 replaced by four lines that repeat lines 14-15.
    @Test func fixReplacementRepeatsFollowingLines() {
        #expect(Self.refused(Self.run(Self.stats, "    total = 0\n    for n in nums:",
                                            "    total = 0\n    for n in nums:\n        total += n\n    return total / len(nums)")))
    }

    /// A find that lost its pipes while the replacement keeps one cell's worth: the row is cut in the middle.
    @Test func fixRowCellsDropped() {
        #expect(Self.refused(Self.run(Self.plans, "| Pro | 29 | 10 | Email |", "| Pro | 35 |")))
    }

    @Test func fixListItemReplacedByPlainText() {
        #expect(Self.refused(Self.run(Self.snap(Self.list, "todo.md", "markdown"), "- call Ana", "phone Ana")))
    }

    @Test func fixIndentLostOnFirstLine() {
        #expect(Self.refused(Self.run(Self.stats, "    total = 0\n    for n in nums:", "total = 0\n    for n in nums:")))
    }

    /// The first damaging edit goes back to the model. A second damaging
    /// edit after the retry is kept but marked, so the card shows why and Apply stays off.
    @Test func fixGateSendsDamagingEditBackThenMarksIt() {
        let box = OwlToolbox(snapshot: Self.plans, allowed: [.proposeEdit])
        let first = Self.call(box, "| Pro | 29 | 10 | Email |", "35")
        #expect(Self.refused(first))
        let again = Self.call(box, "| Pro | 29 | 10 | Email |", "35")
        #expect(again.ok && again.proposal?.check.failsValidation == true)
        #expect(again.proposal?.check.failureTitle == "Would damage the text")
    }

    // MARK: GUARD: correct edits still pass

    @Test func guardOneCellKeepingPipes() {
        #expect(Self.offered(Self.run(Self.plans, "| Pro | 29 | 10 | Email |", "| Pro | 35 | 10 | Email |")))
    }

    /// The edit the eval flagged as damage by mistake: the cells without the outer pipes, in the row.
    @Test func guardInnerCellsOfRow() {
        #expect(Self.offered(Self.run(Self.plans, "Pro | 29 | 10 | Email", "Pro | 35 | 10 | Email")))
    }

    @Test func guardJustTheNumber() {
        #expect(Self.offered(Self.run(Self.plans, "29", "35")))
    }

    @Test func guardAddRowKeepsShape() {
        #expect(Self.offered(Self.run(Self.plans, "| Solo | 9 | 1 | Email |", "| Solo | 9 | 1 | Email |\n| Team | 19 | 3 | Email |")))
    }

    @Test func guardFunctionBodySameIndent() {
        #expect(Self.offered(Self.run(Self.stats, "    total = 0\n    for n in nums:\n        total += n\n    return total / (len(nums) - 1)",
                                            "    total = 0\n    for n in nums:\n        total += n\n    return total / len(nums)")))
    }

    @Test func guardSingleLineFixKeepsIndent() {
        #expect(Self.offered(Self.run(Self.stats, "    return total / (len(nums) - 1)", "    return total / len(nums)")))
    }

    @Test func guardListItemKeepsMarker() {
        #expect(Self.offered(Self.run(Self.snap(Self.list, "todo.md", "markdown"), "- call Ana", "- phone Ana")))
    }

    @Test func guardDeleteRow() {
        #expect(Self.offered(Self.run(Self.plans, "| Solo | 9 | 1 | Email |\n", "")))
    }

    @Test func guardProseEditUntouched() {
        #expect(Self.offered(Self.run(Self.plans, "Pick the plan that fits your team.", "Choose the plan that fits your team.")))
    }

    // MARK: GUARD (Copilot review): edits that are fine and were rejected by the first version

    static func md(_ t: String) -> OwlDocumentSnapshot { snap(t, "n.md", "markdown") }

    @Test func guardPipeInsideInlineCode() {
        #expect(Self.offered(Self.run(Self.md("| Name | Expr |\n|---|---|\n| Pro | `a|b` |\n"), "| Pro | `a|b` |", "| Pro | `ab` |")))
    }

    @Test func guardEscapedPipe() {
        #expect(Self.offered(Self.run(Self.md("| Name | Expr |\n|---|---|\n| Pro | x \\| y |\n"), "| Pro | x \\| y |", "| Pro | x y |")))
    }

    @Test func guardDoubleBacktickSpanHoldingBackticks() {
        #expect(Self.offered(Self.run(Self.md("| Name | Expr |\n|---|---|\n| Pro | `` `a|b` `` |\n"), "| Pro | `` `a|b` `` |", "| Pro | `` `ab` `` |")))
    }

    @Test func guardMismatchedBacktickRunIsPlainText() {
        #expect(Self.offered(Self.run(Self.md("| Name | Expr |\n|---|---|\n| Pro | `a|b`` |\n"), "| Pro | `a|b`` |", "| Pro | `c|d`` |")))
    }

    @Test func guardBulletToNumberedItem() {
        #expect(Self.offered(Self.run(Self.md("# T\n\n- task\n"), "- task", "1. task")))
    }

    @Test func guardIndentingAColumnZeroLine() {
        #expect(Self.offered(Self.run(Self.snap("intro\nindent this block\nend\n", "n.txt", "plain"), "indent this block", "    indent this block")))
    }

    @Test func guardListItemToHeading() {
        #expect(Self.offered(Self.run(Self.md("# T\n\n- release notes\n"), "- release notes", "## Release notes")))
    }

    @Test func guardYAMLBareDash() {
        #expect(Self.offered(Self.run(Self.snap("items:\n- value\n- other\n", "a.yaml", "yaml"), "- value", "-")))
    }

    // MARK: cedric-use-05 round 3: fewer lines, tab after the marker

    @Test func fixRowDroppedWhenLinesShrink() {
        #expect(Self.refused(Self.run(Self.md("intro\n| A | B |\n|---|---|\n| 1 | 2 |\n"), "intro\n| A | B |", "intro revised")))
    }

    @Test func fixListItemDroppedWhenLinesShrink() {
        #expect(Self.refused(Self.run(Self.md("title\n- task\nnext\n"), "title\n- task", "title updated")))
    }

    /// Copilot's input (two lines to two lines): already refused before this round, so a guard on both sides.
    @Test func guardListItemLostSameLineCountStillRefused() {
        #expect(Self.refused(Self.run(Self.md("title\n- task\nnext\n"), "title\n- task", "title updated\nnote")))
    }

    @Test func fixTabListItemToProse() {
        #expect(Self.refused(Self.run(Self.md("-\tcall Ana\n"), "-\tcall Ana", "call Ana")))
    }

    @Test func guardTabListItemKept() {
        #expect(Self.offered(Self.run(Self.md("-\tcall Ana\n"), "-\tcall Ana", "-\tcall Ana today")))
    }

    @Test func guardRowsKeptWhileDroppingProse() {
        #expect(Self.offered(Self.run(Self.md("intro\n| A | B |\n|---|---|\n"), "intro\n| A | B |", "| A | B |")))
    }

    @Test func guardItemKeptInFewerLines() {
        #expect(Self.offered(Self.run(Self.md("title\n- task\nnext\n"), "title\n- task", "- title updated task")))
    }

    @Test func guardSameCountOfRowsAndItems() {
        #expect(Self.offered(Self.run(Self.md("| A | B |\n| 1 | 2 |\n"), "| A | B |\n| 1 | 2 |", "| A | B |\n| 3 | 4 |")))
        #expect(Self.offered(Self.run(Self.md("- a\n- b\n"), "- a\n- b", "- a\n- c")))
    }

    // MARK: round 4: lines inside a fenced code block are code, not rows or items

    @Test func fixRowInFencedBlockNotCounted() {
        #expect(Self.offered(Self.run(Self.md("```txt\nnote\n| A | B |\n```\n"), "note\n| A | B |", "note updated")))
    }

    @Test func fixItemInFencedBlockNotCounted() {
        #expect(Self.offered(Self.run(Self.md("```txt\nnote\n-\tcall Ana\n```\n"), "note\n-\tcall Ana", "note updated")))
    }

    @Test func fixFenceOpeningInsideTheEditRange() {
        #expect(Self.offered(Self.run(Self.md("x\n```\n| A | B |\n```\n"), "x\n```\n| A | B |", "y")))
    }

    @Test func fixTildeFence() {
        #expect(Self.offered(Self.run(Self.md("~~~\nnote\n| A | B |\n~~~\n"), "note\n| A | B |", "note updated")))
    }

    @Test func fixUnclosedFenceRestIsCode() {
        #expect(Self.offered(Self.run(Self.md("```\nnote\n- task\n| A | B |\n"), "note\n- task\n| A | B |", "note updated")))
    }

    /// A fence that opens late and is never closed: the rest of the document is code (CommonMark); the row above it still counts.
    @Test func fixUnclosedFenceAtEndOfDocument() {
        let doc = "# T\n\n| A | B |\n```\nnote\n| C | D |"
        #expect(Self.offered(Self.run(Self.md(doc), "note\n| C | D |", "note updated")))
        #expect(Self.refused(Self.run(Self.md(doc), "# T\n\n| A | B |", "# T")))
    }

    @Test func guardRowOutsideFenceStillRefused() {
        #expect(Self.refused(Self.run(Self.md("```\ncode\n```\nnote\n| A | B |\n"), "note\n| A | B |", "note updated")))
    }

    @Test func guardItemOutsideFenceStillRefused() {
        #expect(Self.refused(Self.run(Self.md("~~~\ncode\n~~~\nnote\n-\tcall Ana\n"), "note\n-\tcall Ana", "note updated")))
    }

    @Test func guardRowAfterClosedFenceSameLineCountStillRefused() {
        #expect(Self.refused(Self.run(Self.md("```\ncode\n```\n| A | B |\n"), "| A | B |", "35")))
    }
}
