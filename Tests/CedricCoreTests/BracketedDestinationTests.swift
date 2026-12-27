import Foundation
import Testing
@testable import CedricCore

/// `![B](<my images/b.png>)`: `<my images/b.png>` was taken for an HTML tag, so the address kept its brackets
/// and the picture or link was broken.
@Suite struct BracketedDestinationTests {
    @Test(arguments: [
        ("![B](<my images/b.png>)", #"<img src="my images/b.png" alt="B">"#),
        ("[n](<Meeting notes.md>)", #"<a href="Meeting notes.md">n</a>"#),
        ("[n](< Meeting notes.md>)", #"<a href=" Meeting notes.md">n</a>"#),
        ("[n](<Meeting notes.md> \"Title\")", #"<a href="Meeting notes.md" title="Title">n</a>"#),
        ("[n](<b>)", #"<a href="b">n</a>"#),
    ])
    func fixANameWithASpaceIsTheAddress(_ markdown: String, _ html: String) {
        #expect(Markdown.render(markdown).contains(html), "\(Markdown.render(markdown))")
    }

    /// GUARD: HTML after a bracket stays HTML, and a script address never gets through.
    @Test func guardTagsStayTags() {
        #expect(Markdown.render("[a](<b>bold</b>)").contains("<b>bold</b>"))
        #expect(Markdown.render("text <span class=\"x\">y</span>)").contains("<span class=\"x\">y</span>"))
        #expect(!Markdown.render("[a](<javascript:alert(1) x>)").contains("href=\"javascript"))
    }
}
