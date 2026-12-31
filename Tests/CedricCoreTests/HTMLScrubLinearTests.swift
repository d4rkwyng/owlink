import Foundation
import Testing
@testable import CedricCore

/// The scrubbing patterns for raw tags and remote CSS were quadratic on text
/// that never closes them (16,000 lines of `<script>` took 19 s). They now
/// run through `replaceLinear`; these tests hold its output to the plain
/// patterns' on normal and hostile input, and its time to a linear shape.
@Suite struct HTMLScrubLinearTests {
    /// The plain patterns, as they ran before: the oracle.
    func reference(_ html: String) -> (noScript: String, noRemote: String) {
        var s = HTMLScrub.replace(HTMLScrub.pairs, in: html, with: "")
        s = HTMLScrub.replace(HTMLScrub.unterminated, in: s, with: "")
        s = HTMLScrub.replace(HTMLScrub.singles, in: s, with: "")
        s = HTMLScrub.replace(HTMLScrub.refresh, in: s, with: "")
        s = HTMLScrub.noHTTPEquivMeta(s)
        s = HTMLScrub.noHandlers(s)
        var r = HTMLScrub.replace(HTMLScrub.links, in: s, with: "")
        r = HTMLScrub.replace(HTMLScrub.remoteAttr, in: r, with: "")
        r = HTMLScrub.replace(HTMLScrub.remoteCSS, in: r, with: "none")
        return (s, r)
    }

    func check(_ html: String, _ note: String = "") {
        let want = reference(html)
        #expect(HTMLScrub.noScript(html) == want.noScript, "noScript differs: \(html.debugDescription) \(note)")
        if HTMLScrubProbeTableTests.opensRemote(want.noRemote) {
            let out = HTMLScrub.noScriptNoRemote(html)
            #expect(!HTMLScrubProbeTableTests.opensRemote(out), "a remote load survived: \(html.debugDescription) -> \(out.debugDescription)")
            return
        }
        #expect(HTMLScrub.noScriptNoRemote(html) == want.noRemote, "noScriptNoRemote differs: \(html.debugDescription) \(note)")
    }

    @Test func goldenOutputs() {
        #expect(HTMLScrub.noScript("a<script>alert(1)</script>b") == "ab")
        #expect(HTMLScrub.noScript("a<SCRIPT src=x>1</Script >b<iframe src=y></iframe>c") == "abc")
        #expect(HTMLScrub.noScript("a<script>never closed\n<p>text") == "a")
        #expect(HTMLScrub.noScript("a<script>1</script>b<script>2") == "ab")
        #expect(HTMLScrub.noScript("x<embed src=a><base href=b><frame src=c><frameset></frameset>y") == "x</frameset>y")
        #expect(HTMLScrub.noScript(#"x<meta http-equiv="refresh" content="0;url=http://e">y"#) == "xy")
        #expect(HTMLScrub.noScript("<p>plain</p>") == "<p>plain</p>")
        #expect(HTMLScrub.noScriptNoRemote("a<link rel=stylesheet href=http://x>b") == "ab")
        #expect(HTMLScrub.noScriptNoRemote("<p style=\"background:url(http://x/y.png)\">") == "<p style=\"background:none\">")
        #expect(HTMLScrub.noScriptNoRemote("<style>@import url(http://x/a.css);@import \"http://x/b.css\";</style>") == "<style>none;none;</style>")
    }

    /// Well-formed, broken and unclosed pieces in random order: the same output as the plain patterns.
    @Test func sameOutputAsThePlainPatternsOnMixedInput() {
        let pieces = [
            "<script>", "</script>", "<SCRIPT src=x>", "</script >", "<iframe src=a>", "<iframe ", "</iframe>", "<object>", "</object>",
            "<embed ", "<noscript>", "</noscript>", "<frame>", "<frameset>", "<base href=x>", "<scripts>", "<ſcript>", "</ſcript>",
            "<meta http-equiv=refresh>", "<meta http-equiv=\"Refresh\" content=1>", "<meta ", "<meta charset=utf-8>", "<metadata>",
            "<link rel=prefetch href=http://x>", "<link ", "<link>", "<a href=\"http://a\">", "<a href=\"javascript:x\">", "<img src=http://t/i.png>",
            "<p style=\"background:url(http://x)\">", "<p style=\"background:url(http://x\"", "url(https://x/a.png)", "url(//cdn/x", "url(a.png)",
            "@import url(http://x);", "@import \"http://x\";", "@import 'ftp://x", "@import url(", "<style>", "</style>",
            ">", "<", "\"", "'", ")", "(", "\n", " ", "text ", "onclick=x ", "<a onclick=\"x\">",
        ]
        var state: UInt64 = 0x1234_5678_9ABC_DEF1
        func next() -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(truncatingIfNeeded: state >> 1)
        }
        for _ in 0..<600 {
            let count = 1 + next() % 14
            let html = (0..<count).map { _ in pieces[next() % pieces.count] }.joined()
            check(html)
        }
    }

    @Test func sameOutputOnTheUnclosedShapes() {
        for fragment in ["<script>\n", "<iframe \n", "<object \n", "<noscript \n", "<link \n", "<meta \n", "<meta http-equiv=x \n",
                         "<p style=\"background:url(http://x\n", "<style>@import url(http://x\n", "<a href=\"\n", "<a onx=\"\n"] {
            check(String(repeating: fragment, count: 40), fragment)
            check(String(repeating: fragment, count: 40) + "</script></iframe></object></noscript>>)\"'", fragment + " closed at the end")
            check("</script>" + String(repeating: fragment, count: 5) + ">", fragment + " one > at the end")
        }
    }

    /// The work grows with the text, not with its square: on text that never closes its tags, the scrub runs
    /// the full pattern at (almost) no start, however long the text. A wall-clock ratio of two timed runs
    /// failed under load (13.3x next to a heavy job, and again at 18:43 MST); this counts the full-pattern
    /// attempts `replaceLinear` makes instead (debug builds), which load cannot change. The quadratic code
    /// tried the full pattern at every start: 32,000 per fragment shape, against at most a few here.
    /// The count covers `replaceLinear` only; other passes of the scrub are not measured by it.
    @Test func workIsLinearOnUnclosedTags() {
        #if DEBUG
        for fragment in ["<script>\n", "<iframe \n", "<link \n", "<p style=\"background:url(http://x\n", "<meta http-equiv=x \n"] {
            let counter = HTMLScrub.AttemptCounter()
            let html = String(repeating: fragment, count: 32_000)
            _ = HTMLScrub.$fullAttempts.withValue(counter) { HTMLScrub.noScriptNoRemote(html) }
            #expect(counter.count <= 10, "\(fragment.debugDescription): \(counter.count) full-pattern attempts on 32,000 unclosed fragments")
        }
        // Closed fragments are matched once each and consumed: attempts stay within a small multiple of the matches.
        let closed = HTMLScrub.AttemptCounter()
        let html = String(repeating: "<script>x</script>\n", count: 5_000)
        let out = HTMLScrub.$fullAttempts.withValue(closed) { HTMLScrub.noScriptNoRemote(html) }
        #expect(out == String(repeating: "\n", count: 5_000))
        #expect(closed.count <= 5_000 + 10, "\(closed.count) attempts for 5,000 closed elements")
        #endif
    }
}
