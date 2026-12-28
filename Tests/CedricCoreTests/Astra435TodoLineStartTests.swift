import Foundation
import Testing
@testable import CedricCore

/// astra-435: the comment-lead line start moves on CR, U+2028, U+2029 and
/// NEL. Item.line still counts "\n" only, which is what Go to Line indexes.
@Suite struct Astra435TodoLineStartTests {
    @Test func astra435CR_FIX() {
        // FIX: a TODO that is the first thing after a CR, and the end of the
        // text, is a line start. No "\n", so Item.line stays 1.
        let items = Todos.find("abc\rTODO: x", language: "plain")
        #expect(items.map(\.tag) == ["TODO"])
        #expect(items.map(\.line) == [1])
        #expect(items.map(\.text) == ["x"])
        #expect(items.map(\.range) == [NSRange(location: 4, length: 4)])
    }

    @Test func astra435LineSeparator_FIX() {
        // FIX: U+2028 is a line break for the comment-lead check. The TODO
        // ends the text. Item.line stays 1 because the break is not "\n".
        let items = Todos.find("abc\u{2028}TODO: x", language: "plain")
        #expect(items.map(\.tag) == ["TODO"])
        #expect(items.map(\.line) == [1])
        #expect(items.map(\.text) == ["x"])
        #expect(items.map(\.range) == [NSRange(location: 4, length: 4)])
    }

    @Test func astra435ParagraphSeparator_FIX() {
        // FIX: U+2029 is a line break for the comment-lead check. The TODO
        // ends the text. Item.line stays 1 because the break is not "\n".
        let items = Todos.find("abc\u{2029}TODO: x", language: "plain")
        #expect(items.map(\.tag) == ["TODO"])
        #expect(items.map(\.line) == [1])
        #expect(items.map(\.text) == ["x"])
        #expect(items.map(\.range) == [NSRange(location: 4, length: 4)])
    }

    @Test func astra435NEL_FIX() {
        // FIX: NEL (U+0085) is a line break for the comment-lead check. The
        // TODO ends the text. Item.line stays 1 because the break is not "\n".
        let items = Todos.find("abc\u{85}TODO: x", language: "plain")
        #expect(items.map(\.tag) == ["TODO"])
        #expect(items.map(\.line) == [1])
        #expect(items.map(\.text) == ["x"])
        #expect(items.map(\.range) == [NSRange(location: 4, length: 4)])
    }

    @Test func astra435MixedTerminators_FIX() {
        // FIX: CR, U+2028, U+2029, CRLF and NEL each start a line for the
        // lead check. Only the LF inside CRLF adds to Item.line, so the
        // last two tags are line 2. Offsets: TODO 0, FIXME 8, HACK 17,
        // XXX 25, TODO 33, FIXME 41.
        let text = "TODO: a\rFIXME: b\u{2028}HACK: c\u{2029}XXX: d\r\nTODO: e\u{85}FIXME: f"
        let items = Todos.find(text, language: "plain")
        #expect(items.map(\.tag) == ["TODO", "FIXME", "HACK", "XXX", "TODO", "FIXME"])
        #expect(items.map(\.line) == [1, 1, 1, 1, 2, 2])
        #expect(items.map(\.text) == ["a", "b", "c", "d", "e", "f"])
        #expect(items.map(\.range) == [
            NSRange(location: 0, length: 4),
            NSRange(location: 8, length: 5),
            NSRange(location: 17, length: 4),
            NSRange(location: 25, length: 3),
            NSRange(location: 33, length: 4),
            NSRange(location: 41, length: 5),
        ])
    }

    @Test func astra435JSONCommentOnThePreviousLine_FIX() {
        // FIX: JSON has no CodeMask (CodeMask.make's switch returns nil),
        // and it is not prose and not in the bare-line allow list, so a tag
        // with an empty lead is dropped. "//" then CR matches commentLead
        // today because \s eats the CR and lineStart never moved, so the
        // bare TODO is kept. A "//" on the tag's own line stays a lead.
        let items = Todos.find("//\rTODO: bare\r// TODO: real", language: "json")
        #expect(items.map(\.tag) == ["TODO"])
        #expect(items.map(\.line) == [1])
        #expect(items.map(\.text) == ["real"])
        #expect(items.map(\.range) == [NSRange(location: 17, length: 4)])
    }

    @Test func astra435LF_GUARD() {
        // GUARD: "\n" already starts a line, and Item.line counts that "\n".
        let items = Todos.find("TODO: one\nFIXME: two", language: "plain")
        #expect(items.map(\.tag) == ["TODO", "FIXME"])
        #expect(items.map(\.line) == [1, 2])
        #expect(items.map(\.text) == ["one", "two"])
        #expect(items.map(\.range) == [NSRange(location: 0, length: 4), NSRange(location: 10, length: 5)])
    }

    @Test func astra435CRLF_GUARD() {
        // GUARD: CRLF is one break. The LF is the only "\n", so the second
        // tag is line 2, the same as a lone LF.
        let items = Todos.find("TODO: one\r\nFIXME: two", language: "plain")
        #expect(items.map(\.tag) == ["TODO", "FIXME"])
        #expect(items.map(\.line) == [1, 2])
        #expect(items.map(\.text) == ["one", "two"])
        #expect(items.map(\.range) == [NSRange(location: 0, length: 4), NSRange(location: 11, length: 5)])
    }

    @Test func astra435MidSentenceAfterSeparator_GUARD() {
        // GUARD: a TODO in the middle of a sentence is not a line start and
        // has no comment lead, on this side of U+2028 or the other.
        let items = Todos.find("abc\u{2028}see the TODO here", language: "plain")
        #expect(items.isEmpty)
    }

    @Test func astra435CommentOnTheSameLine_GUARD() {
        // GUARD: "//" on the same line as the tag is a comment lead. The
        // lead regex does not need the marker at lineStart, so this is
        // found before the line-start fix too.
        let items = Todos.find("abc\u{2028}// TODO x", language: "plain")
        #expect(items.map(\.tag) == ["TODO"])
        #expect(items.map(\.line) == [1])
        #expect(items.map(\.text) == ["x"])
        #expect(items.map(\.range) == [NSRange(location: 7, length: 4)])
    }
}
