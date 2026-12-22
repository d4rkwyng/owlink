import Foundation
import Testing
@testable import CedricCore

/// astra-34: `[Manual](<https://example.org/manual>)` rendered a broken link,
/// because the `<https://…>` destination was turned into an autolink first.
@Suite struct Astra34AngleDestinationTests {
    @Test func angleBracketDestinationsStayLinks() {
        #expect(Markdown.render("[Manual](<https://example.org/manual>)")
            == "<p data-line=\"0\"><a href=\"https://example.org/manual\">Manual</a></p>\n")
        #expect(Markdown.render("[m](<mailto:a@example.org>)")
            == "<p data-line=\"0\"><a href=\"mailto:a@example.org\">m</a></p>\n")
        #expect(Markdown.render("[m]( <https://example.org/x> \"t\")")
            == "<p data-line=\"0\"><a href=\"https://example.org/x\" title=\"t\">m</a></p>\n")
        #expect(Markdown.render("![a](<https://example.org/i.png>)")
            == "<p data-line=\"0\"><img src=\"https://example.org/i.png\" alt=\"a\"></p>\n")
        let list = Markdown.render("- [l](<https://example.org/l>)")
        #expect(list.contains("<a href=\"https://example.org/l\">l</a>"), "\(list)")
        let quote = Markdown.render("> [q](<https://example.org/q>)")
        #expect(quote.contains("<a href=\"https://example.org/q\">q</a>"), "\(quote)")
    }

    @Test func realAutolinksStillLink() {
        #expect(Markdown.render("see <https://example.org/auto>").contains("<a href=\"https://example.org/auto\">https://example.org/auto</a>"))
        // An escaped `](` is no link, so the autolink after it stays one.
        let escaped = Markdown.render("[m]\\(<https://example.org/z>)")
        #expect(escaped.contains("<a href=\"https://example.org/z\">https://example.org/z</a>"), "\(escaped)")
        #expect(Markdown.render("[m][id]\n\n[id]: <https://example.org/manual>").contains("<a href=\"https://example.org/manual\">m</a>"))
    }
}

/// richcopy-href-01: Copy as Rich Text dropped the href of a raw-HTML link
/// whose query had `&name` matching an entity name without a semicolon.
@Suite struct RichCopyHrefEntityTests {
    func out(_ html: String) -> String { RichCopyHTML.sanitize(html) }

    @Test func queryParametersNamedLikeEntitiesKeepTheHref() {
        #expect(out(#"<p><a href="https://example.org/?q=1&tab=2">open</a></p>"#)
            .contains(#"<a href="https://example.org/?q=1&amp;tab=2">open</a>"#))
        #expect(out(#"<p><a href='https://example.org/?q=1&newline=2'>open</a></p>"#)
            .contains(#"<a href="https://example.org/?q=1&amp;newline=2">open</a>"#))
        #expect(out(#"<p><a href=https://example.org/?a=1&sol=x>open</a></p>"#)
            .contains(#"<a href="https://example.org/?a=1&amp;sol=x">open</a>"#))
        let raw = RichCopyHTML.make(markdown: #"<a href="https://example.org/?q=1&tab=2">open</a>"#, vault: nil)
        #expect(raw.contains(#"href="https://example.org/?q=1&amp;tab=2""#), "\(raw)")
    }

    @Test func encodedSchemesAreStillRefused() {
        #expect(out(#"<a href="java&Tab;script:alert(1)">open</a>"#).contains("<a>open</a>"))
        #expect(out(#"<a href="java&NewLine;script:alert(1)">open</a>"#).contains("<a>open</a>"))
        #expect(out(#"<a href="&#106;avascript:alert(1)">open</a>"#).contains("<a>open</a>"))
        #expect(out(#"<a href="javascript&colon;alert(1)">open</a>"#).contains("<a>open</a>"))
        // A named reference without `;` not followed by a letter, digit or `=`
        // is still decoded, as a browser does.
        #expect(out(#"<a href="java&Tab script:alert(1)">open</a>"#).contains("<a>open</a>"))
    }
}
