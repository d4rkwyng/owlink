import Testing
@testable import CedricCore

@Suite struct HTMLAttributeTests {
    @Test func doubleQuotedValueSpansBlankLine() {
        let s = spans("<p title=\"first\n\nit's > here\nlast\" id='x'>&amp;", .html)
        #expect(s[0].last?.0 == "\"first" && s[0].last?.1 == .string)
        #expect(s[1].isEmpty)
        #expect(s[2].map(\.0) == ["it's > here"])
        #expect(s[2].map(\.1) == [.string])
        #expect(s[3].map(\.0) == ["last\"", "id", "'x'", ">", "&amp;"])
        #expect(s[3].map(\.1) == [.string, .attribute, .string, .tag, .constant])
    }

    @Test func quotedEndTagDoesNotStartJavaScript() {
        let s = spans("<script data-x=\"a\n</script>let fake = 1;\n\">let real = 2;</script>", .html)
        #expect(s[1].map(\.0) == ["</script>let fake = 1;"])
        #expect(s[1].map(\.1) == [.string])
        #expect(s[2].map(\.0) == ["\"", ">", "let", "2", "</script>"])
        #expect(s[2].map(\.1) == [.string, .tag, .keyword, .number, .tag])
    }

    @Test func singleQuotedValueDelaysCSS() {
        let s = spans("<style title='a\n>\"b'> p { color: red }</style>", .html)
        #expect(s[1].map(\.0) == [">\"b'", ">", "p", "color", "</style>"])
        #expect(s[1].map(\.1) == [.string, .tag, .tag, .key, .tag])
    }

    @Test func closedValueAtLineEndLeavesTagOpen() {
        let s = spans("<img alt='>'\nsrc=\"x\"/>", .html)
        #expect(s[0].map(\.1) == [.tag, .attribute, .string])
        #expect(s[1].map(\.1) == [.attribute, .string, .tag])
    }

    @Test func scriptCommentSurvivesLineBreak() {
        let s = spans("<script>/* open\nstill */let x = 1;</script>\nlet y = 2;", .html)
        #expect(s[1].map(\.1) == [.comment, .keyword, .number, .tag])
        #expect(s[2].isEmpty)
    }

    @Test func standaloneClosingTagLeavesPlainText() {
        let s = spans("</script>let x = 1;", .html)
        #expect(s[0].map(\.0) == ["</script>"])
        #expect(s[0].map(\.1) == [.tag])
    }
}
