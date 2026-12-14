import Foundation
import Testing
@testable import CedricCore

/// astra-317: Format › Markdown › Link must balance parentheses inside a URL.
@Suite struct Astra317LinkParenthesesTests {
    func l(_ s: String, _ clip: String? = nil) -> String? {
        let (x, sel) = caretText(s)
        return shown(x, MarkdownFormat.link(in: x, selection: sel, clipboard: clip))
    }

    /// FIX: unlinking a URL that holds parentheses must not leave a stray ")".
    @Test func astra317UnlinkKeepsTheTextWhenTheUrlHasParentheses() {
        #expect(l("see [Mar‸s](https://en.wikipedia.org/wiki/Mars_(planet)) now") == "see ‸Mars‸ now")
    }

    /// FIX: two levels of parentheses in the URL belong to the link.
    @Test func astra317UnlinkWithTwoLevelsOfParentheses() {
        #expect(l("[a‸](http://x.org/(b(c)))") == "‸a‸")
    }

    /// FIX: a caret inside the parenthesized part of the URL still unlinks it.
    @Test func astra317CaretInsideTheParenthesizedUrlAlsoUnlinks() {
        #expect(l("see [Mars](https://en.wikipedia.org/wiki/Mars_(pl‸anet)) now") == "see ‸Mars‸ now")
    }

    /// GUARD: a plain link still unlinks, including the second link on a line.
    @Test func astra317PlainLinkStillUnlinks() {
        #expect(l("see [do‸cs](https://x.org) now") == "see ‸docs‸ now")
        #expect(l("[a](u) and [b‸](v)") == "[a](u) and ‸b‸")
    }

    /// GUARD: parenthesized text after a link is not part of the link.
    @Test func astra317ParenthesizedTextAfterALinkIsNotEaten() {
        #expect(l("[a‸](u) (note)") == "‸a‸ (note)")
    }

    /// GUARD: an image whose URL holds parentheses is still not unlinked.
    @Test func astra317AnImageWithParenthesesIsStillNotUnlinked() {
        #expect(l("an ![im‸g](a_(1).png)") == "an ![im[‸]()g](a_(1).png)")
    }
}
