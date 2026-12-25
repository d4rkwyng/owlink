import Foundation
import Testing
@testable import CedricCore

/// A remote URL that isn't written plainly (character references, a tab in the scheme, a later srcset candidate) is
/// removed like a plain one.
@Suite struct HTMLScrubRemoteReferenceTests {
    private let hidden = [
        #"<img src="&#104;ttp://t.example/a.png">"#,
        #"<img src='&#x68;ttps&colon;//t.example/a.png'>"#,
        #"<img src=&#104;ttp://t.example/a.png>"#,
        "<img src=\"ht\ttp://t.example/a.png\">",
        #"<img src="ht&Tab;tp://t.example/a.png">"#,
        #"<img src="&sol;/t.example/a.png">"#,
        "<img src=\"\u{1}http://t.example/a.png\">",
        #"<img src="\\/t.example/a.png">"#,
        #"<img srcset="a.png 1x, http://t.example/a.png 2x">"#,
        #"<img srcset="a.png 1x,//t.example/a.png 2x">"#,
        #"<img srcset="a.png, &#104;ttps://t.example/a.png 2x">"#,
        #"<img srcset="data:image/png;base64,AA== 1x, http://t.example/a.png 2x">"#,
        #"<svg><image href="&#104;ttp://t.example/a.png"/></svg>"#,
        #"<svg><image xlink:href="&#104;ttp://t.example/a.png"/></svg>"#,
        #"<video poster="&#104;ttp://t.example/a.png"></video>"#,
        #"<table background="&#104;ttp://t.example/a.png"><tr><td>x</td></tr></table>"#,
    ]

    @Test func aHiddenRemoteReferenceIsRemoved() {
        for html in hidden {
            for out in [HTMLScrub.noScriptNoRemote(html), HTMLScrub.noScriptNoRemoteKeepingLinks(html)] {
                #expect(!out.contains("t.example"), "\(html) -> \(out)")
            }
        }
    }

    /// GUARD: copied rich text has rules of its own.
    @Test func copiedRichTextHasNoneEither() {
        for html in hidden { #expect(!RichCopyHTML.sanitize(html).contains("t.example"), "\(html)") }
    }

    @Test func localAndInlineReferencesStay() {
        for html in [
            #"<img src="a&amp;b.png" alt="http://t.example">"#,
            #"<img src="data:image/png;base64,//AA==">"#,
            #"<img srcset="data:image/png;base64,//AA== 1x, b.png 2x">"#,
            #"<img srcset="a.png 1x, sub/b,c.png 2x" src="/abs.png">"#,
            #"<p>http://t.example &#104;ttp://t.example</p>"#,
            #"<p title="http://t.example">🦉</p>"#,
        ] {
            #expect(HTMLScrub.noScriptNoRemote(html) == html)
            #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(html) == html)
        }
    }

    /// A link loads nothing by itself: the preview keeps it, however it is written. Copied text doesn't.
    @Test func thePreviewKeepsLinks() {
        let link = #"<a href="&#104;ttp://t.example/">x</a>"#
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(link) == link)
        #expect(!HTMLScrub.noScriptNoRemote(link).contains("t.example"))
        // Not where a browser may see another element there.
        #expect(!HTMLScrub.noScriptNoRemoteKeepingLinks(#"<a title="<img " href="&#104;ttp://t.example/">x</a>"#).contains("t.example"))
    }
}
