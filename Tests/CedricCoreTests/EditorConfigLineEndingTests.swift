import Testing
@testable import CedricCore

/// Swift's Character view treats CRLF as one extended grapheme cluster, equal
/// to neither "\n" nor "\r". A CRLF .editorconfig must yield the same sections
/// and properties as LF and lone CR, with no carriage return left on a key
/// or a value.
@Suite struct EditorConfigLineEndingTests {
    private struct Parsed: Equatable {
        var root: Bool
        var globs: [String]
        var props: [[String: String]]
    }

    /// The positive fixture, with `<ending>` between every line, including a trailing break.
    private func sample(_ ending: String) -> String {
        "root = true\(ending)[*]\(ending)indent_style = tab\(ending)indent_size = 3\(ending)"
    }

    private func parsed(_ text: String) -> Parsed {
        let file = EditorConfig.parse(text)
        return Parsed(root: file.root, globs: file.sections.map(\.glob), props: file.sections.map(\.props))
    }

    private var expected: Parsed {
        Parsed(root: true, globs: ["*"], props: [["indent_style": "tab", "indent_size": "3"]])
    }

    /// Comments include `=` so dropping the `#` / `;` skip would record them.
    private func commented(_ ending: String) -> String {
        [
            "root = true",
            "",
            "# comment",
            "; comment",
            "[*]",
            "indent_style = tab",
            "indent_size = 3",
            "# indent_style = space",
            "; indent_size = 9",
            "",
        ].joined(separator: ending)
    }

    @Test func crlfParsesRootAndOneSection() {
        let file = EditorConfig.parse("root = true\r\n[*]\r\nindent_style = tab\r\nindent_size = 3\r\n")
        #expect(file.root)
        #expect(file.sections.count == 1)
        #expect(file.sections.first?.glob == "*")
        #expect(file.sections.first?.props["indent_style"] == "tab")
        #expect(file.sections.first?.props["indent_size"] == "3")
        let values = EditorConfig.values(for: ["note.txt"], configs: [file])
        #expect(values.indentStyle == .tab)
        #expect(values.indentSize == 3)
    }

    @Test func lfAndLoneCRMatchTheCRLFParse() {
        let crlf = parsed(sample("\r\n"))
        let lf = parsed(sample("\n"))
        let cr = parsed(sample("\r"))
        #expect(lf == expected)
        #expect(cr == expected)
        #expect(crlf == lf)
        #expect(cr == lf)
    }

    @Test func crlfSkipsCommentsAndBlankLines() {
        let file = EditorConfig.parse(commented("\r\n"))
        #expect(file.root)
        #expect(file.sections.count == 1)
        #expect(file.sections.first?.glob == "*")
        #expect(file.sections.first?.props == ["indent_style": "tab", "indent_size": "3"])
    }

    @Test func lfStillSkipsCommentsAndBlankLines() {
        let file = EditorConfig.parse(commented("\n"))
        #expect(file.root)
        #expect(file.sections.count == 1)
        #expect(file.sections.first?.glob == "*")
        #expect(file.sections.first?.props == ["indent_style": "tab", "indent_size": "3"])
        #expect(parsed(commented("\n")) == parsed(commented("\r\n")))
        #expect(parsed(commented("\r")) == parsed(commented("\n")))
    }

    @Test func valuesNeverEndWithCarriageReturn() {
        let file = EditorConfig.parse(sample("\r\n"))
        #expect(file.root)
        #expect(file.sections.count == 1)
        for section in file.sections {
            #expect(!section.glob.contains("\r"))
            #expect(!section.glob.hasSuffix("\r"))
            for (key, value) in section.props {
                #expect(!key.contains("\r"))
                #expect(!key.hasSuffix("\r"))
                #expect(!value.contains("\r"))
                #expect(!value.hasSuffix("\r"))
            }
        }
        #expect(file.sections.first?.props["indent_style"] == "tab")
        #expect(file.sections.first?.props["indent_size"] == "3")
    }

    @Test func bareKeyWithoutEqualsIsIgnored() {
        let text = "root = true\r\n[*]\r\nindent_style\r\nindent_size = 3\r\n"
        let file = EditorConfig.parse(text)
        #expect(file.root)
        #expect(file.sections.count == 1)
        #expect(file.sections.first?.glob == "*")
        #expect(file.sections.first?.props["indent_style"] == nil)
        #expect(file.sections.first?.props.count == 1)
        #expect(file.sections.first?.props["indent_size"] == "3")
    }

    @Test func bareKeyWithoutEqualsIsIgnoredOnLFAndLoneCR() {
        for ending in ["\n", "\r"] {
            let text = "root = true\(ending)[*]\(ending)indent_style\(ending)indent_size = 3\(ending)"
            let file = EditorConfig.parse(text)
            #expect(file.root)
            #expect(file.sections.count == 1)
            #expect(file.sections.first?.props["indent_style"] == nil)
            #expect(file.sections.first?.props == ["indent_size": "3"])
        }
        let crlf = "root = true\r\n[*]\r\nindent_style\r\nindent_size = 3\r\n"
        #expect(parsed(crlf) == parsed("root = true\n[*]\nindent_style\nindent_size = 3\n"))
        #expect(parsed("root = true\r[*]\rindent_style\rindent_size = 3\r") == parsed("root = true\n[*]\nindent_style\nindent_size = 3\n"))
    }
}
