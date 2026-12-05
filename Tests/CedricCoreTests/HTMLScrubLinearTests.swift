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

    /// Time grows with the text, not with its square: 4x the text takes far less than 16x the time
    /// (a wide bound, so a busy machine does not fail it; the quadratic code was at 16x).
    /// Each size takes the median of 5 timed runs (interleaved) after one warm-up run: one run next to a heavy
    /// neighbour (a 138 s corpus scan in the iOS-sim CI job) measured 13.3x (0.0494 s vs 0.6545 s),
    /// and a small run of a few milliseconds is mostly scheduler noise, so the base size is large
    /// enough (8,000 fragments) that the small run is tens of milliseconds, not microseconds.
    @Test func timeIsLinearOnUnclosedTags() {
        for fragment in ["<script>\n", "<iframe \n", "<link \n", "<p style=\"background:url(http://x\n", "<meta http-equiv=x \n"] {
            let smallHTML = String(repeating: fragment, count: 8_000)
            let largeHTML = String(repeating: fragment, count: 32_000)
            func time(_ html: String) -> Double {
                let t0 = ProcessInfo.processInfo.systemUptime
                _ = HTMLScrub.noScriptNoRemote(html)
                return ProcessInfo.processInfo.systemUptime - t0
            }
            func median(_ runs: [Double]) -> Double { runs.sorted()[runs.count / 2] }
            // One warm-up of each, then 5 timed runs of each, interleaved so that a burst of load
            // from a neighbouring test (the suite runs in parallel) lands on both sizes.
            _ = time(smallHTML); _ = time(largeHTML)
            var smalls: [Double] = [], larges: [Double] = []
            for _ in 0..<5 { smalls.append(time(smallHTML)); larges.append(time(largeHTML)) }
            let small = max(median(smalls), 0.01)
            let large = median(larges)
            #expect(large < 10 * small, "\(fragment.debugDescription): 8,000 took \(small) s, 32,000 took \(large) s")
            #expect(large < 5, "\(fragment.debugDescription) took \(large) s")
        }
    }
}
