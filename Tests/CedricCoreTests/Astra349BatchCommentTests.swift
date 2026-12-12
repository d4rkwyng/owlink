import Foundation
import Testing
@testable import CedricCore

/// Comment Selection on a batch file must treat `REM` as a word. A line that
/// only starts with those letters (`REMOTE.exe`, `REMARK`, `REMOVE`) is not
/// a comment. Symbol prefixes stay prefix-only.
@Suite struct Astra349BatchCommentTests {
    func r(_ l: Int, _ n: Int = 0) -> NSRange { NSRange(location: l, length: n) }
    func apply(_ e: TextEdit, _ t: String) -> String { e.applied(to: t) }

    private let rem = CommentSyntax(line: "REM")

    private func toggle(_ t: String, syntax: CommentSyntax) throws -> String {
        let ns = t as NSString
        let edit = try #require(LineOperations.toggleComment(r(0, ns.length), in: ns, syntax: syntax))
        return apply(edit, t)
    }

    // FIX. `REMOTE.exe` starts with REM but is a command, so the line is commented.
    @Test func astra349RemoteExeIsCommentedNotUncommented() throws {
        #expect(try toggle("REMOTE.exe", syntax: rem) == "REM REMOTE.exe")
    }

    // FIX. Commenting that line and commenting again restores the command.
    @Test func astra349ToggleTwiceOnRemoteExeRoundTrips() throws {
        let once = try toggle("REMOTE.exe", syntax: rem)
        #expect(try toggle(once, syntax: rem) == "REMOTE.exe")
    }

    // FIX. REMARK and REMOVE are words, not REM comments, so each line is prefixed.
    @Test func astra349RemarkAndRemoveWordsAreNotComments() throws {
        #expect(try toggle("REMARK this\nREMOVE.bat", syntax: rem) == "REM REMARK this\nREM REMOVE.bat")
    }

    // FIX. One real REM line does not make REMOTE.exe a comment, so the block is commented.
    @Test func astra349AMixedBlockIsCommentedWhenOneLineIsRemoteExe() throws {
        #expect(try toggle("REM first\nREMOTE.exe", syntax: rem) == "REM REM first\nREM REMOTE.exe")
    }

    // GUARD. A REM comment, with or without indent, still comes off. The indent stays.
    @Test func astra349RemTextIsStillUncommented() throws {
        #expect(try toggle("REM hello", syntax: rem) == "hello")
        #expect(try toggle("  REM hello", syntax: rem) == "  hello")
    }

    // GUARD. A bare REM and REM followed by a dot are comments. The dot stays
    // (only a following space is removed). These are the unfixed results.
    @Test func astra349RemAloneAndRemDotAreStillComments() throws {
        #expect(try toggle("REM", syntax: rem) == "")
        #expect(try toggle("REM.stuff", syntax: rem) == ".stuff")
    }

    // GUARD. Symbol prefixes need no word boundary, including a marker glued to text.
    @Test func astra349SymbolPrefixesAreUnchanged() throws {
        let slash = CommentSyntax(line: "//")
        #expect(try toggle("//x", syntax: slash) == "x")
        #expect(try toggle("x", syntax: slash) == "// x")
        #expect(try toggle("#!shebang", syntax: CommentSyntax(line: "#")) == "!shebang")
    }

    // GUARD. Ordinary batch lines still take a REM prefix, one per line.
    @Test func astra349CommentingPlainBatchLinesStillWorks() throws {
        #expect(try toggle("echo hi\nset a=1", syntax: rem) == "REM echo hi\nREM set a=1")
    }
}
