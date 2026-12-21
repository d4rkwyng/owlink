import Foundation
import Testing
@testable import CedricCore

// These tests pin the CURRENT HardWrap (Reflow Paragraph) behavior around front
// matter and "---" blocks, recorded after astra-538 was shelved and the base
// behavior accepted. They must stay green. Any change to them needs HK-47.
// Columns are 40 and the caret is on the marker word.
@Suite(.offPool) struct HardWrapFrontMatterGuardTests {
    func apply(_ text: String, at loc: Int, length: Int = 0, columns: Int = 40) -> String {
        let ns = text as NSString
        guard let range = HardWrap.paragraphRange(for: NSRange(location: loc, length: length), in: ns) else { return text }
        return ns.replacingCharacters(in: range, with: HardWrap.reflow(ns.substring(with: range), columns: columns))
    }

    func at(_ text: String, _ marker: String) -> Int { (text as NSString).range(of: marker).location }

    // A body paragraph after a blank line is ordinary text, reflowed as ever.
    @Test func hardWrapFMBodyAfterBlankReflowsGuard() {
        let text = "---\na: 1\n\nb: x\n  y\n---\n\nbody text\nmore\n"
        #expect(apply(text, at: at(text, "body")) == "---\na: 1\n\nb: x\n  y\n---\n\nbody text more\n")
    }

    // MARK: GUARD (the base already gets these right)

    // The first line is not "---": never front matter, so the paragraph after
    // the blank line is ordinary prose (and joins), as on the base.
    @Test func hardWrapFMFirstLineNotRuleIsOrdinaryGuard() {
        let text = "Intro\n---\ntitle: A\n\nbody one\nbody two\n---\n"
        #expect(apply(text, at: at(text, "body one")) == "Intro\n---\ntitle: A\n\nbody one body two\n---\n")
        let spaced = " ---\ntitle: A\n\nbody one\nbody two\n---\n"
        #expect(apply(spaced, at: at(spaced, "body one")) == " ---\ntitle: A\n\nbody one body two\n---\n")
        let blankFirst = "\n---\ntitle: A\n\nbody one\nbody two\n---\n"
        #expect(apply(blankFirst, at: at(blankFirst, "body one")) == "\n---\ntitle: A\n\nbody one body two\n---\n")
    }

    // No closing line: not front matter, the paragraph after the blank joins.
    @Test func hardWrapFMUnclosedIsOrdinaryGuard() {
        let text = "---\ntitle: A\n\nbody one\nbody two\n"
        #expect(apply(text, at: at(text, "body one")) == "---\ntitle: A\n\nbody one body two\n")
    }

    // Front matter with no blank line stays as written (base: kept in reflow).
    @Test func hardWrapFMPlainBlockUnchangedGuard() {
        let text = "---\ntitle: A very long title that goes past the forty column limit\ntags: [a, b]\n---\nbody one\nbody two\n"
        #expect(apply(text, at: at(text, "title")) == "---\ntitle: A very long title that goes past the forty column limit\ntags: [a, b]\n---\nbody one body two\n")
    }

    // Round 3 case 1: a "---" inside a fence after front matter is not a closer.
    @Test func hardWrapFMR3DividerInsideFenceKeepsFenceGuard() {
        let text = "---\nNote: Example\n\n~~~yaml\n---\none: 1\ntwo: 2\n~~~\n"
        #expect(apply(text, at: at(text, "one")) == text)
    }

    // Round 3 case 2: a fence opened in a YAML scalar, a rule after a blank line.
    @Test func hardWrapFMR3BlankBeforeSecondRuleKeepsFenceGuard() {
        let text = "---\nsample: |\n  ~~~\n---\n\n---\n~~~yaml\n---\none: 1\ntwo: 2\n~~~\n"
        #expect(apply(text, at: at(text, "one")) == text)
    }

    // Round 3 case 4: a table inside an HTML comment, then prose.
    @Test func hardWrapFMR3HTMLCommentTableThenProseGuard() {
        let text = "<!--\n| A | B |\n| - | - |\n| 1 | 2 | -->\none\ntwo\n"
        #expect(apply(text, at: at(text, "one")) == "<!--\n| A | B |\n| - | - |\n| 1 | 2 | -->\none two\n")
    }

    // Round 3 case 5: a four-space indented block, then prose.
    @Test func hardWrapFMR3IndentedCodeThenProseGuard() {
        let text = "    | A | B |\n    | --- | --- |\none\ntwo\n"
        #expect(apply(text, at: at(text, "one")) == "    | A | B |\n    | --- | --- |\none two\n")
    }

    // Round 3 case 6: a quoted heading after a tab.
    @Test func hardWrapFMR3QuoteTabHeadingThenProseGuard() {
        let text = ">\t# Cats | Dogs\n> | --- | --- |\n> one\n> two\n"
        #expect(apply(text, at: at(text, "one")) == ">\t# Cats | Dogs\n> | --- | --- |\n> one two\n")
    }

    // From b07bcda9 (adapted): a rule right after front matter, then a fenced
    // YAML sample whose first line is "---".
    @Test func hardWrapFMRuleAfterFrontMatterKeepsFenceGuard() {
        let text = "---\ntitle: Demo\n...\n---\n~~~yaml\n---\none: 1\ntwo: 2\n~~~\n"
        #expect(apply(text, at: at(text, "one")) == text)
    }

    // From b07bcda9: a document between two rules is not front matter when
    // its first line is not a YAML key.
    @Test func hardWrapFMDividerWrappedDocReflowsGuard() {
        let text = "---\n**Notes**\n\none\ntwo\n\n---\n"
        #expect(apply(text, at: at(text, "one")) == "---\n**Notes**\n\none two\n\n---\n")
    }

    // From b07bcda9: an ATX heading or a list item with a pipe is not a table header.
    @Test func hardWrapFMHeadingWithPipeIsNotTableHeaderGuard() {
        let heading = "# Cats | Dogs\n| --- | --- |\none\ntwo\n"
        #expect(apply(heading, at: at(heading, "one")) == "# Cats | Dogs\n| --- | --- |\none two\n")
        let item = "- a | b\n| --- | --- |\none\ntwo\n"
        #expect(apply(item, at: at(item, "one")) == "- a | b\n| --- | --- |\none two\n")
    }

    // From b07bcda9: a two-line HTML comment ends a table.
    @Test func hardWrapFMMultilineHTMLCommentEndsTableGuard() {
        let text = "| a | b |\n| --- | --- |\n<!-- This comment\nends on line four -->\none\ntwo\n"
        let want = "| a | b |\n| --- | --- |\n<!-- This comment ends on line four -->\none two\n"
        #expect(apply(text, at: at(text, "one")) == want)
    }

    // From b07bcda9: a tab after ">" leaves too much indent for a fence opener.
    @Test func hardWrapFMQuoteTabSpacesIsNotFenceGuard() {
        let text = ">\t  ~~~\n>\n> one\n> two\n"
        #expect(apply(text, at: at(text, "one")) == ">\t  ~~~\n>\n> one two\n")
    }

    // Mid-document "---" blocks keep the base behavior (left alone when they
    // are one paragraph: reflow keeps a "---" ... "---" run at the start of
    // the range as written).
    @Test func hardWrapFMMidDocBlockKeepsBaseBehaviorGuard() {
        let text = "Intro\n\n---\none\ntwo\n---\n"
        #expect(apply(text, at: at(text, "one")) == text)
    }

    // The same mid-document block with a key and a blank line inside: base
    // behavior, the paragraph after the blank reflows, the rule stays.
    @Test func hardWrapFMMidDocBlockWithBlankKeepsBaseBehaviorGuard() {
        let text = "Intro\n\n---\nk: v\n\nx\ny\n---\n"
        #expect(apply(text, at: at(text, "x\ny")) == "Intro\n\n---\nk: v\n\nx y\n---\n")
    }

    // Round 3 case, tagged key "!!str 2024: archive" inside real front
    // matter. The base keeps the block (no blank line, so it is one paragraph
    // that reflow keeps as written); opaque keeps it too, nothing is joined.
    @Test func hardWrapFMTaggedKeyStaysUnjoinedGuard() {
        let text = "---\ntitle: Demo\n!!str 2024: archive\n---\n"
        #expect(apply(text, at: at(text, "title")) == text)
    }

    // Round 3 case, a comment line starting with a keycap emoji ("#" + U+FE0F
    // + U+20E3 is one Character). Base keeps the block; so does opaque.
    @Test func hardWrapFMKeycapCommentLineStaysUnjoinedGuard() {
        let text = "---\ntitle: A\n#\u{FE0F}\u{20E3} Notes\ndraft: true\n---\n"
        #expect(apply(text, at: at(text, "title")) == text)
    }

    // Prose that starts with "..." and no front matter at all: base reflows.
    @Test func hardWrapFMEllipsisProseIsOrdinaryGuard() {
        let text = "... and then: silence\n  all around\n"
        #expect(apply(text, at: at(text, "and")) == "... and then: silence all around\n")
    }

    // "..." closes the block only when it is the whole line and outside a fence.
    @Test func hardWrapFMDotsInsideFenceIsNotCloserGuard() {
        let text = "---\nnote: x\n\n~~~yaml\n...\none: 1\ntwo: 2\n~~~\n"
        #expect(apply(text, at: at(text, "one")) == text)
    }

    // Review 1 finding 2: a second "---" block right after the closer (kept by
    // the base, which starts its paragraph at that divider) stays kept, with
    // the caret in it or in the first block.
    @Test func hardWrapFMSecondBlockAfterCloserKeepsBaseGuard() {
        let text = "---\ntitle: A\n\n---\nname: Alice\nrole: Editor\n---\n"
        #expect(apply(text, at: at(text, "name")) == text)
        #expect(apply(text, at: at(text, "title")) == text)
    }

    // Review 1 finding 3: a mid-document block with a fenced "---" inside it
    // keeps the base's reading (reflow itself is unchanged).
    @Test func hardWrapFMMidDocBlockWithFencedRuleKeepsBaseGuard() {
        let text = "Intro\n\n---\ntitle: A\n~~~\n---\n~~~\n---\none\ntwo\n"
        #expect(apply(text, at: at(text, "one")) == text)
    }

    // Review 2 finding 1: a fenced sample right below the closer. The base
    // reads "x: 1" as the paragraph start and keeps the fence; so must the tip.
    @Test func hardWrapFMFenceBelowCloserKeepsBaseGuard() {
        let text = "---\nk: v\n\nx: 1\n---\n~~~yaml\n---\none: 1\ntwo: 2\n~~~\n"
        #expect(apply(text, at: at(text, "one")) == text)
    }

    // Review 2 finding 2: a selection from the closer into the second block.
    @Test func hardWrapFMSelectionCrossingCloserKeepsBaseGuard() {
        let text = "---\ntitle: A\n\n---\nname: Alice\nrole: Editor\n---\n"
        let from = (text as NSString).range(of: "---\nname").location
        #expect(apply(text, at: from, length: 8) == text)
    }

    // Review 2 finding 3: a caret at the very end of an unclear block with no
    // final newline.
    @Test func hardWrapFMCaretAtEndOfAmbiguousBlockKeepsBaseGuard() {
        let text = "---\nk: v\n\n~~~\n---\nx: 1\ny: 2\n~~~\n---"
        #expect(apply(text, at: (text as NSString).length) == text)
    }

    // Review 1 finding 1: a four-space "~~~" does not close a fence, so the
    // block's end is unclear; the text below the first "---" stays as the base
    // left it, and the block itself is left alone.
    @Test func hardWrapFMIndentedFenceCloserKeepsBaseGuard() {
        let text = "---\ntitle: A\n~~~\n    ~~~\n\n---\none: 1\ntwo: 2\n~~~\n---\n"
        #expect(apply(text, at: at(text, "one")) == text)
        #expect(apply(text, at: at(text, "title")) == text)
    }
}
