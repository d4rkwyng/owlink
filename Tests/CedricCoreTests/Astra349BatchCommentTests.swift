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

    // FIX. A blank CRLF line stays blank when both surrounding comments come off.
    @Test func astra349UncommentSkipsBlankCRLFLine() throws {
        let result = try toggle("REM a\r\n\r\nREM b\r\n", syntax: rem)
        #expect(result == "a\r\n\r\nb\r\n", "Got \(String(reflecting: result))")
    }

    // FIX. Blank lines keep their whitespace and line endings without affecting the comment column.
    @Test func astra349CommentSkipsBlankCRLFLines() throws {
        let result = try toggle("  a\n\t \r\n  b\r\n\r\n", syntax: rem)
        #expect(result == "  REM a\n\t \r\n  REM b\r\n\r\n")
    }

    // FIX. Selecting an empty CRLF line leaves it blank, even with the bare REM caret shortcut.
    @Test func astra349SelectedBlankCRLFLineIsSkipped() {
        let text = "\r\n" as NSString
        #expect(LineOperations.toggleComment(r(0, text.length), in: text, syntax: rem) == nil)
    }

    // GUARD. A bare REM on the caret line comes off, leaving both CRLF pairs intact.
    @Test func astra349BareRemBeforeCRLFIsUncommented() throws {
        let t = "REM\r\necho hi\r\n"
        let edit = try #require(LineOperations.toggleComment(r(0), in: t as NSString, syntax: rem))
        #expect(apply(edit, t) == "\r\necho hi\r\n")
    }

    // FIX. Toggling the same line again restores REM without a trailing space.
    @Test func astra349BareRemCRLFRoundTrips() throws {
        let t = "REM\r\necho hi\r\n"
        let off = try #require(LineOperations.toggleComment(r(0), in: t as NSString, syntax: rem))
        let once = apply(off, t)
        let on = try #require(LineOperations.toggleComment(off.selection, in: once as NSString, syntax: rem))
        #expect(apply(on, once) == t)
    }

    // GUARD. A tab ends the REM word and stays in the text.
    @Test func astra349RemBeforeTabPreservesTab() throws {
        #expect(try toggle("REM\tx", syntax: rem) == "\tx")
    }

    // GUARD. A bare REM before LF still comes off.
    @Test func astra349BareRemBeforeLFIsStillUncommented() throws {
        #expect(try toggle("REM\n", syntax: rem) == "\n")
    }

    // FIX. REMARK stays a word even at the end of a CRLF line.
    @Test func astra349RemarkBeforeCRLFIsNotAComment() throws {
        #expect(try toggle("REMARK\r\n", syntax: rem) == "REM REMARK\r\n")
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
