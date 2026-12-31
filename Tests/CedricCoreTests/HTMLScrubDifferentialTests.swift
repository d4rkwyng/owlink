import Foundation
import Testing
@testable import CedricCore

/// The linear scrub against the plain patterns it replaced, on generated
/// input aimed at what breaks a shortcut for "is there a close": `>` and `)`
/// inside quoted values, quotes that don't match or close, odd spacing and
/// case in closing tags, comments and CDATA around or through a tag,
/// raw elements nested or overlapping, `url(` with escapes, odd `http-equiv`
/// spacing and quoting, and text that ends in the middle of a tag.
///
/// The rule, per input: the same output is right. Stripping MORE than the
/// plain patterns is allowed (and counted); stripping LESS is a failure.
/// `SCRUB_SEEDS=5000 swift test --filter HTMLScrubDifferentialTests` runs more.
@Suite struct HTMLScrubDifferentialTests {
    // MARK: The plain patterns, as they ran before

    /// `noHTTPEquivMeta` without its early stop.
    static func plainNoHTTPEquivMeta(_ html: String) -> String {
        guard HTMLScrub.asciiContains(html, "http-equiv") else { return html }
        let ns = html as NSString
        let u = Array(html.utf16)
        var out = "", last = 0
        for m in HTMLScrub.metaStart.matches(in: html, range: NSRange(location: 0, length: ns.length)) where m.range.location >= last {
            let (end, equiv) = HTMLScrub.startTag(u, attributesFrom: NSMaxRange(m.range), named: "http-equiv")
            guard let equiv else { continue }
            let kind = HTMLScrub.asciiLowercased(HTMLScrub.decodeCharacterReferences(equiv).trimmingCharacters(in: HTMLScrub.asciiWhitespace))
            guard kind != "content-security-policy" else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = end
        }
        return out + ns.substring(from: last)
    }

    static func plainNoScript(_ html: String) -> String {
        var s = HTMLScrub.replace(HTMLScrub.pairs, in: html, with: "")
        s = HTMLScrub.replace(HTMLScrub.unterminated, in: s, with: "")
        s = HTMLScrub.replace(HTMLScrub.singles, in: s, with: "")
        s = HTMLScrub.replace(HTMLScrub.refresh, in: s, with: "")
        s = plainNoHTTPEquivMeta(s)
        return HTMLScrub.noHandlers(s)
    }

    static func plainNoScriptNoRemote(_ html: String) -> String {
        var s = plainNoScript(html)
        s = HTMLScrub.replace(HTMLScrub.links, in: s, with: "")
        s = HTMLScrub.replace(HTMLScrub.remoteAttr, in: s, with: "")
        return HTMLScrub.replace(HTMLScrub.remoteCSS, in: s, with: "none")
    }

    // MARK: Comparing

    enum Verdict { case same, more, less }

    static let markers = ["<script", "<iframe", "<object", "<embed", "<noscript", "<frame", "<base", "<link", "<meta", "refresh",
                          "http-equiv", "url(", "@import", "javascript:", "vbscript:", "ping", "srcset"]
    static let handlerPattern = try! NSRegularExpression(pattern: #"(?<=[\s/"'])on[a-z0-9_-]*\s*="#, options: [.caseInsensitive])

    static func count(_ needle: String, in s: String) -> Int { s.lowercased().components(separatedBy: needle).count - 1 }

    static func isSubsequence(_ small: String, of big: String) -> Bool {
        var it = big.utf16.makeIterator()
        for c in small.utf16 {
            var found = false
            while let b = it.next() { if b == c { found = true; break } }
            if !found { return false }
        }
        return true
    }

    /// `new` against `old`: any marker (a tag start, a remote URL, a handler, a script URL)
    /// in `new` that `old` has fewer of is LESS. Otherwise a proper subsequence is MORE;
    /// anything else that differs counts as LESS until looked at.
    static func judge(new: String, old: String) -> Verdict {
        if new == old { return .same }
        for m in markers where count(m, in: new) > count(m, in: old) { return .less }
        func handlers(_ s: String) -> Int { handlerPattern.numberOfMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) }
        if handlers(new) > handlers(old) { return .less }
        return isSubsequence(new, of: old) ? .more : .less
    }

    // MARK: Generating

    struct Rng {
        var state: UInt64
        init(seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15 &+ 0xD1B5_4A32_D192_ED03 }
        mutating func next() -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int(truncatingIfNeeded: (z ^ (z >> 31)) >> 1)
        }
        mutating func pick<T>(_ a: [T]) -> T { a[next() % a.count] }
        mutating func chance(_ percent: Int) -> Bool { next() % 100 < percent }
    }

    static let openRaw = ["<script>", "<SCRIPT src=x>", "<script\n>", "<script/>", "<ScRiPt >", "< script>", "<script src='a>b'>", "<script src=\"a>b\">",
                          "<script a=\"", "<script a='", "<iframe ", "<iframe src=\"a>b\">", "<iframe src=a>", "<object data=x>", "<object ",
                          "<embed ", "<embed src=a>", "<noscript>", "<NOSCRIPT >", "<noscript ", "<frame ", "<frameset>", "<base href=x>", "<base ",
                          "<scripts>", "<ſcript>", "<scrıpt>", "<script\u{0}>"]
    static let closeRaw = ["</script>", "</ScRiPt >", "</script\n>", "</script\t>", "< /script>", "</ script>", "</scrip>", "</script x>", "</script",
                           "</SCRIPT>", "</iframe>", "</IFRAME \n>", "</object>", "</embed>", "</noscript>", "</ſcript>", "</script\u{A0}>", "</script\u{2003}>"]
    static let values = ["\"x>y\"", "'x)y'", "\"x", "'x", "\"x'y>\"", "'x\"y)'", "x>y", "x)y", "\"\"", "''", "\"a\"b\"", "'a'b'", "=", "\"\\\"", "'\\'"]
    static let wrappers: [(String, String)] = [("<!--", "-->"), ("<![CDATA[", "]]>"), ("<!-- ", " --!>"), ("<!--", ""), ("<![CDATA[", ""),
                                               ("<style>", "</style>"), ("<textarea>", "</textarea>"), ("<!", ">"), ("<?", "?>")]
    static let css = ["url(http://x)", "url('http://x)')", "url(\"http://x\\)\")", "url(http://x\\)", "url( \"//x\" )", "url(a", "url(", "URL( HTTPS://x/y )",
                      "url(http://x", "url('http://x'", "url(\"http://x\"", "@import url(http://x);", "@import \"http://x\";", "@import 'ftp://x", "@import url(",
                      "@IMPORT   URL( HTTP://x )", "@import\n\"//x\"", "@import url(//x) screen;", "url(ftp:\\)", "url(\\)http://x)"]
    static let meta = ["<meta http-equiv=refresh>", "<meta http-equiv = \"refresh\">", "<meta  HTTP-EQUIV='Refresh' content='0'>", "<meta http-equiv=\"&#114;efresh\">",
                       "<meta content=\"http-equiv=refresh\">", "<meta http-equiv\n=\nrefresh>", "<meta/http-equiv=refresh>", "<meta http-equiv=refresh",
                       "<meta http-equiv=\"refresh", "<meta http-equiv='refresh\">", "<meta\thttp-equiv =\t' refresh '>", "<meta http-equiv=content-security-policy content=x>",
                       "<meta http-equiv=\"Content-Security-Policy\">", "<meta http-equiv>", "<meta http-equiv=", "<meta charset=x>", "<meta ", "<metaX http-equiv=refresh>",
                       "<meta http-equiv=\"x\" http-equiv=refresh>", "<meta a=\"b\" http-equiv=refresh content=\"0;url=http://e\">"]
    static let links = ["<link rel=stylesheet href=http://x>", "<link ", "<link>", "<LINK rel=\"preload\" href='//x'>", "<link href=\"a>b\" rel=x>", "<linkx>"]
    static let attrs = ["<a href=\"http://x\">", "<a onclick=\"x\">", "<a href=\"javascript:x\">", "<img src=http://t/i.png>", "<img/src=//t/i>", "<p style=\"background:url(http://x)\">",
                        "<p style=\"background:url(http://x\"", "<p ONLOAD=x ", "<svg/onload=x>", "<a ping=\"http://x\">", "<a href=x onclick=y"]
    static let glue = [">", ")", "(", "\"", "'", "<", "\n", " ", "=", "text ", "<p ", "&#60;", "/", "\\", "-->", "]]>", "<!--", "<![CDATA[", "\t", "\u{0}"]

    static func piece(_ r: inout Rng) -> String {
        switch r.next() % 12 {
        case 0, 1, 2: return r.pick(openRaw)
        case 3, 4: return r.pick(closeRaw)
        case 5: return r.pick(openRaw) + (r.chance(50) ? " " : "") + "a=" + r.pick(values) + (r.chance(50) ? ">" : "")
        case 6: return r.pick(css)
        case 7: return r.pick(meta)
        case 8: return r.pick(links)
        case 9: return r.pick(attrs)
        default: return r.pick(glue)
        }
    }

    static func generate(seed: Int) -> String {
        var r = Rng(seed: seed)
        var parts: [String] = []
        for _ in 0..<(1 + r.next() % 16) {
            var p = piece(&r)
            if r.chance(12) { let w = r.pick(wrappers); p = w.0 + p + (r.chance(60) ? w.1 : "") }
            if r.chance(5) { p = r.pick(openRaw) + p + r.pick(closeRaw) } // nested or overlapping
            parts.append(p)
        }
        var s = parts.joined(separator: r.chance(20) ? "\n" : "")
        // Ends in the middle of a tag.
        if r.chance(25), !s.isEmpty { let cut = r.next() % s.utf16.count; s = String(decoding: Array(s.utf16.prefix(cut)), as: UTF16.self) }
        return s
    }

    // MARK: Running

    struct Tally {
        var same = 0, more = 0, less = 0, changed = 0
        var moreCases: [String] = [], lessCases: [String] = []
        var propertyChecked = 0, propertyFailures: [String] = []
        mutating func add(_ v: Verdict, _ input: String, _ what: String) {
            switch v {
            case .same: same += 1
            case .more: more += 1; if moreCases.count < 40 { moreCases.append("\(what): \(input.debugDescription)") }
            case .less: less += 1; if lessCases.count < 40 { lessCases.append("\(what): \(input.debugDescription)") }
            }
        }
    }

    /// One input through every step that changed, alone and together.
    static func compare(_ input: String, into t: inout Tally) {
        let steps: [(String, (String) -> String, (String) -> String)] = [
            ("pairs", HTMLScrub.removePairs, { HTMLScrub.replace(HTMLScrub.pairs, in: $0, with: "") }),
            ("unterminated", { HTMLScrub.replaceTags(HTMLScrub.unterminated, starts: HTMLScrub.unterminatedStarts, in: $0, with: "") },
             { HTMLScrub.replace(HTMLScrub.unterminated, in: $0, with: "") }),
            ("singles", { HTMLScrub.replaceTags(HTMLScrub.singles, starts: HTMLScrub.singleStarts, in: $0, with: "") },
             { HTMLScrub.replace(HTMLScrub.singles, in: $0, with: "") }),
            ("refresh", HTMLScrub.removeRefresh, { HTMLScrub.replace(HTMLScrub.refresh, in: $0, with: "") }),
            ("links", { HTMLScrub.replaceTags(HTMLScrub.links, starts: HTMLScrub.linkStarts, in: $0, with: "") },
             { HTMLScrub.replace(HTMLScrub.links, in: $0, with: "") }),
            ("remoteCSS", { HTMLScrub.removeRemoteCSS($0, with: "none") }, { HTMLScrub.replace(HTMLScrub.remoteCSS, in: $0, with: "none") }),
            ("httpEquivMeta", HTMLScrub.noHTTPEquivMeta, plainNoHTTPEquivMeta),
            ("noScript", HTMLScrub.noScript, plainNoScript),
            ("noScriptNoRemote", HTMLScrub.noScriptNoRemote, plainNoScriptNoRemote),
        ]
        for (name, new, old) in steps {
            // The escaped-url pass (HTMLScrubEscapedURLTests) strips more than the
            // plain patterns when the input contains U+005C, and `none` is not a
            // subsequence of the old text, so `judge` would call that LESS. For
            // those inputs this step is a PROPERTY check instead: after the scrub no
            // style context holds a remote url( or @import string, once character
            // references and CSS escapes are decoded (an independent decoder, in
            // HTMLScrubProbeTableTests). The other steps stay on the plain patterns.
            if name == "noScriptNoRemote", input.contains("\\") {
                let out = new(input)
                for css in HTMLScrubProbeTableTests.styleContexts(of: out) where HTMLScrubProbeTableTests.remoteSurvives(inCSS: css) {
                    t.propertyFailures.append("\(input.debugDescription) -> \(out.debugDescription)")
                }
                t.propertyChecked += 1
                continue
            }
            let want = old(input)
            if want != input { t.changed += 1 }
            if name == "noScriptNoRemote", HTMLScrubProbeTableTests.opensRemote(want) {
                let out = new(input)
                if HTMLScrubProbeTableTests.opensRemote(out) { t.propertyFailures.append("\(input.debugDescription) -> \(out.debugDescription)") }
                t.propertyChecked += 1
                continue
            }
            t.add(judge(new: new(input), old: want), input, name)
        }
    }

    static var seedCount: Int { ProcessInfo.processInfo.environment["SCRUB_SEEDS"].flatMap(Int.init) ?? 300 }

    @Test func generatedInputNeverStripsLessThanThePlainPatterns() {
        var t = Tally()
        let n = Self.seedCount
        for seed in 0..<n { Self.compare(Self.generate(seed: seed), into: &t) }
        print("SCRUB-DIFF seeds=\(n) same=\(t.same) changedByPlainPatterns=\(t.changed) more=\(t.more) less=\(t.less) backslashPropertyChecked=\(t.propertyChecked)")
        for c in t.moreCases { print("SCRUB-MORE \(c)") }
        #expect(t.less == 0, "stripped less: \(t.lessCases.prefix(5))")
        #expect(t.propertyFailures.isEmpty, "a remote token survived: \(t.propertyFailures.prefix(5))")
        #expect(t.more == 0, "stripped more (allowed, but list it): \(t.moreCases.prefix(5))")
    }

    /// The generator reaches what it is for: the shapes show up in a few hundred seeds.
    @Test func generatorCoversTheShapes() {
        let all = (0..<300).map { Self.generate(seed: $0) }.joined(separator: "\u{1}")
        for needle in ["</ScRiPt >", "</script\n>", "< /script>", "<!--", "<![CDATA[", "url('http://x)')", "http-equiv\n=\nrefresh", "<meta http-equiv=\"refresh"] {
            #expect(all.contains(needle), "never generated \(needle.debugDescription)")
        }
    }

    /// Cases found by hand or by review, kept fixed.
    static let fixedCases: [String] = [
        "<script>a</script x><script>b</script>",
        "<script a=\">\"></script>",
        "<script>\"</script>\"",
        "<script></script\n>x<script></ScRiPt >",
        "< script>x</script>",
        "<!--<script>--></script>",
        "<![CDATA[<script>]]></script>",
        "<iframe src=\"a>b\"></iframe>",
        "<iframe src='a>b'",
        "<object><object></object>",
        "<noscript><script></noscript></script>",
        "<p style=\"background:url(http://x\")>",
        "url('http://x)')",
        "url(http://x\\)",
        "@import \"http://x",
        "@import 'http://x\"",
        "<meta http-equiv = \"refresh\" content=1>",
        "<meta http-equiv\n=\nrefresh>",
        "<meta content=\"http-equiv=refresh\"><meta http-equiv=refresh>",
        "<meta http-equiv=refresh",
        "<link rel=x href=\"a>b\">",
        "<script",
        "<scr",
        "<",
        // The edge areas the Grok review (no candidate found) and the Kelvin/long-s folds point at.
        "<lin\u{212A} href=http://x>",
        "<lin\u{212A} href=http://x",
        "<\u{017F}cript>a</\u{017F}cript>b</script>",
        "<\u{017F}cript>a</script>",
        "<script>a</\u{017F}cript>",
        "\u{1F600}<script>x</script>\u{1F600}<iframe >",
        "\u{1F600}url(http://x)\u{1F600}@import \"//y\"",
        "<script\u{0}>x</script>",
        "<frameset>x</frameset><frame><frames>",
        "<meta http-equiv=refresh>\u{1F600}<meta http-equiv=refresh",
        "x)<p style=\"background:url(http://x\"",
        "\"<p style=\"url(//x\">)",
        // Backslash inputs go through the property check (decoded text holds no remote token).
        "<p style=\"background:\\75rl(http://x)\">t</p>",
        "<p style=\"a:\\&#x37;5rl(http://x)\" title=\"&#92;\">t</p>",
        "<style>\\61 {}@import/**/\"http://x\";</style>",
        "<svg><style>p{\\61;background:&#117;rl(http://x)}</style></svg>",
        "<p style=\"a:\\72;b:url(\"><img src=x>t",
        "<p style='\\75rl(\"//x\"'",
    ]

    @Test func fixedCasesAreNotStrippedLess() {
        var t = Tally()
        for c in Self.fixedCases { Self.compare(c, into: &t) }
        #expect(t.less == 0, "stripped less: \(t.lessCases)")
        #expect(t.propertyFailures.isEmpty, "a remote token survived: \(t.propertyFailures)")
    }
}
