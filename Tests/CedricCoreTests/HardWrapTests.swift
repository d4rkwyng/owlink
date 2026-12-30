import Foundation
import Testing
@testable import CedricCore

/// Reflow Paragraph's engine (HardWrap): what it keeps, what it never splits,
/// widths, and the paragraph range. Every expectation is on text, never on time.
@Suite(.offPool) struct HardWrapTests {
    func wrap(_ s: String, _ columns: Int = 20) -> String { HardWrap.reflow(s, columns: columns) }
    func lines(_ s: String, _ columns: Int = 20) -> [String] {
        var l = wrap(s, columns).components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l
    }

    // MARK: Plain paragraphs

    @Test func fillsToTheColumnAndNoFurther() {
        let text = "The quick brown fox jumps over the lazy dog and keeps running far away\n"
        let out = lines(text, 20)
        #expect(out == ["The quick brown fox", "jumps over the lazy", "dog and keeps", "running far away"])
        #expect(out.allSatisfy { HardWrap.width(of: $0) <= 20 })
    }

    @Test func joinsShortLinesBackUp() {
        #expect(lines("one\ntwo\nthree\nfour\n", 40) == ["one two three four"])
    }

    @Test func keepsBlankLinesAndTheFinalNewline() {
        let text = "aaa bbb ccc ddd\n\n\nline two here\n  \nlast paragraph words\n"
        #expect(wrap(text, 10) == "aaa bbb\nccc ddd\n\n\nline two\nhere\n  \nlast\nparagraph\nwords\n")
        // No final newline stays none; an empty text stays empty.
        #expect(wrap("aaa bbb ccc", 8) == "aaa bbb\nccc")
        #expect(wrap("") == "")
        #expect(wrap("\n\n") == "\n\n")
    }

    @Test func collapsesRunsOfSpacesBetweenWords() {
        #expect(wrap("a   b \t c", 40) == "a b c")
    }

    @Test func isIdempotent() {
        let texts = [
            "The quick brown fox jumps over the lazy dog and keeps running far away from here.\n\nSecond one.\n",
            "- a list item that is far too long to fit in one line of text\n- short\n  continued\n1. numbered item that also wraps over several lines of text\n",
            "> a quoted paragraph that is also far too long for a single line\n> second quoted line\n",
            "    indented paragraph with several words that need to wrap around the column\n    second\n",
            "中文文字需要换行处理，这是一段很长的中文文字。\nEnglish mixed 中文 text with 😀 emoji and `code span` and https://example.com/a/long/url/path\n",
            "line with hard break  \nnext line that is long enough to wrap around somewhere here\n",
        ]
        for t in texts {
            for c in [12, 20, 30, 72] {
                let once = wrap(t, c)
                #expect(wrap(once, c) == once, "column \(c): \(t.prefix(30))")
            }
        }
    }

    @Test func onlyWhitespaceChanges() {
        // Prose without markers: the words and their order are untouched.
        let text = "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.\n\nUt enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.\n"
        for c in [10, 17, 30, 72] {
            let strip: (String) -> String = { $0.filter { !$0.isWhitespace } }
            #expect(strip(wrap(text, c)) == strip(text))
            #expect(lines(text, c).allSatisfy { $0.isEmpty || HardWrap.width(of: $0) <= max(c, 12) })
        }
    }

    @Test func aLongWordGetsALineOfItsOwn() {
        #expect(lines("see Pneumonoultramicroscopicsilicovolcanoconiosis now", 20)
                == ["see", "Pneumonoultramicroscopicsilicovolcanoconiosis", "now"])
    }

    // MARK: Indentation

    @Test func keepsTheFirstLinesIndentAndTheSecondLinesForTheRest() {
        // Hanging indent.
        #expect(lines("  alpha beta gamma delta\n    epsilon zeta eta", 16)
                == ["  alpha beta", "    gamma delta", "    epsilon zeta", "    eta"])
        // One line: every line takes its indent.
        #expect(lines("\tone two three four five", 14) == ["\tone two", "\tthree four", "\tfive"])
    }

    // MARK: Lists and quotes

    @Test func listMarkersStayOnTheFirstLineAndTheRestHangUnderTheText() {
        let text = "- one two three four five six\n- seven\n* star item with a very long text here\n+ plus item with a very long text here\n"
        #expect(lines(text, 16) == [
            "- one two three", "  four five six", "- seven",
            "* star item with", "  a very long", "  text here",
            "+ plus item with", "  a very long", "  text here"])
        let numbered = "1. first item text that wraps\n10) tenth item text that wraps\n"
        #expect(lines(numbered, 16) == ["1. first item", "   text that", "   wraps", "10) tenth item", "    text that", "    wraps"])
    }

    @Test func nestedListsAndTaskBoxesKeepTheirIndent() {
        let text = "- parent item text here\n  - child item with long text\n    continued child\n- [ ] task with a long description\n- [x] done task with long text\n"
        #expect(lines(text, 18) == [
            "- parent item text", "  here",
            "  - child item", "    with long text", "    continued", "    child",
            "- [ ] task with a", "  long description",
            "- [x] done task", "  with long text"])
    }

    @Test func aNewMarkerStartsANewItemAndALazyLineJoinsTheItem() {
        #expect(lines("- one\ntwo\n- three\n", 40) == ["- one two", "- three"])
    }

    @Test func quotesKeepTheirPrefixOnEveryLine() {
        #expect(lines("> a quoted paragraph that is long enough to wrap\n", 20)
                == ["> a quoted paragraph", "> that is long", "> enough to wrap"])
        #expect(lines(">> nested quote with enough text to wrap\n", 20) == [">> nested quote with", ">> enough text to", ">> wrap"])
        #expect(lines("> > spaced nested quote text that wraps here\n", 22) == ["> > spaced nested", "> > quote text that", "> > wraps here"])
        // A bare ">" line is a paragraph break and stays.
        #expect(wrap("> one\n> two\n>\n> three four\n", 40) == "> one two\n>\n> three four\n")
        // A list inside a quote.
        #expect(lines("> - item text that is long enough to wrap\n", 20) == ["> - item text that", ">   is long enough", ">   to wrap"])
    }

    // MARK: Never split

    @Test func neverSplitsAURL() {
        let url = "https://example.com/a/very/long/path/that/exceeds/the/column?q=1&r=2"
        #expect(lines("visit \(url) for more information", 20) == ["visit", url, "for more information"])
        #expect(lines("see www.example.com/long/path/with/many/parts please", 15) == ["see", "www.example.com/long/path/with/many/parts", "please"])
        // A Markdown link: the text may wrap, the (url) part doesn't.
        let link = "[the docs](https://example.com/documentation/index.html)"
        let out = lines("read \(link) today", 20)
        #expect(out.contains { $0.contains("(https://example.com/documentation/index.html)") })
        // A URL next to CJK text isn't cut at the CJK.
        #expect(lines("见 https://例え.jp/路径/文件 谢谢", 12).contains("https://例え.jp/路径/文件"))
    }

    @Test func neverSplitsAnInlineCodeSpan() {
        #expect(lines("call `some function(a, b)` then continue on here", 20) == ["call", "`some function(a, b)`", "then continue on", "here"])
        #expect(lines("use ``a `tick` inside`` now please ok", 14) == ["use", "``a `tick` inside``", "now please ok"])
        // An unmatched backtick is just a character.
        #expect(lines("a lone ` backtick and more words after", 14) == ["a lone `", "backtick and", "more words", "after"])
    }

    // MARK: Left alone

    @Test func leavesCodeFencesHeadingsTablesAndFrontMatterAlone() {
        let text = """
        ---
        title: A very long title that is not reflowed because it is front matter
        ---
        # A very long heading that must stay on one single line as written
        Some prose that is far too long for the column and needs to wrap.
        ```
        let x = this is code that is far too long for the column and must stay
          indented
        ```
        | a | b | c | very long table row that stays |
        [ref]: https://example.com/a/long/reference/definition "A title"
        Tail prose that is far too long for the column too.

        """
        let out = wrap(text, 24)
        for kept in ["title: A very long title that is not reflowed because it is front matter",
                     "# A very long heading that must stay on one single line as written",
                     "let x = this is code that is far too long for the column and must stay",
                     "  indented",
                     "| a | b | c | very long table row that stays |",
                     "[ref]: https://example.com/a/long/reference/definition \"A title\""] {
            #expect(out.components(separatedBy: "\n").contains(kept), "kept: \(kept)")
        }
        #expect(out.contains("Some prose that is far\ntoo long for the column"))
    }

    @Test func aHardBreakEndsTheLineWhereItWas() {
        #expect(wrap("first line  \nsecond line that is long enough to wrap\n", 20) == "first line  \nsecond line that is\nlong enough to wrap\n")
        #expect(wrap("first\\\nsecond\n", 40) == "first\\\nsecond\n")
    }

    // MARK: Widths

    @Test func widthsAreDisplayCells() {
        #expect(HardWrap.width(of: "abc") == 3)
        #expect(HardWrap.width(of: "中文") == 4)
        #expect(HardWrap.width(of: "ひらがなカタカナ") == 16)
        #expect(HardWrap.width(of: "한글") == 4)
        #expect(HardWrap.width(of: "Ａ") == 2)                          // fullwidth Latin
        #expect(HardWrap.width(of: "😀") == 2)
        #expect(HardWrap.width(of: "👨‍👩‍👧‍👦") == 2)                          // a ZWJ family is one emoji
        #expect(HardWrap.width(of: "🇯🇵") == 2)                          // a flag
        #expect(HardWrap.width(of: "1️⃣") == 2)                          // a keycap
        #expect(HardWrap.width(of: "❤️") == 2)                          // text-style heart with emoji selector
        #expect(HardWrap.width(of: "e\u{0301}") == 1)                    // e + combining acute
        #expect(HardWrap.width(of: "a\u{200B}b") == 2)                   // zero-width space
        #expect(HardWrap.width(of: "\t") == HardWrap.tabWidth)
        #expect(HardWrap.width(of: "é") == 1)
    }

    @Test func emojiCountTwoWhenFilling() {
        // Each emoji is 2 cells: three with their spaces are 8, a fourth would be 11.
        #expect(lines("😀 😀 😀 😀 😀 😀", 11) == ["😀 😀 😀 😀", "😀 😀"])
        #expect(lines("😀 😀 😀 😀 😀 😀", 8) == ["😀 😀 😀", "😀 😀 😀"])
        // A family sequence and a flag are one emoji each.
        #expect(lines("👨‍👩‍👧‍👦 🇯🇵 👨‍👩‍👧‍👦 🇯🇵", 8) == ["👨‍👩‍👧‍👦 🇯🇵 👨‍👩‍👧‍👦", "🇯🇵"] )
        // Combining marks add nothing: 10 "é" (decomposed) fill a 10-column line.
        let decomposed = String(repeating: "e\u{0301}", count: 10)
        #expect(lines("\(decomposed) \(decomposed)", 10) == [decomposed, decomposed])
    }

    @Test func cjkBreaksBetweenCharactersWithoutInsertingSpaces() {
        let text = "中文文字需要换行处理这是一段很长的中文文字"        // 21 characters, 42 cells
        let out = lines(text, 20)
        #expect(out.allSatisfy { HardWrap.width(of: $0) <= 20 })
        #expect(out.joined() == text, "no space was added")
        #expect(out.count == 3 && HardWrap.width(of: out[0]) == 20)
        // Two lines of CJK join with no space between them.
        #expect(lines("中文\n文字\n", 40) == ["中文文字"])
        // But a space between Latin and CJK as typed stays one space.
        #expect(lines("abc 中文 def", 40) == ["abc 中文 def"])
    }

    @Test func noLineStartsWithClosingPunctuationOrEndsWithOpening() {
        let text = "中文文字需要换行。这是一段很长的文字（带括号的内容）结束。"
        for c in 8...24 {
            let out = lines(text, c)
            #expect(out.joined() == text)
            for l in out {
                #expect(!"，。、！？；：）」』】》".contains(l.first!), "col \(c): \(l)")
                #expect(!"（「『【《".contains(l.last!), "col \(c): \(l)")
            }
        }
    }

    // MARK: Paragraph range

    func range(_ text: String, _ loc: Int, _ len: Int = 0) -> String? {
        HardWrap.paragraphRange(for: NSRange(location: loc, length: len), in: text as NSString)
            .map { (text as NSString).substring(with: $0) }
    }

    @Test func aCaretMeansItsParagraph() {
        let t = "one\ntwo\n\nthree\nfour\n\nfive"
        #expect(range(t, 1) == "one\ntwo\n")
        #expect(range(t, 5) == "one\ntwo\n")
        #expect(range(t, 10) == "three\nfour\n")
        #expect(range(t, t.count) == "five")                  // caret at the very end, no final newline
        #expect(range(t, 8) == nil)                           // on the blank line
        #expect(range("a\n\n", 3) == nil)                     // after the last newline
        #expect(range("", 0) == nil)
    }

    @Test func aSelectionWidensToWholeParagraphs() {
        let t = "one\ntwo\n\nthree\nfour\n\nfive\n"
        #expect(range(t, 5, 8) == "one\ntwo\n\nthree\nfour\n")      // from mid "two" to mid "three"
        #expect(range(t, 0, 4) == "one\ntwo\n")                      // "one\n" selected: the paragraph, not the blank line after
        #expect(range(t, 0, t.count) == t)                           // all of it
        #expect(range(t, 8, 1) == nil)                               // a selection of only a blank line
        // A selection ending at the start of a line doesn't take that line.
        #expect(range(t, 0, 9) == "one\ntwo\n\n")
    }

    // MARK: The tool

    @Test func reflowParagraphIsATextToolThatUsesTheColumn() throws {
        let text = "The quick brown fox jumps over the lazy dog\n"
        #expect(try TextTools.apply(.reflowParagraph, to: text, columns: 20) == "The quick brown fox\njumps over the lazy\ndog\n")
        #expect(try TextTools.apply(.reflowParagraph, to: text) == text, "the default is the Readable Width column, 72")
        #expect(TextTool.reflowParagraph.displayName == "Reflow Paragraph")
        #expect(TextTool.reflowParagraph.isParagraphBased && !TextTool.reflowParagraph.isLineBased)
        #expect(TextTool.allCases.filter(\.isParagraphBased) == [.reflowParagraph])
        #expect(!TextTool.reflowParagraph.displayName.lowercased().contains("colour"))
    }

    /// hunt30-10: a line whose only text is a backslash is text, not a hard break of nothing.
    @Test func aLoneBackslashAndNoBreakSpacesStay() {
        #expect(HardWrap.reflow("- [x]   \\\n", columns: 72).contains("\\"))
        #expect(HardWrap.reflow("one\n\n\u{A0}\\\n\ntwo", columns: 72) == "one\n\n\u{A0}\\\n\ntwo")
        #expect(HardWrap.reflow("Il coûte 10\u{A0}€ ici\net là\u{A0}", columns: 72).filter { $0 == "\u{A0}" }.count == 2)
        #expect(HardWrap.reflow("one  two\\\nthree", columns: 72) == "one two\\\nthree")
    }
}
