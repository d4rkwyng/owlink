import Foundation
import Testing
@testable import CedricCore

/// scrub-callers-01: Copy as Rich Text must not depend on HTMLScrub. The 296 probe inputs
/// (Tests/Fixtures/richcopy, the r1303 review-2 probes) went through the scrub and the system
/// importer still fetched 60-63 of them; here they go through RichCopyHTML and the output may hold
/// nothing but the allowlist.
@Suite struct RichCopyHTMLTests {
    static func fixture(_ name: String) throws -> [String] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/richcopy/\(name)")
        return try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
    }

    static let tagPattern = try! NSRegularExpression(pattern: "<[^>]*>")
    static let plainTags: Set<String> = ["p", "br", "h1", "h2", "h3", "h4", "h5", "h6", "em", "strong", "b", "i", "u", "s", "code",
                                         "pre", "blockquote", "ul", "ol", "li", "table", "thead", "tbody", "tr", "th", "td", "hr"]

    /// Every tag in `html`, whole. Text escapes `<`, so each `<` starts one.
    static func tags(_ html: String) -> [String] {
        tagPattern.matches(in: html, range: NSRange(html.startIndex..., in: html)).map { String(html[Range($0.range, in: html)!]) }
    }

    /// The page wrapper, then only allowlisted tags with no attributes, `<a href="http(s)/mailto">`, `<font color="#rrggbb">`
    /// and `<img src="data:image|file:///">`.
    static func structureProblems(_ html: String) -> [String] {
        var bad: [String] = []
        let wrapper = ["<!DOCTYPE html>", "<html>", "<head>", "<meta charset=\"utf-8\">", "</head>", "<body>", "</body>", "</html>"]
        for t in tags(html) {
            if wrapper.contains(t) { continue }
            let name = t.dropFirst().dropLast().drop(while: { $0 == "/" })
            if plainTags.contains(String(name)) { continue }
            if t.wholeMatch(of: #/<font color="#[0-9a-f]{6}">/#) != nil || t == "</font>" { continue }
            if t.wholeMatch(of: #/<a href="(https?://|mailto:)[^"<> ]*">/#.ignoresCase()) != nil || t == "</a>" || t == "<a>" { continue }
            if t.wholeMatch(of: #/<img src="(data:image\/[a-z0-9]+;base64,[A-Za-z0-9+\/=]*|file:\/\/\/[^"<> ]*)">/#.ignoresCase()) != nil { continue }
            bad.append(t)
        }
        return bad
    }

    @Test func probeInputsLeaveOnlyAllowlistedMarkup() throws {
        let cases = try Self.fixture("cases.json") + Self.fixture("cases2.json")
        #expect(cases.count == 296)
        var failures: [String] = []
        for input in cases {
            for (mode, out) in [("html", RichCopyHTML.sanitize(input)), ("markdown", RichCopyHTML.make(markdown: input, vault: nil))] {
                // Markup is judged on its tags and attributes. The probes' own words may stay as inert text
                // ("u\72l(http://evil.test/x)" in a <p>): the runtime probe proves the importer does not fetch them.
                let markup = Self.tags(out).joined().lowercased()
                var why = Self.structureProblems(out)
                // structureProblems already allows only bare allowlisted tags, a-href and img-src; these words
                // must not be inside any of them either.
                for word in ["evil.test", "@import", "url(", "srcset", "xlink", "style", "javascript"] where markup.contains(word) { why.append(word) }
                if Self.tagPattern.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "").contains("<") { why.append("raw < in text") }
                if !why.isEmpty { failures.append("\(mode) \(input.debugDescription) -> \(why) \(out.debugDescription)") }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) inputs left more than the allowlist; first: \(failures.prefix(3))")
    }

    @Test func aNormalNoteKeepsItsStructure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("richcopy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data([0x89, 0x50]).write(to: dir.appendingPathComponent("pic.png"))
        let md = """
        # Title

        Some **bold**, *italic*, ~~gone~~ and `code` with a [link](https://example.org/a?b=1&c=2).

        - one
          - nested
        - two

        1. first
        2. second

        > quoted

        | a | b |
        |---|---|
        | 1 | 2 |

        ```
        let x = 1 < 2
        ```

        ![local](pic.png)

        ![inline](data:image/png;base64,iVBORw0KGgo=)

        ---
        """
        let vault = WikiVault(documentFolder: dir)
        let out = RichCopyHTML.make(markdown: md, vault: vault)
        #expect(Self.structureProblems(out).isEmpty, "\(Self.structureProblems(out))")
        let t = Self.tags(out)
        for want in ["<h1>", "</h1>", "<strong>", "<em>", "<s>", "<code>", "<ul>", "<ol>", "<li>", "<blockquote>", "<table>", "<thead>",
                     "<tbody>", "<th>", "<td>", "<pre>", "<hr>", "<a href=\"https://example.org/a?b=1&amp;c=2\">"] {
            #expect(t.contains(want), "missing \(want) in \(out)")
        }
        #expect(t.filter { $0 == "<ul>" }.count == 2, "nested list")
        #expect(out.contains("let x = 1 &lt; 2"))
        let localURL = URL(fileURLWithPath: RichCopyHTML.realPath(dir.appendingPathComponent("pic.png").path)).absoluteString
        #expect(out.contains("<img src=\"\(localURL)\">"), "local relative image: \(out)")
        #expect(out.contains("<img src=\"data:image/png;base64,iVBORw0KGgo=\">"), "data image: \(out)")
        #expect(out.contains("quoted") && out.contains("nested") && out.contains("Title"))
    }

    /// richcopy-color-01: code keeps the light theme's colors, from a table of our own and nothing the note says.
    @Test func codeKeepsItsColors() {
        let out = RichCopyHTML.make(markdown: "```swift\nlet x = \"a < b\" // note\n```\n\n```\nlet y = 1\n```\n", vault: nil)
        func color(_ k: TokenKind) -> String { String(format: "#%06x", EditorPalettes.light.color(for: k)) }
        #expect(out.contains("<font color=\"\(color(.keyword))\">let</font> x"), "\(out)")
        #expect(out.contains("<font color=\"\(color(.string))\">\"a &lt; b\"</font>") || out.contains("<font color=\"\(color(.string))\">&quot;a &lt; b&quot;</font>"), "\(out)")
        #expect(out.contains("<font color=\"\(color(.comment))\">// note</font>"), "\(out)")
        #expect(out.contains("<pre><code>let y = 1"), "a block without a language stays plain: \(out)")
        #expect(Self.structureProblems(out).isEmpty && !out.contains("span") && !out.contains("tk-"))
        let opened = Self.tags(out).filter { $0.hasPrefix("<font") }.count
        #expect(opened > 2 && opened == Self.tags(out).filter { $0 == "</font>" }.count)
    }

    @Test func onlyOurOwnColorsInCodeAreKept() {
        func out(_ html: String) -> String { RichCopyHTML.sanitize(html) }
        for raw in [#"<span class="tk-keyword">x</span>"#, #"<pre><span class="tk-nope">x</span></pre>"#, #"<pre><span class="tk-keyword evil">x</span></pre>"#,
                    #"<pre><span class="tk-plain">x</span></pre>"#, #"<pre><span style="color:red;background:url(http://evil.test)">x</span></pre>"#,
                    #"<pre><font color="red">x</font></pre>"#, #"<pre>x</span></pre>"#] {
            #expect(!out(raw).contains("font") && !out(raw).contains("span") && !out(raw).contains("evil"), "\(raw) -> \(out(raw))")
        }
        // A span left open ends with its block; one inside another closes the right one.
        #expect(out(#"<pre><span class="tk-keyword">x</pre>y</span>"#).contains("x</font></pre>y<"))
        let nested = out(#"<pre><span class="tk-keyword">a<span>b</span>c</span>d</pre>"#)
        #expect(nested.contains(">abc</font>d</pre>"), "\(nested)")
    }

    @Test func linksKeepOnlyWebAndMailHrefs() {
        func out(_ html: String) -> String { RichCopyHTML.sanitize(html) }
        #expect(out(#"<a href="javascript:alert(1)" onclick="x()">hi</a>"#).contains("<a>hi</a>"))
        #expect(out(#"<a href="JaVa&#9;script:alert(1)">hi</a>"#).contains("<a>hi</a>"))
        #expect(out(#"<a href=" javascript:alert(1)">hi</a>"#).contains("<a>hi</a>"))
        #expect(out(#"<a href="file:///etc/passwd">hi</a>"#).contains("<a>hi</a>"))
        #expect(out(#"<a href="//evil.test/x">hi</a>"#).contains("<a>hi</a>"))
        #expect(out(#"<a href="mailto:a@b.c">hi</a>"#).contains(#"<a href="mailto:a@b.c">hi</a>"#))
        #expect(out(#"<a href='http://x.test/?q="1"&r=2'>hi</a>"#).contains(#"<a href="http://x.test/?q=&quot;1&quot;&amp;r=2">hi</a>"#))
        #expect(out(#"<a href="http://a" href="javascript:1">hi</a>"#).contains(#"<a href="http://a">"#), "the first duplicate wins, as in a browser")
    }

    @Test func textOfDroppedElementsStaysButScriptAndStyleGoWithContents() {
        func out(_ html: String) -> String { RichCopyHTML.sanitize(html) }
        #expect(out("<div><span>kept</span> <font color=red>words</font></div>").contains("kept words"))
        #expect(Self.tags(out("<div><span>kept</span></div>")).allSatisfy { !$0.contains("div") && !$0.contains("span") })
        for el in ["script", "style", "template", "noscript", "title", "head"] {
            let o = out("a<\(el)>SECRET<p>x</p></\(el)>b")
            #expect(!o.contains("SECRET") && !o.contains("<p>x"), "\(el): \(o)")
            #expect(o.contains("ab"), "\(el): \(o)")
        }
        #expect(!out("<style>p{}</style  >after").contains("p{}"))
        #expect(out("<p>1 &lt; 2 &amp; 3 &copy; & <3</p>").contains("1 &lt; 2 &amp; 3 &copy; &amp; &lt;3"))
        #expect(!out("x<!-- <img src=http://evil.test/a> -->y").contains("evil.test"))
        // A task list's box becomes a character; strikethrough's `del` is the list's `s`.
        let tasks = RichCopyHTML.sanitize(#"<li><input type="checkbox" checked disabled> done</li><li><input type=checkbox> todo</li><del>old</del>"#)
        #expect(tasks.contains("\u{2611}  done") && tasks.contains("\u{2610}  todo") && tasks.contains("<s>old</s>") && !tasks.contains("<input"), "\(tasks)")
    }

    @Test func imageSourcesFollowTheLocalFileRule() throws {
        let home = NSHomeDirectory()
        let evil = "evil.test"
        func src(_ s: String) -> String { RichCopyHTML.sanitize("<img src=\"\(s)\" alt=\"ALT\">") }
        // Removed: the element goes, the alt text stays.
        for bad in ["file://\(evil)/share/x.png", "file://\(evil):445/share/x.png", "file:///Volumes/share/x.png", "file://localhost/Volumes/share/x.png",
                    "file:///net/\(evil)/x.png", "file:///Network/x.png", "file:///System/Volumes/Data/home/x.png", "file:////\(evil)/share/x.png",
                    "file:/Volumes/share/x.png", "file:///Users/../Volumes/share/x.png", "file:///%56olumes/share/x.png", "file:///etc/passwd",
                    "FILE://EVIL.TEST/x.png", "file:///Users/a/x.png?\(evil)", "file:\\\\\(evil)\\x.png", "\\\\\(evil)\\x.png", "//\(evil)/x.png",
                    "http://\(evil)/x.png", "https://\(evil)/x.png", "ftp://\(evil)/x.png", "smb://\(evil)/x.png", "data:image/svg+xml;base64,PHN2Zz4=",
                    "data:text/html;base64,PGI+", "javascript:1", "x.png", "../x.png"] {
            let o = src(bad)
            #expect(!o.contains("<img"), "\(bad) -> \(o)")
            #expect(!o.lowercased().contains(evil) && !o.contains("/Volumes") && !o.contains("/net/"), "\(bad) -> \(o)")
            #expect(o.contains("ALT"), "\(bad) -> \(o)")
        }
        // Kept.
        for good in ["file:///Users/someone/Pictures/x.png", "file://localhost/Users/someone/Pictures/x.png", "FILE://LOCALHOST/Users/someone/x.png",
                     "file://\(home)/x.png", "data:image/png;base64,iVBORw0KGgo="] {
            let o = src(good)
            #expect(o.contains("<img src=\""), "\(good) -> \(o)")
        }
        #expect(src("file://localhost/Users/someone/Pictures/x.png").contains("<img src=\"file:///Users/someone/Pictures/x.png\">"))
    }

    /// What goes on the pasteboard holds a note's own pictures; a path to a file means nothing in another app.
    @Test func thePasteboardHTMLHoldsThePicturesThemselves() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("richcopy-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1])
        for name in ["a.png", ".hidden.png", "b.svg"] { try png.write(to: dir.appendingPathComponent(name)) }
        let vault = WikiVault(documentFolder: dir, openedRoot: dir)
        func pages(_ md: String, limit: Int = RichCopyHTML.pasteboardImageLimit) -> (importer: String, pasteboard: String) {
            RichCopyHTML.pages(markdown: md, vault: vault, imageLimit: limit)
        }
        let one = pages("![A cat](a.png) **b**")
        #expect(one.importer.contains("<img src=\"file:///") && one.importer == RichCopyHTML.make(markdown: "![A cat](a.png) **b**", vault: vault))
        #expect(one.pasteboard.contains("<img src=\"data:image/png;base64,\(png.base64EncodedString())\">") && one.pasteboard.contains("<strong>b</strong>"))
        for md in ["![A cat](missing.png)", "![A cat](.hidden.png)", "![A cat](b.svg)", "<img src=\"file:///Users/someone/x.png\" alt=\"A cat\">"] {
            let p = pages(md).pasteboard
            #expect(!p.contains("<img") && !p.contains("file:") && p.contains("A cat"), "\(md) -> \(p)")
        }
        #expect(!pages("![A cat](a.png)", limit: 4).pasteboard.contains("<img"))
        let two = pages("![A](a.png) ![B](a.png)", limit: png.count).pasteboard
        #expect(two.components(separatedBy: "<img").count == 2 && !two.contains("file:") && two.contains("B"))
        let none = pages("plain **b**")
        #expect(none.importer == none.pasteboard)
    }

    @Test func relativeImagesResolveInsideTheVaultAndNotFromMounts() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("richcopy-\(UUID().uuidString)")
        let sub = dir.appendingPathComponent("notes")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data([1]).write(to: dir.appendingPathComponent("up.png"))
        let vault = WikiVault(documentFolder: sub, openedRoot: dir)
        func o(_ s: String) -> String { RichCopyHTML.sanitize("<img src=\"\(s)\" alt=\"ALT\">", documentFolder: vault.documentFolder, root: vault.root) }
        #expect(o("../up.png").contains("<img src=\"file:///"), "inside the vault root, one level up")
        #expect(!o("../../up.png").contains("<img"), "outside the vault root")
        #expect(!o("../../../../../../../../../Volumes/x.png").contains("<img"))
        // A document that itself lives under /Volumes: nothing relative is local.
        let mounted = RichCopyHTML.sanitize("<img src=\"a.png\">", documentFolder: URL(fileURLWithPath: "/Volumes/share/notes"),
                                            root: URL(fileURLWithPath: "/Volumes/share"))
        #expect(!mounted.contains("<img"), "mounted: \(mounted)")
        let net = RichCopyHTML.sanitize("<img src=\"a.png\">", documentFolder: URL(fileURLWithPath: "/net/host/notes"), root: URL(fileURLWithPath: "/net/host"))
        #expect(!net.contains("<img"), "net: \(net)")
        // A symlink inside the vault that points at a mount.
        try fm.createSymbolicLink(at: sub.appendingPathComponent("link"), withDestinationURL: URL(fileURLWithPath: "/Volumes"))
        #expect(!o("link/x.png").contains("<img"))
        // No folder known: nothing relative resolves.
        #expect(!RichCopyHTML.sanitize("<img src=\"a.png\">").contains("<img"))
    }

    @Test func isLocalPathRule() {
        for p in ["/Users/a/x.png", "/Library/x.png", "/private/var/folders/x.png", "/Applications/A.app/x.png"] { #expect(RichCopyHTML.isLocalPath(p), "local: \(p)") }
        for p in ["/Volumes/x.png", "/Volumes", "/net/x", "/Network/x", "/System/Volumes/Data/x", "/home/x", "/etc/passwd", "relative.png",
                  "//Users/x.png", "/Users/../Volumes/x.png", "/Users/a\\b.png", "/private/var/automount/x"] { #expect(!RichCopyHTML.isLocalPath(p), "not local: \(p)") }
    }

    /// richcopy-fidelity-01: what a browser shows, and nothing it hides.
    @Test func textFieldsTemplatesAltTextAndPaddedReferencesReadAsInABrowser() {
        func body(_ s: String) -> String { String(RichCopyHTML.sanitize(s).dropFirst(62).dropLast(14)) }
        #expect(body("x") == "x")
        // A text field's markup is its text; references in it are still read.
        #expect(body("a <textarea rows=2><b>one</b> &amp; <!-- two --></textarea> b") == "a &lt;b&gt;one&lt;/b&gt; &amp; &lt;!-- two --&gt; b")
        #expect(body("a <textarea><b>never closed") == "a &lt;b&gt;never closed")
        // A template inside a template, and one named in a comment, hide all of the outer one.
        #expect(body("a <template>x<template class=q>y</template>z</template> b") == "a  b")
        #expect(body("a <template>x<!-- </template> -->z</template> b") == "a  b")
        #expect(body("a <template>x<templates>y</template> b") == "a  b")
        // Alt text is decoded once: these are the characters `&lt;`.
        #expect(body("<img src=\"https://e.x/a.png\" alt=\"use &amp;lt; here & 1 < 2\">") == "use &amp;lt; here &amp; 1 &lt; 2")
        // Leading zeros are allowed in a numeric reference, in text and in an attribute.
        #expect(body("&#000000065;&#x00000000042;") == "&#000000065;&#x00000000042;")
        #expect(body("<a href=\"https://e.x/&#000000065;&#x00000000042;\">z</a>") == "<a href=\"https://e.x/AB\">z</a>")
        #expect(body("&#123456789;") == "&amp;#123456789;")
    }

    @Test func largeInputIsLinear() {
        let html = String(repeating: "<p a=\"b\">x &amp; <b>y</b></p>\n", count: 20_000) + String(repeating: "<", count: 50_000) + "<p"
        let start = Date()
        let out = RichCopyHTML.sanitize(html)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(out.contains("<p>x &amp; <b>y</b></p>"))
    }
}
