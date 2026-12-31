import Foundation
import Testing
@testable import CedricCore

/// r1213-03 rework (r1303b). Every input from the independent review's probes
/// (scratch/r1303-review/probe1.txt, probe2.txt) is a row here. `evil.test` is the
/// marker host. The recorded outputs are those of b97c72c5.
///
/// - FIX rows: the review found the host surviving Network-off. Must be gone, tag well-formed.
/// - exact (GUARD): neutralised, or correctly untouched. Must stay byte for byte.
/// - prop (GUARD): neutralised, but the output text is allowed to change (a style
///   attribute that holds a backslash and a character reference is dropped whole).
/// - left (GUARD): not a url token in CSS (`url\28 `, `\75rl (`, `u/**/rl(`): left alone.
/// - string: a function that loads a bare string (`image-set("…")`). The whole context goes.
@Suite struct HTMLScrubProbeTableTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let label: String, input: String, nr: String, kl: String
        init(_ l: String, _ i: String, _ nr: String, _ kl: String) { label = l; input = i; self.nr = nr; self.kl = kl }
        var testDescription: String { label }
    }

    /// The closing text of the input when it ends in one; the scrub must not eat it.
    static func tail(_ s: String) -> String? {
        for t in ["</p>", "</style>", "</STYLE>", "</a>", "</svg>"] where s.hasSuffix(t) { return t }
        return nil
    }

    static let marker = "evil.test"

    static let fixRows: [Row] = [
        Row("@import comment [attr]", "<p style=\"\\61;@import/**/\"http://evil.test/x\";\">t</p>", "<p style=\"\\61;@import/**/\"http://evil.test/x\";\">t</p>", "<p style=\"\\61;@import/**/\"http://evil.test/x\";\">t</p>"),
        Row("@import comment [body]", "<style>p{\\61;@import/**/\"http://evil.test/x\";}</style>", "<style>p{\\61;@import/**/\"http://evil.test/x\";}</style>", "<style>p{\\61;@import/**/\"http://evil.test/x\";}</style>"),
        Row("entity letter u + escape [attr]", "<p style=\"\\61;background:&#117;rl(http://evil.test/x)\">t</p>", "<p style=\"\\61;background:&#117;rl(http://evil.test/x)\">t</p>", "<p style=\"\\61;background:&#117;rl(http://evil.test/x)\">t</p>"),
        Row("entity letter u + escape [body]", "<style>p{\\61;background:&#117;rl(http://evil.test/x)}</style>", "<style>p{\\61;background:&#117;rl(http://evil.test/x)}</style>", "<style>p{\\61;background:&#117;rl(http://evil.test/x)}</style>"),
        Row("entity u + hexesc r [attr]", "<p style=\"background:&#117;\\72 l(http://evil.test/x)\">t</p>", "<p style=\"background:&#117;\\72 l(http://evil.test/x)\">t</p>", "<p style=\"background:&#117;\\72 l(http://evil.test/x)\">t</p>"),
        Row("entity u + hexesc r [body]", "<style>p{background:&#117;\\72 l(http://evil.test/x)}</style>", "<style>p{background:&#117;\\72 l(http://evil.test/x)}</style>", "<style>p{background:&#117;\\72 l(http://evil.test/x)}</style>"),
        Row("backslash + entity hex digits [attr]", "<p style=\"background:\\&#x37;5rl(http://evil.test/x)\">t</p>", "<p style=\"background:\\&#x37;5rl(http://evil.test/x)\">t</p>", "<p style=\"background:\\&#x37;5rl(http://evil.test/x)\">t</p>"),
        Row("backslash + entity hex digits [body]", "<style>p{background:\\&#x37;5rl(http://evil.test/x)}</style>", "<style>p{background:\\&#x37;5rl(http://evil.test/x)}</style>", "<style>p{background:\\&#x37;5rl(http://evil.test/x)}</style>"),
        Row("backslash + entity digit 7 then 5 [attr]", "<p style=\"background:\\&#55;5rl(http://evil.test/x)\">t</p>", "<p style=\"background:\\&#55;5rl(http://evil.test/x)\">t</p>", "<p style=\"background:\\&#55;5rl(http://evil.test/x)\">t</p>"),
        Row("backslash + entity digit 7 then 5 [body]", "<style>p{background:\\&#55;5rl(http://evil.test/x)}</style>", "<style>p{background:\\&#55;5rl(http://evil.test/x)}</style>", "<style>p{background:\\&#55;5rl(http://evil.test/x)}</style>"),
        Row("backslash + entity letter r [attr]", "<p style=\"background:u\\&#x72;l(http://evil.test/x)\">t</p>", "<p style=\"background:u\\&#x72;l(http://evil.test/x)\">t</p>", "<p style=\"background:u\\&#x72;l(http://evil.test/x)\">t</p>"),
        Row("backslash + entity letter r [body]", "<style>p{background:u\\&#x72;l(http://evil.test/x)}</style>", "<style>p{background:u\\&#x72;l(http://evil.test/x)}</style>", "<style>p{background:u\\&#x72;l(http://evil.test/x)}</style>"),
        Row("entity lpar [attr]", "<p style=\"background:\\75rl&#40;http://evil.test/x)\">t</p>", "<p style=\"background:\\75rl&#40;http://evil.test/x)\">t</p>", "<p style=\"background:\\75rl&#40;http://evil.test/x)\">t</p>"),
        Row("entity lpar [body]", "<style>p{background:\\75rl&#40;http://evil.test/x)}</style>", "<style>p{background:\\75rl&#40;http://evil.test/x)}</style>", "<style>p{background:\\75rl&#40;http://evil.test/x)}</style>"),
        Row("entity lpar named [attr]", "<p style=\"background:\\75rl&lpar;http://evil.test/x)\">t</p>", "<p style=\"background:\\75rl&lpar;http://evil.test/x)\">t</p>", "<p style=\"background:\\75rl&lpar;http://evil.test/x)\">t</p>"),
        Row("entity lpar named [body]", "<style>p{background:\\75rl&lpar;http://evil.test/x)}</style>", "<style>p{background:\\75rl&lpar;http://evil.test/x)}</style>", "<style>p{background:\\75rl&lpar;http://evil.test/x)}</style>"),
        Row("NOBS @import comment body", "<style>@import/**/\"http://evil.test/x\";</style>", "<style>@import/**/\"http://evil.test/x\";</style>", "<style>@import/**/\"http://evil.test/x\";</style>"),
        Row("NOBS @import sp comment body", "<style>@import /**/ \"http://evil.test/x\";</style>", "<style>@import /**/ \"http://evil.test/x\";</style>", "<style>@import /**/ \"http://evil.test/x\";</style>"),
        Row("BS @import sp comment body", "<style>\\61 {}@import /**/ \"http://evil.test/x\";</style>", "<style>\\61 {}@import /**/ \"http://evil.test/x\";</style>", "<style>\\61 {}@import /**/ \"http://evil.test/x\";</style>"),
        Row("NOBS entity u attr", "<p style=\"background:&#117;rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#117;rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#117;rl(http://evil.test/x)\">t</p>"),
        Row("NOBS entity paren attr", "<p style=\"background:url&#40;http://evil.test/x)\">t</p>", "<p style=\"background:url&#40;http://evil.test/x)\">t</p>", "<p style=\"background:url&#40;http://evil.test/x)\">t</p>"),
        Row("NOBS entity http colon", "<p style=\"background:url(http&#58;//evil.test/x)\">t</p>", "<p style=\"background:url(http&#58;//evil.test/x)\">t</p>", "<p style=\"background:url(http&#58;//evil.test/x)\">t</p>"),
        Row("BS svg style body entity u", "<svg><style>p{\\61;background:&#117;rl(http://evil.test/x)}</style></svg>", "<svg><style>p{\\61;background:&#117;rl(http://evil.test/x)}</style></svg>", "<svg><style>p{\\61;background:&#117;rl(http://evil.test/x)}</style></svg>"),
        Row("BS svg style body bs+entity", "<svg><style>p{background:\\&#x37;5rl(http://evil.test/x)}</style></svg>", "<svg><style>p{background:\\&#x37;5rl(http://evil.test/x)}</style></svg>", "<svg><style>p{background:\\&#x37;5rl(http://evil.test/x)}</style></svg>"),
    ]
    static let exactRows: [Row] = [
        Row("crlf after hex [attr]", "<p style=\"background:\\75\r\nrl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("crlf after hex [body]", "<style>p{background:\\75\r\nrl(http://evil.test/x)}</style>", "<style>p{background:none}</style>", "<style>p{background:none}</style>"),
        Row("ff after hex [attr]", "<p style=\"background:\\75\u{0C}rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("ff after hex [body]", "<style>p{background:\\75\u{0C}rl(http://evil.test/x)}</style>", "<style>p{background:none}</style>", "<style>p{background:none}</style>"),
        Row("tab after hex [attr]", "<p style=\"background:\\75\trl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("tab after hex [body]", "<style>p{background:\\75\trl(http://evil.test/x)}</style>", "<style>p{background:none}</style>", "<style>p{background:none}</style>"),
        Row("upper hex [attr]", "<p style=\"background:\\55\\52\\4C(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("upper hex [body]", "<style>p{background:\\55\\52\\4C(http://evil.test/x)}</style>", "<style>p{background:none}</style>", "<style>p{background:none}</style>"),
        Row("astral esc in other pos [attr]", "<p style=\"background:\\1F600 x;b:url(http://evil.test/x)\">t</p>", "<p style=\"background:\\1F600 x;b:none\">t</p>", "<p style=\"background:\\1F600 x;b:none\">t</p>"),
        Row("astral esc in other pos [body]", "<style>p{background:\\1F600 x;b:url(http://evil.test/x)}</style>", "<style>p{background:\\1F600 x;b:none}</style>", "<style>p{background:\\1F600 x;b:none}</style>"),
        Row("NUL esc [attr]", "<p style=\"background:u\\0 rl(http://evil.test/x)\">t</p>", "<p style=\"background:unone\">t</p>", "<p style=\"background:unone\">t</p>"),
        Row("NUL esc [body]", "<style>p{background:u\\0 rl(http://evil.test/x)}</style>", "<style>p{background:unone}</style>", "<style>p{background:unone}</style>"),
        Row("NUL esc plain url after [attr]", "<p style=\"background:\\0 ;b:url(http://evil.test/x)\">t</p>", "<p style=\"background:\\0 ;b:none\">t</p>", "<p style=\"background:\\0 ;b:none\">t</p>"),
        Row("NUL esc plain url after [body]", "<style>p{background:\\0 ;b:url(http://evil.test/x)}</style>", "<style>p{background:\\0 ;b:none}</style>", "<style>p{background:\\0 ;b:none}</style>"),
        Row("trailing backslash [attr]", "<p style=\"background:url(http://evil.test/x)\\\">t</p>", "<p style=\"background:none\\\">t</p>", "<p style=\"background:none\\\">t</p>"),
        Row("trailing backslash [body]", "<style>p{background:url(http://evil.test/x)\\}</style>", "<style>p{background:none\\}</style>", "<style>p{background:none\\}</style>"),
        Row("backslash in string then url [attr]", "<p style=\"content:\"\\\"\";background:url(http://evil.test/x)\">t</p>", "<p style=\"content:\"\\\"\";background:none\">t</p>", "<p style=\"content:\"\\\"\";background:none\">t</p>"),
        Row("backslash in string then url [body]", "<style>p{content:\"\\\"\";background:url(http://evil.test/x)}</style>", "<style>p{content:\"\\\"\";background:none}</style>", "<style>p{content:\"\\\"\";background:none}</style>"),
        Row("unterminated string then url [attr]", "<p style=\"content:\"\\a;background:url(http://evil.test/x)\">t</p>", "<p style=\"content:\"\\a;background:none\">t</p>", "<p style=\"content:\"\\a;background:none\">t</p>"),
        Row("unterminated string then url [body]", "<style>p{content:\"\\a;background:url(http://evil.test/x)}</style>", "<style>p{content:\"\\a;background:none}</style>", "<style>p{content:\"\\a;background:none}</style>"),
        Row("hex escape then space then paren [attr]", "<p style=\"background:\\75 \\72 \\6c (http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("hex escape then space then paren [body]", "<style>p{background:\\75 \\72 \\6c (http://evil.test/x)}</style>", "<style>p{background:none}</style>", "<style>p{background:none}</style>"),
        Row("escape of l with newline-ish [attr]", "<p style=\"background:ur\\6c(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("escape of l with newline-ish [body]", "<style>p{background:ur\\6c(http://evil.test/x)}</style>", "<style>p{background:none}</style>", "<style>p{background:none}</style>"),
        Row("@import quote [attr]", "<p style=\"\\61;@import \"http://evil.test/x\";\">t</p>", "<p style=\"\\61;none;\">t</p>", "<p style=\"\\61;none;\">t</p>"),
        Row("@import quote [body]", "<style>p{\\61;@import \"http://evil.test/x\";}</style>", "<style>p{\\61;none;}</style>", "<style>p{\\61;none;}</style>"),
        Row("@import noSpace [attr]", "<p style=\"\\61;@import\"http://evil.test/x\";\">t</p>", "<p style=\"\\61;none;\">t</p>", "<p style=\"\\61;none;\">t</p>"),
        Row("@import noSpace [body]", "<style>p{\\61;@import\"http://evil.test/x\";}</style>", "<style>p{\\61;none;}</style>", "<style>p{\\61;none;}</style>"),
        Row("@im\\70ort [attr]", "<p style=\"@im\\70ort \"http://evil.test/x\";\">t</p>", "<p style=\"none;\">t</p>", "<p style=\"none;\">t</p>"),
        Row("@im\\70ort [body]", "<style>p{@im\\70ort \"http://evil.test/x\";}</style>", "<style>p{none;}</style>", "<style>p{none;}</style>"),
        Row("@import url esc [attr]", "<p style=\"@import \\75rl(http://evil.test/x);\">t</p>", "<p style=\"none;\">t</p>", "<p style=\"none;\">t</p>"),
        Row("@import url esc [body]", "<style>p{@import \\75rl(http://evil.test/x);}</style>", "<style>p{none;}</style>", "<style>p{none;}</style>"),
        Row("literal url nonbackslash [attr]", "<p style=\"background:url(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("literal url nonbackslash [body]", "<style>p{background:url(http://evil.test/x)}</style>", "<style>p{background:none}</style>", "<style>p{background:none}</style>"),
        Row("ref in unq attr [attr]", "<p style=\"x\">t</p>", "<p style=\"x\">t</p>", "<p style=\"x\">t</p>"),
        Row("unq attr style", "<p style=background:\\75rl(http://evil.test/x)>t</p>", "<p style=background:none>t</p>", "<p style=background:none>t</p>"),
        Row("single quote attr mixed", "<p style=\'background:u\\72l(\"http://evil.test/x\")\' title=\"a\'b\">t</p>", "<p style=\'background:none\' title=\"a\'b\">t</p>", "<p style=\'background:none\' title=\"a\'b\">t</p>"),
        Row("dq inside sq attr url", "<p style=\'background:\\75rl(\"http://evil.test/x\")\'>t</p>", "<p style=\'background:none\'>t</p>", "<p style=\'background:none\'>t</p>"),
        Row("svg style attr", "<svg><rect style=\"fill:\\75rl(http://evil.test/x)\"/></svg>", "<svg><rect style=\"fill:none\"/></svg>", "<svg><rect style=\"fill:none\"/></svg>"),
        Row("style body upper", "<STYLE>p{background:\\55RL(http://evil.test/x)}</STYLE>", "<STYLE>p{background:none}</STYLE>", "<STYLE>p{background:none}</STYLE>"),
        Row("style body uncl", "<style>p{background:\\75rl(http://evil.test/x)}", "<style>p{background:none}", "<style>p{background:none}"),
        Row("two styles", "<style>a{b:1}</style><p style=\"x:\\75rl(http://evil.test/x)\"><style>c{d:url(http://evil.test/x)}</style>", "<style>a{b:1}</style><p style=\"x:none\"><style>c{d:none}</style>", "<style>a{b:1}</style><p style=\"x:none\"><style>c{d:none}</style>"),
        Row("backslash in href only", "<a href=\"\\x\" style=\"background:url(http://evil.test/x)\">z</a>", "<a href=\"\\x\" style=\"background:none\">z</a>", "<a href=\"\\x\" style=\"background:none\">z</a>"),
        Row("url in text w/ backslash", "<p>\\ url(http://evil.test/x)</p>", "<p>\\ none</p>", "<p>\\ url(http://evil.test/x)</p>"),
        Row("title with &#92; plus token", "<p title=\"a&#92;b\" style=\"background:url(http://evil.test/x)\">t</p>", "<p title=\"a&#92;b\" style=\"background:none\">t</p>", "<p title=\"a&#92;b\" style=\"background:none\">t</p>"),
        Row("harmless &#92; stays", "<p style=\"content:\'&#92;\';color:red\">t</p>", "<p style=\"content:\'&#92;\';color:red\">t</p>", "<p style=\"content:\'&#92;\';color:red\">t</p>"),
        Row("importquote url(inside)", "<style>\\61 {}@import \"a url(\" ; p{background:\\75rl(http://evil.test/x)}</style>", "<style>\\61 {}none ; p{background:none}</style>", "<style>\\61 {}none ; p{background:none}</style>"),
    ]
    static let propRows: [Row] = [
        Row("&#92; [attr]", "<p style=\"background:&#92;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("&#x5c; [attr]", "<p style=\"background:&#x5c;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("&#X5C; [attr]", "<p style=\"background:&#X5C;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("&#0000092; [attr]", "<p style=\"background:&#0000092;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("&bsol; [attr]", "<p style=\"background:&bsol;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("long zeros [attr]", "<p style=\"background:&#00000000000000092;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("long zeros hex [attr]", "<p style=\"background:&#x0000000000005c;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:none\">t</p>", "<p style=\"background:none\">t</p>"),
        Row("BS svg style body entity bsol", "<svg><style>p{background:&#92;75rl(http://evil.test/x)}</style></svg>", "<svg><style>p{background:none}</style></svg>", "<svg><style>p{background:none}</style></svg>"),
        Row("href &#92; plus escaped token", "<a href=\"http://ok/&#92;p\" style=\"background:\\75rl(http://evil.test/x)\">t</a>", "<a style=\"background:none\">t</a>", "<a href=\"http://ok/\\p\" style=\"background:none\">t</a>"),
        Row("astral before + entity collapse", "<p title=\"😀&#92;&#92;&#92;\" style=\"background:\\75rl(http://evil.test/x);x:&#92;1\">😀t</p><p style=\"b:url(http://evil.test/x)\">", "<p title=\"😀\\\\\\\" style=\"background:none;x:\\1\">😀t</p><p style=\"b:none\">", "<p title=\"😀\\\\\\\" style=\"background:none;x:\\1\">😀t</p><p style=\"b:none\">"),
        Row("non-ascii + collapse two tags", "<p style=\"&#92;&#92;😀&#92;75rl(http://evil.test/x)\">é</p><p style=\"&bsol;u&#x5c;72 l(http://evil.test/x)\">x</p>", "<p style=\"\\\\😀none\">é</p><p style=\"none\">x</p>", "<p style=\"\\\\😀none\">é</p><p style=\"none\">x</p>"),
    ]
    static let leftRows: [Row] = [
        Row("url\\28 (not fn) [attr]", "<p style=\"background:url\\28 http://evil.test/x)\">t</p>", "<p style=\"background:url\\28 http://evil.test/x)\">t</p>", "<p style=\"background:url\\28 http://evil.test/x)\">t</p>"),
        Row("url\\28 (not fn) [body]", "<style>p{background:url\\28 http://evil.test/x)}</style>", "<style>p{background:url\\28 http://evil.test/x)}</style>", "<style>p{background:url\\28 http://evil.test/x)}</style>"),
        Row("7 hex digits [attr]", "<p style=\"background:\\0000075rl(http://evil.test/x)\">t</p>", "<p style=\"background:\\0000075rl(http://evil.test/x)\">t</p>", "<p style=\"background:\\0000075rl(http://evil.test/x)\">t</p>"),
        Row("7 hex digits [body]", "<style>p{background:\\0000075rl(http://evil.test/x)}</style>", "<style>p{background:\\0000075rl(http://evil.test/x)}</style>", "<style>p{background:\\0000075rl(http://evil.test/x)}</style>"),
        Row("URL space (not fn) [attr]", "<p style=\"background:\\75rl (http://evil.test/x)\">t</p>", "<p style=\"background:\\75rl (http://evil.test/x)\">t</p>", "<p style=\"background:\\75rl (http://evil.test/x)\">t</p>"),
        Row("URL space (not fn) [body]", "<style>p{background:\\75rl (http://evil.test/x)}</style>", "<style>p{background:\\75rl (http://evil.test/x)}</style>", "<style>p{background:\\75rl (http://evil.test/x)}</style>"),
        Row("comment between [attr]", "<p style=\"\\61;background:u/**/rl(http://evil.test/x)\">t</p>", "<p style=\"\\61;background:u/**/rl(http://evil.test/x)\">t</p>", "<p style=\"\\61;background:u/**/rl(http://evil.test/x)\">t</p>"),
        Row("comment between [body]", "<style>p{\\61;background:u/**/rl(http://evil.test/x)}</style>", "<style>p{\\61;background:u/**/rl(http://evil.test/x)}</style>", "<style>p{\\61;background:u/**/rl(http://evil.test/x)}</style>"),
        Row("&#92 nosemi [attr]", "<p style=\"background:&#92 75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#92 75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#92 75rl(http://evil.test/x)\">t</p>"),
        Row("&#92 then u [attr]", "<p style=\"background:u&#92 72l(http://evil.test/x)\">t</p>", "<p style=\"background:u&#92 72l(http://evil.test/x)\">t</p>", "<p style=\"background:u&#92 72l(http://evil.test/x)\">t</p>"),
        Row("&#92nosemi+ digits [attr]", "<p style=\"background:&#9275rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#9275rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#9275rl(http://evil.test/x)\">t</p>"),
        Row("&#x5c75 [attr]", "<p style=\"background:&#x5c75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#x5c75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#x5c75rl(http://evil.test/x)\">t</p>"),
        Row("split &#9 2; [attr]", "<p style=\"background:&#9 2;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#9 2;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&#9 2;75rl(http://evil.test/x)\">t</p>"),
        Row("&bsol no semi [attr]", "<p style=\"background:&bsol75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&bsol75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&bsol75rl(http://evil.test/x)\">t</p>"),
        Row("double encode &amp;#92; [attr]", "<p style=\"background:&amp;#92;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&amp;#92;75rl(http://evil.test/x)\">t</p>", "<p style=\"background:&amp;#92;75rl(http://evil.test/x)\">t</p>"),
    ]
    static let stringRows: [Row] = [
        Row("image-set str [attr]", "<p style=\"\\61;background:image-set(\"http://evil.test/x\" 1x)\">t</p>", "<p style=\"\\61;background:image-set(\"http://evil.test/x\" 1x)\">t</p>", "<p style=\"\\61;background:image-set(\"http://evil.test/x\" 1x)\">t</p>"),
        Row("image-set str [body]", "<style>p{\\61;background:image-set(\"http://evil.test/x\" 1x)}</style>", "<style>p{\\61;background:image-set(\"http://evil.test/x\" 1x)}</style>", "<style>p{\\61;background:image-set(\"http://evil.test/x\" 1x)}</style>"),
        Row("-webkit-image-set str [attr]", "<p style=\"\\61;background:-webkit-image-set(\"http://evil.test/x\" 1x)\">t</p>", "<p style=\"\\61;background:-webkit-image-set(\"http://evil.test/x\" 1x)\">t</p>", "<p style=\"\\61;background:-webkit-image-set(\"http://evil.test/x\" 1x)\">t</p>"),
        Row("-webkit-image-set str [body]", "<style>p{\\61;background:-webkit-image-set(\"http://evil.test/x\" 1x)}</style>", "<style>p{\\61;background:-webkit-image-set(\"http://evil.test/x\" 1x)}</style>", "<style>p{\\61;background:-webkit-image-set(\"http://evil.test/x\" 1x)}</style>"),
        Row("image() str [attr]", "<p style=\"\\61;background:image(\"http://evil.test/x\")\">t</p>", "<p style=\"\\61;background:image(\"http://evil.test/x\")\">t</p>", "<p style=\"\\61;background:image(\"http://evil.test/x\")\">t</p>"),
        Row("image() str [body]", "<style>p{\\61;background:image(\"http://evil.test/x\")}</style>", "<style>p{\\61;background:image(\"http://evil.test/x\")}</style>", "<style>p{\\61;background:image(\"http://evil.test/x\")}</style>"),
        Row("src() [attr]", "<p style=\"\\61;content:src(\"http://evil.test/x\")\">t</p>", "<p style=\"\\61;content:src(\"http://evil.test/x\")\">t</p>", "<p style=\"\\61;content:src(\"http://evil.test/x\")\">t</p>"),
        Row("src() [body]", "<style>p{\\61;content:src(\"http://evil.test/x\")}</style>", "<style>p{\\61;content:src(\"http://evil.test/x\")}</style>", "<style>p{\\61;content:src(\"http://evil.test/x\")}</style>"),
        Row("cross-fade [attr]", "<p style=\"\\61;background:cross-fade(\"http://evil.test/x\", red)\">t</p>", "<p style=\"\\61;background:cross-fade(\"http://evil.test/x\", red)\">t</p>", "<p style=\"\\61;background:cross-fade(\"http://evil.test/x\", red)\">t</p>"),
        Row("cross-fade [body]", "<style>p{\\61;background:cross-fade(\"http://evil.test/x\", red)}</style>", "<style>p{\\61;background:cross-fade(\"http://evil.test/x\", red)}</style>", "<style>p{\\61;background:cross-fade(\"http://evil.test/x\", red)}</style>"),
        Row("NOBS image-set", "<p style=\"background:image-set(\'http://evil.test/x\' 1x)\">t</p>", "<p style=\"background:image-set(\'http://evil.test/x\' 1x)\">t</p>", "<p style=\"background:image-set(\'http://evil.test/x\' 1x)\">t</p>"),
    ]
    static let wrongRows: [Row] = [
        Row("unterminated url in attr eats tag", "<p style=\"a:\\72;background:url(x\"><b>hi</b><i title=\"z\">q</i>", "<p style=\"a:\\72;background:none<b>hi</b><i title=\"z\">q</i>", "<p style=\"a:\\72;background:none<b>hi</b><i title=\"z\">q</i>"),
        Row("attr unterminated url then ev", "<p style=\"a:\\72;b:url(\"><img src=x>t", "<p style=\"a:\\72;b:none<img src=x>t", "<p style=\"a:\\72;b:none<img src=x>t"),
        Row("BS style uncl url no eat close", "<style>p{background:u\\72l(http://evil.test/x}</style><p>after</p>", "<style>p{background:none</style><p>after</p>", "<style>p{background:none</style><p>after</p>"),
        Row("BS attr url( unterminated w/ later quote", "<p style=\"b:\\75rl(\" title=\"x\">hi</p><img src=\"y\">", "<p style=\"b:nonehi</p><img src=\"y\">", "<p style=\"b:nonehi</p><img src=\"y\">"),
    ]

    private static func both(_ html: String) -> [(String, String)] {
        [("noScriptNoRemote", HTMLScrub.noScriptNoRemote(html)), ("noScriptNoRemoteKeepingLinks", HTMLScrub.noScriptNoRemoteKeepingLinks(html))]
    }

    @Test(arguments: HTMLScrubProbeTableTests.fixRows)
    func probeFIX(row: Row) {
        for (name, out) in Self.both(row.input) {
            #expect(!out.contains(Self.marker), "\(name): \(out.debugDescription)")
            if let t = Self.tail(row.input) { #expect(out.hasSuffix(t), "\(name) ate the closing text: \(out.debugDescription)") }
        }
    }

    @Test(arguments: HTMLScrubProbeTableTests.exactRows)
    func probeGUARDExact(row: Row) {
        #expect(HTMLScrub.noScriptNoRemote(row.input) == row.nr)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(row.input) == row.kl)
    }

    @Test(arguments: HTMLScrubProbeTableTests.propRows)
    func probeGUARDProp(row: Row) {
        for (name, out) in Self.both(row.input) {
            #expect(!out.contains(Self.marker), "\(name): \(out.debugDescription)")
            if let t = Self.tail(row.input) { #expect(out.hasSuffix(t), "\(name): \(out.debugDescription)") }
        }
    }

    @Test(arguments: HTMLScrubProbeTableTests.leftRows)
    func probeLeftAlone_GUARD(row: Row) {
        #expect(row.input == row.nr && row.input == row.kl, "the review recorded these as untouched")
        #expect(HTMLScrub.noScriptNoRemote(row.input) == row.input)
        #expect(HTMLScrub.noScriptNoRemoteKeepingLinks(row.input) == row.input)
    }

    @Test(arguments: HTMLScrubProbeTableTests.stringRows)
    func bareStringFunctionsGo_FIX(row: Row) {
        for (name, out) in Self.both(row.input) {
            #expect(!out.contains("style=") && !out.contains("{"), "\(name): \(out.debugDescription)")
            if row.input.hasPrefix("<style>") { #expect(out == "<style></style>", "\(name): \(out.debugDescription)") }
            if let t = Self.tail(row.input) { #expect(out.hasSuffix(t), "\(name): \(out.debugDescription)") }
        }
    }

    /// Finding 4 rows from the probes: no host, no url-like token, and the quotes still pair up.
    @Test(arguments: HTMLScrubProbeTableTests.wrongRows)
    func probeWrongText_FIX(row: Row) {
        for (name, out) in Self.both(row.input) {
            #expect(!out.contains(Self.marker), "\(name): \(out.debugDescription)")
            #expect(!out.lowercased().contains("url("), "\(name): \(out.debugDescription)")
            #expect(out.filter { $0 == "\"" }.count == row.input.filter { $0 == "\"" }.count, "\(name) lost a quote: \(out.debugDescription)")
            #expect(out.contains(">"), "\(name): \(out.debugDescription)")
        }
    }

    // MARK: Hand cases (exact outputs)

    // FIX (1, 5): backslash + entity-encoded digit in a style attribute: the whole style attribute is
    // dropped, not rewritten. The title keeps its `&#92;` as written.
    @Test func backslashAndReferenceDropsTheStyleAttribute_FIX() {
        let html = #"<p title="a&#92;b" style="background:\&#x37;5rl(http://evil.test/x)" id="k">hi</p>"#
        let want = #"<p title="a&#92;b"  id="k">hi</p>"#
        for (name, out) in Self.both(html) { #expect(out == want, "\(name): \(out)") }
    }

    // FIX (1, 5): the same in a <style> body: the body is emptied, the element stays.
    @Test func backslashAndReferenceEmptiesTheStyleBody_FIX() {
        let html = #"<style>p{background:\&#x37;5rl(http://evil.test/x)}</style><p>x</p>"#
        for (name, out) in Self.both(html) { #expect(out == "<style></style><p>x</p>", "\(name): \(out)") }
    }

    // FIX (5): rewriting one context must not touch an unrelated `&#92;` elsewhere in the tag.
    @Test func unrelatedBackslashReferenceStaysWritten_FIX() {
        let html = #"<a href="http://ok/&#92;p" title="x&#92;y" style="background:\75rl(http://evil.test/x)">t</a>"#
        let kl = HTMLScrub.noScriptNoRemoteKeepingLinks(html)
        #expect(kl == #"<a href="http://ok/&#92;p" title="x&#92;y" style="background:none">t</a>"#, "\(kl)")
        let nr = HTMLScrub.noScriptNoRemote(html)
        #expect(nr == #"<a title="x&#92;y" style="background:none">t</a>"#, "\(nr)")
    }

    // FIX (1): every shape in one document, several contexts, the last one unterminated at the very end
    // of the input (no closing quote, no `>`, no trailing newline).
    @Test func severalDroppedContextsInOneDocument_FIX() {
        let html = #"<p style="a:\&#x37;5rl(http://evil.test/x)">1</p><style>b{c:u\&#x72;l(http://evil.test/x)}</style><p style="d:&#117;\72 l(http://evil.test/x)">2</p><i style="e:\61;&#117;rl(http://evil.test/x)"#
        let want = #"<p >1</p><style></style><p >2</p><i "#
        for (name, out) in Self.both(html) { #expect(out == want, "\(name): \(out.debugDescription)") }
    }

    // FIX (1): a style body that never closes, with the token at the very end and no trailing newline.
    @Test func unclosedStyleBodyWithReferenceAtEnd_FIX() {
        let html = #"<p>a</p><style>\61;p{background:&#117;rl(http://evil.test/x)}"#
        for (name, out) in Self.both(html) { #expect(out == "<p>a</p><style>", "\(name): \(out.debugDescription)") }
    }

    // FIX (1): the fail-closed rule: backslash AND a character reference that is not a
    // backslash. A harmless-looking `&amp;` with a local url( loses the whole style.
    @Test func backslashPlusAmpDropsEvenALocalURL_FIX() {
        let html = #"<p style="content:'a&amp;b';background:\75rl(img/a.png)">x</p>"#
        for (name, out) in Self.both(html) { #expect(out == "<p >x</p>", "\(name): \(out)") }
    }

    // GUARD: no backslash: a reference next to a local or data: url( is left alone.
    @Test func referenceWithoutBackslashAndNoTokenStays_GUARD() {
        let html = #"<p style="background:url(data:image/png;base64,AAAA&amp;);content:'&quot;'">x</p>"#
        for (name, out) in Self.both(html) { #expect(out == html, "\(name): \(out)") }
    }

    // GUARD: a lone `&#92;` (the only reference) with no token stays; so does `&#92;` in the title.
    @Test func onlyBackslashReferenceWithoutTokenStays_GUARD() {
        let html = #"<p title="a&#92;b" style="content:'&#92;';color:red">t</p>"#
        for (name, out) in Self.both(html) { #expect(out == html, "\(name): \(out)") }
    }

    // FIX (2): `@import` then a comment then the string, with and without spaces, in a body and in an attribute.
    @Test func importStringAfterCommentIsNeutralized_FIX() {
        for css in [#"@import/**/"http://evil.test/x";"#, #"@import /**/ "http://evil.test/x";"#, #"@import/**//**/'http://evil.test/x';"#,
                    #"@import /* a */ /* b */ "http://evil.test/x";"#, #"@import/**/"x.css";"#] {
            for (name, out) in Self.both("<style>\(css)</style>") { #expect(out == "<style>none;</style>", "\(name): \(out)") }
        }
        for (name, out) in Self.both(#"<p style="@import/**/'http://evil.test/x';color:red">t</p>"#) {
            #expect(out == #"<p style="none;color:red">t</p>"#, "\(name): \(out)")
        }
    }

    // FIX (2): a comment that never closes: the rest is inside it for a browser. Fail closed: the
    // `@import` through the end of the context goes; the closing tag stays.
    @Test func importThenUnterminatedCommentFailsClosed_FIX() {
        for (name, out) in Self.both(#"<style>@import /* "http://evil.test/x";</style><p>k</p>"#) {
            #expect(out == "<style>none</style><p>k</p>", "\(name): \(out)")
        }
    }

    // GUARD (2): an `@import` string with no comment and no backslash, a comment with no `@import`,
    // and a local url( with a comment elsewhere stay byte for byte.
    @Test func plainImportAndPlainCommentsStay_GUARD() {
        for html in ["<style>@import \"local.css\"; p{background:url(img/a.png)} /* c */</style>", "<style>/* @import */ p{color:red}</style>"] {
            for (name, out) in Self.both(html) { #expect(out == html, "\(name): \(out)") }
        }
    }

    // FIX (4): an unterminated url( or string stops at the attribute's closing quote.
    @Test func unterminatedURLStopsAtTheAttributeQuote_FIX() {
        let cases: [(String, String)] = [
            (#"<p style="b:\75rl(" title="x">hi</p><img src="y">"#, #"<p style="b:none" title="x">hi</p><img src="y">"#),
            (#"<p style="a:\72;b:url("><img src=x>t"#, #"<p style="a:\72;b:none"><img src=x>t"#),
            (#"<p style="a:\72;background:url(x"><b>hi</b><i title="z">q</i>"#, #"<p style="a:\72;background:none"><b>hi</b><i title="z">q</i>"#),
            (#"<p style='a:\72;b:u\72l("x' title='y'>t</p>"#, #"<p style='a:\72;b:none' title='y'>t</p>"#),
            (#"<p style="a:\72;@import 'x" title="z">t</p>"#, #"<p style="a:\72;none" title="z">t</p>"#),
        ]
        for (html, want) in cases { for (name, out) in Self.both(html) { #expect(out == want, "\(name): \(out)") } }
    }

    // GUARD: in a body the same token runs to the end of the body, and `</style>` stays.
    @Test func unterminatedURLInABodyStopsAtTheBodyEnd_GUARD() {
        for (name, out) in Self.both(#"<style>p{background:u\72l(http://evil.test/x}</style><p>after</p>"#) {
            #expect(out == "<style>p{background:none</style><p>after</p>", "\(name): \(out)")
        }
    }

    // GUARD: Network on is `HTMLScrub.noScript`; it does not touch any of these inputs.
    @Test func networkOnLeavesTheProbeInputsAlone_GUARD() {
        for row in Self.fixRows + Self.propRows + Self.wrongRows {
            #expect(HTMLScrub.noScript(row.input) == row.input, "\(row.label)")
        }
    }

    // MARK: Fuzz (differential against an independent decoder)

    static func unescapeCSS(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        func hex(_ c: Unicode.Scalar) -> Bool { c.properties.isASCIIHexDigit }
        while i < u.count {
            if u[i] != "\\" { out.append(u[i]); i += 1; continue }
            i += 1
            guard i < u.count else { break }
            if hex(u[i]) {
                var v: UInt32 = 0, n = 0
                while i < u.count, n < 6, hex(u[i]) { v = v * 16 + UInt32(String(u[i]), radix: 16)!; i += 1; n += 1 }
                if i < u.count, u[i] == "\r", i + 1 < u.count, u[i + 1] == "\n" { i += 2 }
                else if i < u.count, [" ", "\t", "\n", "\r", "\u{0C}"].contains(u[i]) { i += 1 }
                out.append(Unicode.Scalar(v) ?? "\u{FFFD}")
            } else if u[i] == "\n" { i += 1 } else { out.append(u[i]); i += 1 }
        }
        return String(out)
    }

    nonisolated(unsafe) static let remoteToken = try! NSRegularExpression(
        pattern: #"url\(\s*["']?\s*(https?:|ftp:|//)[^)]*\)|@import\s*(/\*.*?\*/\s*)*["']\s*(https?:|ftp:|//)"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// Whether, once character references and CSS escapes are decoded, the text still holds a remote url(...) or @import string.
    /// A literal `url(http://x` with no `)` after it is not counted: `removeRemoteCSS` needs a `)` after the
    /// scheme anywhere later in the text (its `lastParen` guard, already in the base 233e401b), an older gap.
    static func remoteSurvives(inCSS css: String) -> Bool {
        let t = unescapeCSS(HTMLScrub.decodeCharacterReferences(css))
        return remoteToken.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) != nil
    }

    /// Whether a style context of `html` still opens a remote url( or @import string, closed or not. A browser closes
    /// an unfinished one at the end of the context and loads it, so the last check drops such a context, which the
    /// plain patterns (they need the closing sign) leave.
    static func opensRemote(_ html: String) -> Bool {
        styleContexts(of: html).contains {
            let t = unescapeCSS(HTMLScrub.decodeCharacterReferences($0))
            return HTMLScrub.remoteCSSStarts.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) != nil
        }
    }

    /// Every style context of `html` as `noScriptNoRemote` reads it: the first style attribute of each
    /// start tag, and each style element's body.
    static func styleContexts(of html: String) -> [String] {
        let ns = html as NSString
        var out: [String] = []
        for (range, name) in HTMLScrub.startTags(in: html, includingStyleBodies: true) {
            let chunk = ns.substring(with: range)
            let u = Array(chunk.utf16)
            var j = 2
            while j < u.count, !HTMLScrub.isHTMLSpace(u[j]), u[j] != 0x2F, u[j] != 0x3E { j += 1 }
            let (end, value) = HTMLScrub.startTag(u, attributesFrom: j, named: "style")
            if let value { out.append(value) }
            if name == "style" { out.append(String(decoding: u[end...], as: UTF16.self)) }
        }
        return out
    }

    @Test func independentDecoderAgreesWithTheProbeRows() {
        for row in Self.fixRows + Self.propRows {
            for (name, out) in Self.both(row.input) {
                for css in Self.styleContexts(of: out) { #expect(!Self.remoteSurvives(inCSS: css), "\(name) \(row.label): \(css)") }
            }
        }
    }

    /// `url(http://evil.test/x)` with each of `u`, `r`, `l`, `(` written one of many ways, in a double-quoted
    /// attribute, a single-quoted attribute, a style body and an SVG style body, behind optional junk.
    @Test func encodedURLTokensNeverSurvive_FUZZ() {
        typealias Rng = HTMLScrubDifferentialTests.Rng
        func piece(_ c: Character, _ r: inout Rng) -> String {
            let v = c.asciiValue!
            let hex = String(v, radix: 16, uppercase: r.chance(50))
            let h = Array(hex)
            switch r.next() % 9 {
            case 0, 1: return r.chance(50) ? String(c) : String(c).uppercased()
            case 2: return "\\" + hex + " "
            case 3: return "\\" + String(repeating: "0", count: 6 - h.count) + hex
            case 4: return "&#\(v);"
            case 5: return "&#x\(hex);"
            case 6: return "\\&#x\(h[0]);" + String(h[1])
            case 7: return "&#92;" + hex + " "
            default: return "&bsol;" + String(h[0]) + String(h[1]) + " "
            }
        }
        func paren(_ r: inout Rng) -> String { r.pick(["(", "(", "&#40;", "&lpar;", "&#x28;"]) }
        var failures: [String] = []
        for seed in 0..<2000 {
            var r = Rng(seed: seed &+ 77_000)
            let tok = piece("u", &r) + piece("r", &r) + piece("l", &r) + paren(&r)
            let host = r.pick(["http://evil.test/x", "//evil.test/x", "https://evil.test/x"])
            let arg = r.pick(["\(host)", "'\(host)'", "\"\(host)\"", " \(host) "])
            let junk = r.pick(["", "a:b;", "\\61;", "c:\"\\\"\";", "/* k */", "&amp;", "&#92;"])
            let imp = r.chance(25)
            var css = junk + (imp ? "@import" + r.pick([" ", "/**/", " /**/ "]) + "'\(host)'" : "d:" + tok + arg + ")")
            let html: String
            switch r.next() % 5 {
            case 0: css = css.replacingOccurrences(of: "\"", with: "&quot;"); html = "<p style=\"\(css)\" title=\"t\">x</p>"
            case 1: css = css.replacingOccurrences(of: "'", with: "&#39;"); html = "<p style='\(css)' title=\"t\">x</p>"
            case 2: html = "<style>\(css)</style><p>x</p>"
            case 3: html = "<svg><style>\(css)</style></svg>"
            default: html = "<p>a</p><style>\(css)"
            }
            for (name, out) in Self.both(html) {
                for ctx in Self.styleContexts(of: out) where Self.remoteSurvives(inCSS: ctx) {
                    failures.append("seed \(seed) \(name): \(html.debugDescription) -> \(out.debugDescription)")
                }
                if out.contains(Self.marker) { failures.append("seed \(seed) \(name) kept the host: \(html.debugDescription) -> \(out.debugDescription)") }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(5))")
    }
}
