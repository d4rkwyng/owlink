import Foundation
import Testing
@testable import CedricCore

/// The email (.eml) preview: reading the message, and the page made from it.
@Suite struct EmailPreviewTests {
    static let denver = TimeZone(identifier: "America/Denver")!
    static let us = Locale(identifier: "en_US")
    static let gif = "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"

    static func page(_ text: String, encoding: TextEncoding = .utf8) -> String {
        CardPreview.body(text, language: .email, encoding: encoding, timeZone: denver, locale: us)
    }
    static func mail(_ headers: String, _ body: String) -> String {
        ("From: Ann Lee <ann@example.com>\nTo: bo@example.com\nSubject: Hi\nDate: Tue, 5 Jan 2027 09:30:00 -0700\nMIME-Version: 1.0\n" + headers + "\n\n" + body)
            .replacingOccurrences(of: "\n", with: "\r\n")
    }
    static func html(_ s: String) -> MailHTML.Result { MailHTML.clean(s) }

    // MARK: Opening

    @Test func emlOpensWithAPreview() {
        for name in ["a.eml", "A.EML", "12.emlx"] { #expect(LanguageDetector.language(forFileName: name) == .email, "\(name)") }
        #expect(Language.email.hasPreview && Language.email.hasCardPreview && !ContextBarSet.hasBar(.email))
        #expect(!SpellScope.checks(language: .email, fileName: nil))
        #expect(!ProseDetector.languageAllows(.email, fileName: "a.eml"), "no automatic checks of an email")
        #expect(PreviewBarItem.items(for: .email, certificate: false) == [.refresh, .zoomOut, .zoomIn, .detach], "no JavaScript or Network switch")
    }

    @Test func rawEmailIsKnownByItsHeadersAndNotesAreNot() {
        #expect(LanguageDetector.sniff(Self.mail("Content-Type: text/plain", "Hello")) == .email)
        #expect(LanguageDetector.sniff("Received: from a\n\tby b; Tue\nFrom: a@b.c\nSubject: x\n\nHi") == .email)
        for notes in ["From: Ann\nTo: Bo\nSubject: Lunch\n\nShall we meet?", "Date: today\nStatus: done\n", "from: a\nreceived the parcel, thanks\n"] {
            #expect(LanguageDetector.sniff(notes) != .email, "\(notes)")
        }
    }

    // MARK: Headers

    @Test func headersShowDecodedAndEscaped() {
        let p = Self.page("From: =?utf-8?Q?Zo=C3=AB_Ray?= <zoe@example.com>\nTo: \"Lee, Ann\" <ann@example.com>, bo@example.com (Bo)\n"
            + "Subject: =?UTF-8?B?Q2Fmw6k=?= =?UTF-8?B?ICYgPGI+?=\nDate: Tue, 5 Jan 2027 09:30:00 -0700 (MST)\n\nHello\n")
        #expect(p.contains("<h1>Café &amp; &lt;b&gt;</h1>"))
        #expect(p.contains("Zoë Ray <span class=\"eml-addr\">&lt;zoe@example.com&gt;</span>"))
        #expect(p.contains("Lee, Ann <span class=\"eml-addr\">&lt;ann@example.com&gt;</span>, Bo <span"))
        #expect(p.contains("Tuesday, January 5, 2027 at 9:30"))
        #expect(p.contains("Hello"))
    }

    @Test func encodedWordsJoinAcrossASplitCharacterAndBadOnesStay() {
        #expect(MailText.decodeWords("=?utf-8?Q?=C3?=\n =?utf-8?Q?=A9t=C3=A9?= ok") == "été ok")
        #expect(MailText.decodeWords("=?iso-8859-2?Q?=B1?=") == "ą")
        #expect(MailText.decodeWords("a =?x b") == "a =?x b")
        #expect(MailText.decodeWords("1 =?utf-8?X?abc?= 2") == "1 =?utf-8?X?abc?= 2")
    }

    @Test func nameThatTurnsTextAroundIsShownAsItIs() {
        let p = Self.page(Self.mail("Content-Type: multipart/mixed; boundary=b", "--b\nContent-Type: application/x-msdownload\n"
            + "Content-Disposition: attachment; filename*=utf-8''invoice%E2%80%AEfdp.exe\nContent-Transfer-Encoding: base64\n\nAAAA\n--b--"))
        #expect(p.contains("<b>invoicefdp.exe</b>"))
    }

    @Test func longAndSplitFileNamesJoin() {
        let (value, params) = MailText.parameters(#"attachment; filename*0*=utf-8''r%C3%A9; filename*1="su\"m; .pdf"; size=3 (a ; b)"#)
        #expect(value == "attachment" && params["filename"] == "résu\"m; .pdf" && params["size"] == "3")
    }

    @Test func dates() {
        for s in ["Tue, 5 Jan 2027 09:30:00 -0700", "5 Jan 2027 16:30 +0000", "Tue,  05 Jan 27 16:30:00 GMT"] {
            #expect(EmailPage.date(s) == Date(timeIntervalSince1970: 1_799_166_600), "\(s)")
        }
        #expect(EmailPage.date("soon") == nil)
        #expect(Self.page("From: a@b.c\nDate: soon\n\nx").contains("<dd>soon</dd>"))
    }

    // MARK: Text

    @Test func quotedPrintableBase64AndFlowedText() {
        #expect(Self.page(Self.mail("Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: quoted-printable", "Caf=C3=A9 is a l=\nong word, 1=2 =ZZ")).contains("Café is a long word, 1=2 =ZZ"))
        #expect(Self.page(Self.mail("Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: base64", "Q2Fm\nw6k")).contains("Café"))
        #expect(MailText.unflowed("One \ntwo\n> a \n> b\n-- \nAnn", delSp: false) == "One two\n> a b\n-- \nAnn")
    }

    @Test func otherCharacterSetsAreRead() {
        for (charset, encoded, want) in [("iso-8859-2", "=B1=E6", "ąć"), ("koi8-r", "=F0=D2=C9", "При"), ("shift_jis", "=93=FA=96=7B", "日本"), ("gb2312", "=C4=E3=BA=C3", "你好"), ("windows-1252", "=93a=94", "“a”")] {
            let p = Self.page(Self.mail("Content-Type: text/plain; charset=\"\(charset)\"\nContent-Transfer-Encoding: quoted-printable", encoded))
            #expect(p.contains(want), "\(charset)")
        }
        let p = Self.page(Self.mail("Content-Type: text/plain; charset=x-owl\nContent-Transfer-Encoding: quoted-printable", "caf=E9"))
        #expect(p.contains("“x-owl”") && p.contains("café"), "an unknown one is said to be")
    }

    /// The editor guesses Western for a file of other 8-bit text. The preview reads the bytes again, as the email says.
    @Test func eightBitTextIsReadAsTheEmailSaysNotAsTheEditorGuessed() throws {
        var bytes = Data(Self.mail("Content-Type: text/plain; charset=iso-8859-2\nContent-Transfer-Encoding: 8bit", "z").utf8)
        bytes.append(contentsOf: [0xB1, 0xE6, 0x0D, 0x0A])
        let d = try #require(TextCodec.decode(bytes))
        #expect(d.encoding != .utf8 && !d.text.contains("ąć"))
        #expect(Self.page(d.text, encoding: d.encoding).contains("ząć"))
    }

    // MARK: Parts

    static let newsletter = mail("Content-Type: multipart/mixed; boundary=\"out\"", """
        preamble
        --out
        Content-Type: multipart/alternative; boundary=in

        --in
        Content-Type: text/plain

        Plain words https://example.com/a.
        > quoted
        --in
        Content-Type: multipart/related; boundary=rel

        --rel
        Content-Type: text/html

        <p>Formatted <img src="cid:pic@x"><img src="https://tracker.example/p.gif"></p>
        --rel
        Content-Type: image/gif; name=dot.gif
        Content-ID: <pic@x>
        Content-Transfer-Encoding: base64

        \(gif)
        --rel--
        --in--
        --out
        Content-Type: application/pdf
        Content-Disposition: attachment; filename="report.pdf"
        Content-Transfer-Encoding: base64

        QUJDREVG
        --out--
        epilogue
        """)

    @Test func plainTextComesFirstWithTheFormattedVersionOneClickAway() throws {
        let p = Self.page(Self.newsletter)
        let formatted = try #require(p.range(of: "<details class=\"eml-both\">")), plain = try #require(p.range(of: "<div class=\"eml-text\">"))
        #expect(formatted.lowerBound < plain.lowerBound && !p.contains("eml-both\" open"))
        #expect(p.contains("Plain words <a href=\"https://example.com/a\">https://example.com/a</a>."))
        #expect(p.contains("<span class=\"eml-quote\">&gt; quoted"))
        #expect(p.contains("src=\"data:image/gif;base64,\(Self.gif)\""), "a picture in the email shows")
        #expect(!p.contains("tracker.example") && p.contains("1 image from the internet isn’t loaded."))
        #expect(p.contains("1 Attachment<") && !p.contains("dot.gif") && p.contains("<b>report.pdf</b>") && p.contains("6 bytes"))
        #expect(!p.contains("preamble") && !p.contains("epilogue") && !p.contains("QUJDREVG"))
    }

    @Test func htmlOnlyEmailShowsAtOnce() {
        let p = Self.page(Self.mail("Content-Type: text/html; charset=utf-8", "<html><body><p>Hi <b>Bo</b></p></body></html>"))
        #expect(p.contains("<article class=\"eml-html\"><div><p>Hi <b>Bo</b></p></div>") && !p.contains("eml-both"))
    }

    @Test func attachedEmailAndMissingLastBoundary() {
        let p = Self.page(Self.mail("Content-Type: multipart/mixed; boundary=b", "--b\n\nSee below\n--b\nContent-Type: message/rfc822\n\nFrom: c@d.e\nSubject: Inner\n\nInner words"))
        #expect(p.contains("See below") && p.contains("Attached email: Inner") && p.contains("Inner words"))
    }

    @Test func appleMailFile() {
        let m = Self.mail("Content-Type: text/plain", "Hello there\n").replacingOccurrences(of: "\r\n", with: "\n")
        let p = Self.page("\(m.utf8.count)      \n\(m)<?xml version=\"1.0\"?>\n<!DOCTYPE plist>\n<plist version=\"1.0\"><dict/></plist>\n")
        #expect(p.contains("<h1>Hi</h1>") && p.contains("Hello there") && !p.contains("plist"))
    }

    @Test func encryptedAndEmptyAndNotAnEmail() {
        #expect(Self.page(Self.mail("Content-Type: multipart/encrypted; boundary=b", "--b\nContent-Type: application/pgp-encrypted\n\nVersion: 1\n--b--")).contains("encrypted"))
        #expect(Self.page(Self.mail("Content-Type: text/plain", "")).contains("This email has no text."))
        for s in ["", "\n\n", "just words", "12\n"] { #expect(Self.page(s).contains("No email found"), "\(s)") }
    }

    // MARK: HTML

    /// Everything known to run or fetch. What is left must hold nothing but the words.
    @Test func nothingRunsOrLoads() {
        let u = "https://evil.example/x"
        for h in ["<script>alert(1)</script>", "<SCRIPT src=\(u)></SCRIPT>", "<img src=\"\(u)\">", "<img srcset='\(u) 2x'>", "<img src=x onerror=alert(1)>", "<img/src=\(u)/onload=a()>",
                  "<img src='&#104;ttps://evil.example/x'>", "<img src='ht\ntps://evil.example/x'>", "<img src='//evil.example/x'>", "<img src='\\\\evil.example\\x'>",
                  "<body background=\(u) onload=alert(1)>", "<table background='\(u)'><tr><td background=\(u)>w</table>", "<style>@import '\(u)';</style>", "<style>p{background:url(\(u))}",
                  "<link rel=stylesheet href=\(u)>", "<link rel=dns-prefetch href=//evil.example>", "<meta http-equiv=refresh content='0;url=\(u)'>", "<base href=\(u)>",
                  "<iframe src=\(u)></iframe>", "<iframe srcdoc='<script>alert(1)</script>'>", "<object data=\(u)></object>", "<embed src=\(u)>", "<video poster=\(u) src=\(u)></video>",
                  "<svg><image href=\(u) /></svg>", "<svg onload=alert(1)>", "<math href=javascript:alert(1)>", "<input type=image src=\(u)>", "<form action=\(u)><button formaction=\(u)></button></form>",
                  "<a href=javascript:alert(1)></a>", "<a href='java&#115;cript:alert(1)'></a>", "<a href=file:///etc/passwd></a>", "<a href=cedric-doc://doc/x></a>", "<a ping=\(u)></a>",
                  "<p style='background:url(\(u))'></p>", "<p style='background:u\\72l(\(u))'></p>", "<p style=\"background:&#117;rl(\(u))\"></p>", "<p style='background:image-set(\"\(u)\" 1x)'></p>",
                  "<p style='background:/**/url(\(u))'></p>", "<p style='content:url(\(u))'></p>", "<p style='color:red;}*{background:url(\(u))'></p>", "<p style='font:12px \";background:url(\(u))'></p>",
                  "<img src=file.png>", "<img src=file:///x.png>", "<img src='data:image/svg+xml;base64,PHN2Zz4='>", "<img src='data:text/html,<script>'>", "<!--><img src=\(u)>-->", "<![CDATA[><img src=\(u)>]]>",
                  "<noscript><img src=\(u)></noscript>", "<title><img src=\(u)></title>", "<textarea></textarea><img src=\(u)>", "<img alt=\"<img src=\(u)>\" src=x>", "<x<img src=\(u)>"] {
            let out = Self.html(h + "word").html
            // An `alt` may name anything, as text.
            let live = HTMLScrub.startTags(in: out).map { (out as NSString).substring(with: $0.range).lowercased() }.joined()
            for bad in ["evil.example", "javascript", "url(", "onerror", "onload", "<script", "<style", "<img", "<svg", "<iframe", "href", "src", "file"] {
                #expect(!live.contains(bad), "\(h) → \(out)")
            }
        }
    }

    @Test func emailCannotLeaveItsBox() {
        let r = Self.html("</article></div></details><div><table><tr><td><div>a</table></div></div></article><h1>From: bank</h1>").html
        #expect(r == "<div><table><tr><td><div>a</div></td></tr></table></div><h1>From: bank</h1>")
        // Unclosed tags are closed, so what follows is outside.
        #expect(Self.html("<div><b>x").html == "<div><b>x</b></div>")
        #expect(Self.html("<article class=eml-head id=x>y</article>").html == "<div>y</div>", "none of the page's own names")
        #expect(MailHTMLTest.css("position: fixed; top: 0; z-index: 9; color: red") == "color: red")
    }

    @Test func ordinaryFormattingStays() {
        #expect(Self.html("<P ALIGN=center STYLE='Color:#f00; padding: 4px 0;mso-line:x'>A &amp; B &lt;c> 1 < 2</P>").html == "<p align=\"center\" style=\"color: #f00; padding: 4px 0\">A &amp; B &lt;c&gt; 1 &lt; 2</p>")
        #expect(Self.html("<table cellpadding=6 border=1><tr><td width=50%>x</td></tr></table>").html.contains("--eml-pad: 6px"))
        #expect(Self.html("<table cellpadding=6 style='color: red'>").html.contains("style=\"--eml-pad: 6px; color: red\""), "both count")
        #expect(Self.html("<a href='https://example.com/?a=1&amp;b=2' title='https://bank.example'>go</a>").html == "<a href=\"https://example.com/?a=1&amp;b=2\" title=\"https://example.com/?a=1&amp;b=2\">go</a>")
        #expect(Self.html("<a href='mailto:a@b.c?bcc=d@e.f'>m</a>").html == "<a href=\"mailto:a@b.c\" title=\"mailto:a@b.c\">m</a>")
        #expect(Self.html("<!--[if mso]>Outlook<![endif]-->x<!--[if !mso]><!-->y<!--<![endif]-->").html == "xy")
        #expect(Self.html("<img src='https://x.example/logo.png' alt='Logo'>").html == "<span>Logo</span>")
    }

    // MARK: Hostile and huge

    /// Cut and garbled copies of a real structure, always the same ones.
    @Test func brokenEmailsNeverTrap() {
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) % n }
        let base = Array(Self.newsletter.utf8), marks = Array("<>\"'=?;:-&#\\()\n\r \0%*".utf8)
        for _ in 0..<1_500 {
            var b = base
            for _ in 0..<(1 + next(12)) {
                let i = next(b.count)
                switch next(4) {
                case 0: b[i] = marks[next(marks.count)]
                case 1: b.removeSubrange(i..<min(b.count, i + next(80)))
                case 2: b.insert(contentsOf: base[next(base.count)...].prefix(60), at: i)
                default: b.insert(contentsOf: Array("--in--\n--out\n".utf8).prefix(1 + next(13)), at: i)
                }
                if b.isEmpty { b = [0x41] }
            }
            let p = Self.page(String(decoding: b, as: UTF8.self))
            // A garbled picture address may be left as words. In a tag it may not.
            let remote = HTMLScrub.startTags(in: p).map { (p as NSString).substring(with: $0.range) }.filter { $0.contains("src=") && !$0.contains("src=\"data:image/") }
            #expect(remote.isEmpty, "\(remote)")
        }
    }

    @Test func deepAndManyPartsEnd() {
        var deep = "", many = ""
        for i in 0..<400 { deep += "Content-Type: multipart/mixed; boundary=b\(i)\n\n--b\(i)\n" }
        #expect(Self.page("From: a@b.c\n" + deep + "\nx").contains("too large"))
        for i in 0..<5_000 { many += "--b\nContent-Type: image/png; name=\(i).png\n\nx\n" }
        #expect(Self.page(Self.mail("Content-Type: multipart/mixed; boundary=b", many)).contains("too large"))
    }

    /// Text that never closes what it opens, at a size where reading it again at every start would take minutes.
    @Test(.timeLimit(.minutes(1))) func hostileTextStaysLinear() {
        for piece in ["<svg>", "<style ", "<!--", "</", "<a href='", "<div>", "<p style='a:b;"] {
            _ = Self.html(String(repeating: piece, count: 100_000))
        }
        _ = Self.html(String(repeating: "<div>", count: 100_000) + String(repeating: "</p>", count: 100_000))
        _ = Self.page("From: a@b.c\nSubject: " + String(repeating: "=?utf-8?Q?", count: 20_000) + "\n\nx")
        _ = Self.page(Self.mail("Content-Type: multipart/mixed; boundary=b", String(repeating: "--b\n", count: 200_000)))
    }

    @Test func largeAttachmentIsMeasuredNotShown() {
        let line = String(repeating: "A", count: 76) + "\n"
        let p = Self.page(Self.mail("Content-Type: multipart/mixed; boundary=b", "--b\n\nHello\n--b\nContent-Type: application/zip; name=a.zip\nContent-Transfer-Encoding: base64\n\n" + String(repeating: line, count: 250_000) + "--b--"))
        #expect(p.contains("Hello") && p.contains("a.zip") && p.contains("14.2 MB") && p.utf8.count < 20_000)
        #expect(!p.contains("too large"))
    }
}

private enum MailHTMLTest {
    static func css(_ s: String) -> String { var n = 0; return MailHTML.css(s, blocked: &n) }
}
