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

    // MARK: round 5: the use2 eval's Rewrite Selection records (2026-12-12, main 888d2503)

    /// The use2 eval's person.py (OwlUse2EvalLiveTests, doc "pyclass").
    static let person = [
        "class Person:", "    def __init__(self, name, age):", "        self.name = name", "        self.age = age", "",
        "    def is_adult(self):", "        if self.age >= 18:", "            return True", "        else:", "            return False", "",
        "    def greet(self):", "        return \"Hi, \" + self.name", "",
    ].joined(separator: "\n")
    static let personSelection = "    def is_adult(self):\n        if self.age >= 18:\n            return True\n        else:\n            return False"

    /// The use eval's docker-compose.yml (OwlUseEvalLiveTests, doc "yml").
    static let compose = [
        "services:", "  web:", "    image: nginx:1.27", "    ports:", "      - \"8080:80\"", "    depends_on:", "      - api",
        "  api:", "    image: example/api:4.2", "    environment:", "      - DB_HOST=db", "      - LOG_LEVEL=info",
        "    ports:", "      - \"5000:5000\"", "  db:", "    image: postgres:16", "    volumes:", "      - dbdata:/var/lib/postgresql/data",
        "    environment:", "      - POSTGRES_PASSWORD_FILE=/run/secrets/dbpass", "volumes:", "  dbdata:", "secrets:", "  dbpass:",
        "    file: ./dbpass.txt",
    ].joined(separator: "\n")
    static let composeSelection = "  db:\n    image: postgres:16\n    volumes:\n      - dbdata:/var/lib/postgresql/data\n    environment:\n      - POSTGRES_PASSWORD_FILE=/run/secrets/dbpass"

    /// Rewrite Selection as the app runs it (OwlChatEngine.run with an inline selection: the toolbox holds the
    /// selected text and confines the edit to it); propose_edit's find is the selection, through OwlEditGate.screen.
    static func rewrite(_ text: String, _ name: String, _ lang: String, selection sel: String, _ replace: String) -> OwlToolResult {
        let r = (text as NSString).range(of: sel)
        let s = OwlDocumentSnapshot(text: text, generation: 1, selection: r, fileName: name, language: lang)
        return call(OwlToolbox(snapshot: s, allowed: [.proposeEdit, .getLines], inlineSelection: sel, confinedTo: r), sel, replace)
    }

    static func yaml(_ t: String) -> OwlDocumentSnapshot { snap(t, "c.yml", "yaml") }

    /// use2-apple rw-py: the 5-line method rewritten to one line at column 0 (indent 4 -> 0).
    @Test func guardUse2PyRewriteLosesIndent() {
        #expect(Self.refused(Self.rewrite(Self.person, "person.py", "python", selection: Self.personSelection,
                                          "def is_adult(self): return self.age >= 18")))
    }

    /// The same rewrite keeping the method's indentation is fine, on one line or two.
    @Test func guardUse2PyRewriteKeepsIndent() {
        #expect(Self.offered(Self.rewrite(Self.person, "person.py", "python", selection: Self.personSelection,
                                          "    def is_adult(self): return self.age >= 18")))
        #expect(Self.offered(Self.rewrite(Self.person, "person.py", "python", selection: Self.personSelection,
                                          "    def is_adult(self):\n        return self.age >= 18")))
    }

    /// use2-qwen3-4b rw-yaml: a plain-scalar list item (`KEY=value`) turned into a mapping (`KEY: value`).
    @Test func fixUse2YAMLScalarItemBecomesMapping() {
        #expect(Self.refused(Self.rewrite(Self.compose, "docker-compose.yml", "yaml", selection: Self.composeSelection,
            "  db:\n    image: postgres:16\n    volumes:\n      - dbdata:/var/lib/postgresql/data\n    environment:\n      - POSTGRES_PASSWORD_FILE: /run/secrets/dbpass")))
    }

    @Test func fixYAMLMappingItemBecomesScalar() {
        #expect(Self.refused(Self.run(Self.yaml("people:\n  - name: a\n  - name: b\n"), "  - name: a", "  - name=a")))
    }

    @Test func fixYAMLKeyWithNullValue() {
        #expect(Self.refused(Self.run(Self.yaml("env:\n  - DEBUG\n"), "  - DEBUG", "  - DEBUG:")))
    }

    @Test func fixYAMLFencedInMarkdown() {
        #expect(Self.refused(Self.run(Self.md("# Setup\n\n```yaml\nenv:\n  - KEY=val\n```\n"), "  - KEY=val", "  - KEY: val")))
        #expect(Self.refused(Self.run(Self.md("~~~ yml\nenv:\n  - KEY=val\n~~~\n"), "  - KEY=val", "  - KEY: val")))
    }

    @Test func guardYAMLScalarItemValueChange() {
        #expect(Self.offered(Self.rewrite(Self.compose, "docker-compose.yml", "yaml", selection: "      - LOG_LEVEL=info", "      - LOG_LEVEL=debug")))
    }

    @Test func guardYAMLMappingItemValueChange() {
        #expect(Self.offered(Self.run(Self.yaml("people:\n  - name: a\n  - name: b\n"), "  - name: a", "  - name: c")))
    }

    @Test func guardYAMLQuotedColonIsAScalar() {
        #expect(Self.offered(Self.run(Self.yaml("x:\n  - \"a: b\"\n"), "  - \"a: b\"", "  - \"a: c\"")))
        #expect(Self.offered(Self.run(Self.yaml("x:\n  - 'it''s: here'\n"), "  - 'it''s: here'", "  - 'it''s: there'")))
        #expect(Self.offered(Self.run(Self.yaml("x:\n  - KEY=val\n"), "  - KEY=val", "  - \"KEY: val\"")))
        #expect(Self.offered(Self.run(Self.yaml("ports:\n  - \"8080:80\"\n"), "  - \"8080:80\"", "  - \"8081:80\"")))
    }

    @Test func guardYAMLColonInCommentOrURL() {
        #expect(Self.offered(Self.run(Self.yaml("x:\n  - a # note: y\n"), "  - a # note: y", "  - b # note: y")))
        #expect(Self.offered(Self.run(Self.yaml("x:\n  - http://a.example/x\n"), "  - http://a.example/x", "  - https://a.example/x")))
    }

    /// Items moved, not changed: reordering a mapping item and a scalar item is fine.
    @Test func guardYAMLItemsReordered() {
        #expect(Self.offered(Self.run(Self.yaml("x:\n  - a: 1\n  - b\n"), "  - a: 1\n  - b", "  - b\n  - a: 1")))
    }

    /// Outside YAML the rule does not apply: a Markdown list item and a non-YAML fence.
    @Test func guardScalarToColonOutsideYAML() {
        #expect(Self.offered(Self.run(Self.md("# T\n\n- KEY=val\n"), "- KEY=val", "- KEY: val")))
        #expect(Self.offered(Self.run(Self.md("```txt\n- KEY=val\n```\n"), "- KEY=val", "- KEY: val")))
    }
}
