import Foundation
import Testing
@testable import CedricCore

/// Obsidian `%%comments%%` against indented code. The block renderer treats a
/// line as indented code when it has four columns of indent (a tab counts as
/// up to four) at a block boundary. A paragraph continuation and a list or
/// quote continuation that is not itself indented code are not code.
private func astra33HTML(_ source: String) -> String {
    Markdown.render(source, options: Markdown.Options(obsidian: true))
        .replacingOccurrences(of: #" data-line="\d+""#, with: "", options: .regularExpression)
}

@Suite struct MarkdownCommentTests {
    // MARK: Fixes (fail before indented code is left untouched)

    /// A `%%` inside an indented code block is literal, and a comment after
    /// the block still strips.
    @Test func astra33IndentedCodeKeepsPercentMarkers() {
        let html = astra33HTML("para\n\n    code %% here\n\nafter %%hidden%% text\n")
        #expect(html.contains("<code>code %% here\n</code>"), "\(html)")
        #expect(html.contains("<p>after  text</p>"), "\(html)")
        #expect(!html.contains("hidden"), "\(html)")
    }

    /// The same block at the start of the document, with no paragraph ahead of it.
    @Test func astra33IndentedCodeAtDocumentStartKeepsPercentMarkers() {
        let html = astra33HTML("    code %% here\n\nafter %%hidden%% text\n")
        #expect(html.contains("<code>code %% here\n</code>"), "\(html)")
        #expect(html.contains("<p>after  text</p>"), "\(html)")
        #expect(!html.contains("hidden"), "\(html)")
    }

    /// A tab is four columns, the same indent the block renderer uses.
    @Test func astra33TabIndentedCodeKeepsPercentMarkers() {
        let html = astra33HTML("para\n\n\tcode %% here\n\nafter %%hidden%% text\n")
        #expect(html.contains("<code>code %% here\n</code>"), "\(html)")
        #expect(html.contains("<p>after  text</p>"), "\(html)")
        #expect(!html.contains("hidden"), "\(html)")
    }

    /// A later line of the same block is code because the line above it is.
    @Test func astra33IndentedCodeContinuationKeepsPercentMarkers() {
        let html = astra33HTML("para\n\n    code\n    %% still literal\n\nafter %%hidden%% text\n")
        #expect(html.contains("%% still literal"), "\(html)")
        #expect(html.contains("<p>after  text</p>"), "\(html)")
        #expect(!html.contains("hidden"), "\(html)")
    }

    /// Eight spaces inside a list item is code after the item's marker indent
    /// is removed (the marker takes two columns). Four spaces is not.
    @Test func astra33IndentedCodeInsideAListItemKeepsPercentMarkers() {
        let code = String(repeating: " ", count: 8) + "code %% here"
        let html = astra33HTML("- item\n\n\(code)\n\nafter %%hidden%% text\n")
        #expect(html.contains("code %% here"), "\(html)")
        #expect(html.contains("<p>after  text</p>"), "\(html)")
        #expect(!html.contains("hidden"), "\(html)")
    }

    /// Two tabs after `>` are indented code inside the quote.
    @Test func astra33IndentedCodeInsideAQuoteKeepsPercentMarkers() {
        let html = astra33HTML(">\t\tcode %% here\n\nafter %%hidden%% text\n")
        #expect(html.contains("code %% here"), "\(html)")
        #expect(html.contains("<p>after  text</p>"), "\(html)")
        #expect(!html.contains("hidden"), "\(html)")
    }

    // MARK: Guards (already pass; the fix must not strip these differently)

    @Test func astra33OrdinaryCommentStillStrips() {
        #expect(astra33HTML("a %%c%% b") == "<p>a  b</p>\n")
    }

    @Test func astra33MultilineCommentStillStrips() {
        #expect(astra33HTML("one\n\n%%\nsecret\nlines\n%%\n\ntwo") == "<p>one</p>\n<p>two</p>\n")
    }

    @Test func astra33FencedCodeKeepsPercentMarkers() {
        let html = astra33HTML("```\na %% b\n```\n")
        #expect(html.contains("a %% b"), "\(html)")
        #expect(!html.contains("hidden"))
    }

    @Test func astra33BacktickSpanKeepsPercentMarkers() {
        #expect(astra33HTML("a `%%c%%` b") == "<p>a <code>%%c%%</code> b</p>\n")
    }

    /// Four spaces with no blank line continues the paragraph, so the comment strips.
    @Test func astra33ParagraphContinuationStillStrips() {
        let html = astra33HTML("para\n    a %%c%% b\n")
        #expect(html.contains("para"), "\(html)")
        #expect(html.contains("a  b"), "\(html)")
        #expect(!html.contains("%%"), "\(html)")
        #expect(!html.contains("<pre>"), "\(html)")
    }

    /// Four spaces under a list item continues the item. It is not indented code.
    @Test func astra33ListContinuationStillStrips() {
        let html = astra33HTML("- item\n\n    %%c%% more\n")
        #expect(html.contains("item"), "\(html)")
        #expect(html.contains("more"), "\(html)")
        #expect(!html.contains("%%"), "\(html)")
        #expect(!html.contains("<pre>"), "\(html)")
    }

    /// Three spaces is never an indented code block.
    @Test func astra33ThreeSpaceIndentStillStrips() {
        let html = astra33HTML("para\n\n   a %%c%% b\n")
        #expect(html.contains("a  b"), "\(html)")
        #expect(!html.contains("%%"), "\(html)")
        #expect(!html.contains("<pre>"), "\(html)")
    }

    /// Five spaces after `>` leave four columns of content, but the line
    /// continues the quote's paragraph, so the comment still strips.
    @Test func astra33QuoteContinuationStillStrips() {
        let html = astra33HTML("> item\n>" + String(repeating: " ", count: 5) + "%%c%% more\n")
        #expect(html.contains("item"), "\(html)")
        #expect(html.contains("more"), "\(html)")
        #expect(!html.contains("%%"), "\(html)")
        #expect(!html.contains("<pre>"), "\(html)")
    }

    // MARK: Open comment (an indented line is still comment text)

    /// Four spaces and no blank line continue the paragraph, so the line is
    /// not indented code. The `%%` after `secret` closes the comment, the
    /// text after that closer stays, and the next `%%` hides `after`.
    @Test func astra33bOpenCommentStripsIndentedLineWithMarker() {
        let html = astra33HTML("%%\n    secret %% not meant to render\n%%\nafter")
        #expect(!html.contains("secret"), "\(html)")
        #expect(html.contains("not meant to render"), "\(html)")
        #expect(!html.contains("after"), "\(html)")
    }

    /// A blank line, then an indented line, is still inside the open comment.
    @Test func astra33bOpenCommentStripsIndentedLineAfterBlank() {
        let html = astra33HTML("%%\n\n    secret\n%%\nafter")
        #expect(!html.contains("secret"), "\(html)")
        #expect(html.contains("after"), "\(html)")
    }

    /// The closer may sit on an indented line. What follows is a normal paragraph.
    @Test func astra33bOpenCommentClosesOnIndentedLine() {
        let html = astra33HTML("%%\nhidden\n    still hidden %%\nshown")
        #expect(!html.contains("hidden"), "\(html)")
        #expect(html.contains("<p>shown</p>"), "\(html)")
    }

    /// The same closer on a real indented code line (blank line, then four
    /// spaces). The open comment still ends there, and `shown` is a paragraph.
    @Test func astra33bOpenCommentClosesOnIndentedCodeLine() {
        let html = astra33HTML("%%\n\n    still hidden %%\nshown")
        #expect(!html.contains("hidden"), "\(html)")
        #expect(html.contains("<p>shown</p>"), "\(html)")
    }

    // MARK: Guards (pass with and without the indented-code mask)

    @Test func astra33bGuardPlainMultilineCommentStrips() {
        let html = astra33HTML("%%\nhidden\n%%\nafter")
        #expect(!html.contains("hidden"), "\(html)")
        #expect(html.contains("after"), "\(html)")
    }

    @Test func astra33bGuardInlineCommentStrips() {
        let html = astra33HTML("a %%c%% b")
        #expect(html == "<p>a  b</p>\n", "\(html)")
    }
}
