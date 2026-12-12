import Foundation
import Testing
@testable import CedricCore

@Suite struct Astra407PowerShellHereStringTests {
    @Test func astra407ASingleQuotedStringEndingInAtQuoteIsNotAHereString() {
        // FIX: 'a@' is a single-quoted string that ends in @, so the line is not a here-string opener.
        let o = PowerShellOutline.entries(in: "Write-Host 'a@'\nfunction Foo {}\nfunction Bar {}\n")
        #expect(o.map(\.title) == ["Foo", "Bar"])
        #expect(o.map(\.line) == [1, 2])
    }

    @Test func astra407ADoubleQuotedStringEndingInAtQuoteIsNotAHereString() {
        // FIX: "a@" is a double-quoted string that ends in @, so the line is not a here-string opener.
        let o = PowerShellOutline.entries(in: "Write-Host \"a@\"\nfunction Foo {}\n")
        #expect(o.map(\.title) == ["Foo"])
        #expect(o.map(\.line) == [1])
    }

    @Test func astra407ACommentEndingInAtQuoteIsNotAHereString() {
        // FIX: @' after # is inside a comment, so the line is not a here-string opener.
        let o = PowerShellOutline.entries(in: "Get-Item x # see @'\nfunction Foo {}\n")
        #expect(o.map(\.title) == ["Foo"])
        #expect(o.map(\.line) == [1])
    }

    @Test func astra407ARealSingleQuotedHereStringStillHidesItsBody() {
        // GUARD: a real @' … '@ here-string still hides the functions in its body.
        let o = PowerShellOutline.entries(in: "$h = @'\nfunction Fake {}\n'@\nfunction Real {}\n")
        #expect(o.map(\.title) == ["Real"])
        #expect(o.map(\.line) == [3])
    }

    @Test func astra407ARealDoubleQuotedHereStringStillHidesItsBody() {
        // GUARD: a real @" … "@ here-string still hides the functions in its body.
        let o = PowerShellOutline.entries(in: "$h = @\"\nfunction Fake {}\n\"@\nfunction Real {}\n")
        #expect(o.map(\.title) == ["Real"])
        #expect(o.map(\.line) == [3])
    }

    @Test func astra407AClosedStringBeforeARealOpenerStillOpensAHereString() {
        // GUARD: a finished 'x' on the same line does not stop a later @' from opening a here-string.
        let o = PowerShellOutline.entries(in: "Write-Host 'x'; $h = @'\nfunction Fake {}\n'@\nfunction Real {}\n")
        #expect(o.map(\.title) == ["Real"])
        #expect(o.map(\.line) == [3])
    }

    @Test func astra407AnEscapedQuoteInsideAStringDoesNotConfuseTheScan() {
        // GUARD: '' is an escaped quote inside '...', so 'it''s a@' ends at the final quote.
        let single = PowerShellOutline.entries(in: "$s = 'it''s a@'\nfunction Foo {}\n")
        #expect(single.map(\.title) == ["Foo"])
        #expect(single.map(\.line) == [1])
        // GUARD: a backtick escapes the next character in "...", so `" stays inside and the final " closes the string.
        let double = PowerShellOutline.entries(in: "$t = \"say `\"hi`\" a@\"\nfunction Bar {}\n")
        #expect(double.map(\.title) == ["Bar"])
        #expect(double.map(\.line) == [1])
    }

    @Test func astra407ABlockCommentBeforeAnOpenerStillOpensAHereString() {
        // FIX: a same-line <# ... #> is skipped, so a later @' still opens a here-string.
        let o = PowerShellOutline.entries(in: "Write-Host 1 <# n #> @'\nfunction Fake {}\n'@\nfunction Real {}\n")
        #expect(o.map(\.title) == ["Real"])
        #expect(o.map(\.line) == [3])
    }

    @Test func astra407ABlockCommentBeforeADoubleQuotedOpener() {
        // FIX: a same-line <# ... #> is skipped, so a later @" still opens a here-string.
        let o = PowerShellOutline.entries(in: "$h = <# c #> @\"\nfunction Fake {}\n\"@\nfunction Real {}\n")
        #expect(o.map(\.title) == ["Real"])
        #expect(o.map(\.line) == [3])
    }

    @Test func astra407ALineCommentAfterABlockCommentStillEndsTheScan() {
        // GUARD: after a closed <# ... #>, a # line comment still hides a later @'.
        let o = PowerShellOutline.entries(in: "Get-Item <# a #> # see @'\nfunction Foo {}\n")
        #expect(o.map(\.title) == ["Foo"])
        #expect(o.map(\.line) == [1])
    }

    @Test func astra407AnUnclosedBlockCommentOnTheLineIsTheRestOfTheLine() {
        // GUARD: an unclosed <# means this line is not a here-string opener.
        // entries() only carries a multi-line block comment when the line starts
        // with <#. A mid-line <# that never closes is a pre-existing limit.
        let o = PowerShellOutline.entries(in: "Get-Item <# see @'\nfunction Foo {}\n")
        #expect(o.map(\.title) == ["Foo"])
        #expect(o.map(\.line) == [1])
    }

    @Test func astra407AQuotedBlockCommentMarkerIsNotAComment() {
        // GUARD: the string scan consumes '<# not a comment #> @', so this line is not an opener.
        let o = PowerShellOutline.entries(in: "Write-Host '<# not a comment #> @'\nfunction Foo {}\n")
        #expect(o.map(\.title) == ["Foo"])
        #expect(o.map(\.line) == [1])
    }

    @Test func astra407ABlockCommentThenARealOpenerAfterAQuotedString() {
        // GUARD: a finished 'x', then a closed <# ... #>, still lets a later @' open a here-string.
        let o = PowerShellOutline.entries(in: "Write-Host 'x' <# c #> ; $h = @'\nfunction Fake {}\n'@\nfunction Real {}\n")
        #expect(o.map(\.title) == ["Real"])
        #expect(o.map(\.line) == [3])
    }
}
