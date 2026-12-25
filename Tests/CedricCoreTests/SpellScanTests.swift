import Foundation
import Testing
@testable import CedricCore

/// What the Mac's spell checker is asked about, with a stand-in checker that knows one misspelling: "tpyo", or any
/// word that starts with it.
@Suite struct SpellScanTests {
    final class Checker {
        var longest = 0
        func next(_ text: String, _ at: Int) -> NSRange {
            let ns = text as NSString
            longest = max(longest, ns.length)
            return ns.range(of: "tpyo\\w*", options: .regularExpression, range: NSRange(location: at, length: ns.length - at))
        }
    }

    @Test func theCheckerIsNotGivenTheRestOfTheDocument() {
        let text = (String(repeating: "all good here\n", count: 50_000) + "tpyo\n") as NSString
        let c = Checker()
        #expect(SpellScan.misspellings(in: text, scope: NSRange(location: 1_400, length: 140), next: c.next).isEmpty)
        #expect(c.longest < 1_000)
    }

    @Test func offsetsAreTheDocuments() {
        let text = "tpyo and tpyo, then tpyos and tpyo" as NSString
        let c = Checker()
        #expect(SpellScan.misspellings(in: text, scope: NSRange(location: 5, length: 24), next: c.next)
            == [NSRange(location: 9, length: 4), NSRange(location: 20, length: 5)])
        #expect(SpellScan.misspellings(in: text, scope: NSRange(location: 0, length: text.length), next: c.next).count == 4)
    }

    /// A scope that cuts a word: the piece is not a word of its own, and the word is not in the scope.
    @Test func aWordTheScopeCutsIsLeftOut() {
        let text = "atpyo tpyoes" as NSString
        #expect(SpellScan.window(NSRange(location: 1, length: 8), in: text) == NSRange(location: 0, length: 12))
        let c = Checker()
        #expect(SpellScan.misspellings(in: text, scope: NSRange(location: 6, length: 4), next: c.next).isEmpty)
        #expect(SpellScan.misspellings(in: text, scope: NSRange(location: 40, length: 4), next: c.next).isEmpty)
    }

    /// astra-415: Check Document Now looked at the first 500,000 characters only.
    @Test func theNextOneIsFoundAnywhereAndWraps() {
        let filler = String(repeating: "all good here\n", count: 50_000)
        let text = ("tpyo first\n" + filler + "tpyo last\n") as NSString
        let c = Checker()
        func next(after: Int) -> NSRange? {
            SpellScan.next(in: text, after: after) { SpellScan.misspellings(in: text, scope: $0, next: c.next) }
        }
        let last = text.range(of: "tpyo last").location
        #expect(next(after: 0)?.location == 0)
        #expect(next(after: 4)?.location == last)
        #expect(next(after: last + 4)?.location == 0, "past the last one: from the top")
        #expect(next(after: text.length)?.location == 0)
        #expect(SpellScan.next(in: filler as NSString, after: 100) { _ in [] } == nil)
        // The only one is the one selected: it again.
        let one = "a tpyo b" as NSString
        #expect(SpellScan.next(in: one, after: 6) { SpellScan.misspellings(in: one, scope: $0, next: c.next) }?.location == 2)
    }
}

#if os(macOS)
/// astra-98: `release.sh --appcast` ended without a word where nothing had been built.
@Suite(.offPool) struct ReleaseSignToolTests {
    @Test func aMissingBuildFolderDoesNotEndTheScript() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Scripts/release.sh"), encoding: .utf8)
        let line = try #require(script.components(separatedBy: "\n").first { $0.contains("SPARKLE_SIGN_UPDATE=$(find") })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sign-tool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "set -euo pipefail\n\(line)\necho \"reached [$SPARKLE_SIGN_UPDATE]\""]
        p.currentDirectoryURL = dir
        p.standardOutput = out
        try p.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(said == "reached []\n")
    }
}
#endif
