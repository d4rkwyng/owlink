import Foundation
import Testing
@testable import CedricCore

@Suite struct SpellStepTests {
    /// Every occurrence of the words in `typos`, as a checker would flag them.
    func flagged(_ text: NSString, _ typos: Set<String>, in chunk: NSRange) -> [SpellStepItem] {
        var out: [SpellStepItem] = []
        let re = try! NSRegularExpression(pattern: "[A-Za-z]+")
        for m in re.matches(in: text as String, range: chunk) {
            let w = text.substring(with: m.range)
            if typos.contains(w) { out.append(SpellStepItem(range: m.range, word: w)) }
        }
        return out
    }

    /// Scans every chunk (as the app does in idle turns).
    func scanAll(_ s: inout SpellStepper, _ text: NSString, _ typos: Set<String>) {
        while let c = s.nextChunk() { s.add(flagged(text, typos, in: c)) }
    }

    func apply(_ edits: [SpellStepEdit], to text: NSMutableString) {
        for e in edits { text.replaceCharacters(in: e.range, with: e.replacement) }
    }

    @Test func wordsInOrderFromTheCaretThenWrap() {
        let text = "one tpyo two mispeled three wrod four" as NSString
        // Caret inside "two": its start is the anchor.
        var s = SpellStepper(text: text, caret: text.range(of: "two").location + 1, chunkLength: 16)
        #expect(s.anchor == text.range(of: "two").location)
        #expect(s.unscanned.count > 1) // chunked
        scanAll(&s, text, ["tpyo", "mispeled", "wrod"])
        var seen: [String] = []
        while let w = s.advance() { seen.append(w.word); s.skip() }
        #expect(seen == ["mispeled", "wrod", "tpyo"])
        #expect(s.isFinished)
        #expect(s.visited == 3)
    }

    /// astra-278: Change All went on changing words found after the text
    /// had become read-only. They wait to be shown instead.
    @Test func changeAllStopsWhenTheTextBecomesReadOnly() {
        let text = "wrod one wrod two wrod three" as NSString
        var s = SpellStepper(text: text, caret: 0, chunkLength: 16)
        s.add(flagged(text, ["wrod"], in: s.nextChunk() ?? NSRange()))
        #expect(s.advance()?.word == "wrod")
        let changed = NSMutableString(string: text)
        apply(s.changeAll(to: "word"), to: changed)
        let done = s.changed
        while let c = s.nextChunk() {
            #expect(s.add(flagged(changed, ["wrod"], in: c), canChange: false).isEmpty)
        }
        #expect(s.changed == done)
        let next = s.advance()
        #expect(next?.word == "wrod")
        #expect(next.map { changed.substring(with: $0.range) } == "wrod")
    }

    /// astra-413: a pass over a selection, widened to whole words.
    @Test func aSelectionPassScansOnlyTheSelection() {
        let text = "tpyo one tpyo two tpyo three" as NSString
        let sel = NSRange(location: 11, length: 9) // "yo two tp"
        var s = SpellStepper(text: text, selection: sel, chunkLength: 16)
        #expect(s.anchor == 9)
        #expect(s.unscanned.reduce(0) { $0 + $1.length } == ("tpyo two tpyo" as NSString).length)
        scanAll(&s, text, ["tpyo"])
        s.advance()
        let edits = s.changeAll(to: "typo")
        let out = NSMutableString(string: text)
        apply(edits, to: out)
        #expect(out as String == "tpyo one typo two typo three")
        #expect(s.isFinished)
    }

    @Test func chunksCoverTheTextAtWordBoundaries() {
        let text = String(repeating: "alpha beta gamma\n", count: 40) as NSString
        let chunks = SpellStepper.chunks(text, from: 0, to: text.length, chunkLength: 100)
        #expect(chunks.first?.location == 0)
        #expect(chunks.map(\.length).reduce(0, +) == text.length)
        for (a, b) in zip(chunks, chunks.dropFirst()) { #expect(NSMaxRange(a) == b.location) }
        // Each ends after a newline (or at the end).
        for c in chunks.dropLast() { #expect(text.character(at: NSMaxRange(c) - 1) == 10) }
        // A long line without newlines: cut at spaces.
        let long = String(repeating: "word ", count: 100) as NSString
        for c in SpellStepper.chunks(long, from: 0, to: long.length, chunkLength: 64).dropLast() {
            #expect(long.character(at: NSMaxRange(c) - 1) == 32)
            #expect(c.length <= 64)
        }
    }

    @Test func progressCountsAndKnowsWhenTheScanIsDone() {
        let text = "tpyo and tpyo and wrod" as NSString
        var s = SpellStepper(text: text, caret: 0, chunkLength: 16)
        if let c = s.nextChunk() { s.add(flagged(text, ["tpyo", "wrod"], in: c)) }
        s.advance()
        #expect(s.progress.index == 1)
        #expect(!s.progress.final)
        scanAll(&s, text, ["tpyo", "wrod"])
        #expect(s.progress == (1, 3, true))
        s.skip(); s.advance()
        #expect(s.progress == (2, 3, true))
    }

    @Test func ignoreAllPassesEveryOccurrenceIncludingLaterChunks() {
        let text = "tpyo wrod tpyo\nmore text here tpyo wrod" as NSString
        var s = SpellStepper(text: text, caret: 0, chunkLength: 16)
        if let c = s.nextChunk() { s.add(flagged(text, ["tpyo", "wrod"], in: c)) }
        #expect(s.advance()?.word == "tpyo")
        s.ignoreAll()
        scanAll(&s, text, ["tpyo", "wrod"]) // the later "tpyo" is never queued
        var seen: [String] = []
        while let w = s.advance() { seen.append(w.word); s.skip() }
        #expect(seen == ["wrod", "wrod"])
        #expect(s.visited == 4) // both early tpyos, then the two wrods
    }

    @Test func changeShiftsTheWordsAfterIt() {
        let text = NSMutableString(string: "a tpyo b wrod c")
        var s = SpellStepper(text: text, caret: 0)
        scanAll(&s, text, ["tpyo", "wrod"])
        s.advance()
        let e = s.change(to: "typo-fixed")!
        #expect(e == SpellStepEdit(range: NSRange(location: 2, length: 4), replacement: "typo-fixed"))
        apply([e], to: text)
        let next = s.advance()!
        #expect(text.substring(with: next.range) == "wrod")
        #expect(s.changed == 1)
    }

    @Test func changeAllGivesEditsLastFirstAndCorrectOffsets() {
        let text = NSMutableString(string: "teh cat, wrod, teh dog, teh end, wrod")
        var s = SpellStepper(text: text, caret: 0)
        scanAll(&s, text, ["teh", "wrod"])
        #expect(s.advance()?.word == "teh")
        let edits = s.changeAll(to: "the")
        #expect(edits.count == 3)
        #expect(edits.map(\.range.location) == edits.map(\.range.location).sorted(by: >))
        apply(edits, to: text)
        #expect(text as String == "the cat, wrod, the dog, the end, wrod")
        // The remaining words still point at "wrod" after the edits.
        while let w = s.advance() { #expect(text.substring(with: w.range) == "wrod"); s.skip() }
        #expect(s.changed == 3)
    }

    @Test func changeAllReachesWordsFoundLater() {
        let text = NSMutableString(string: "teh one\nteh two\nanother line\nteh three\n")
        var s = SpellStepper(text: text, caret: 0, chunkLength: 16)
        if let c = s.nextChunk() { s.add(flagged(text, ["teh"], in: c)) }
        s.advance()
        apply(s.changeAll(to: "the"), to: text)
        while let c = s.nextChunk() { apply(s.add(flagged(text, ["teh"], in: c)), to: text) }
        #expect(text as String == "the one\nthe two\nanother line\nthe three\n")
        #expect(s.isFinished)
        #expect(s.changed == 3)
    }

    @Test func userEditsMoveOrDropWordsAndChunks() {
        let text = NSMutableString(string: "tpyo one wrod two mispeled\nlast line tpyo")
        var s = SpellStepper(text: text, caret: 0, chunkLength: 16)
        if let c = s.nextChunk() { s.add(flagged(text, ["tpyo", "wrod", "mispeled"], in: c)) }
        s.advance() // tpyo at 0
        // The user types "XX" at the start: everything moves by 2, including chunks.
        let before = s.unscanned
        text.insert("XX", at: 0)
        s.textEdited(NSRange(location: 0, length: 0), newLength: 2)
        #expect(s.current?.range.location == 2)
        #expect(s.unscanned.map(\.location) == before.map { $0.location + 2 })
        // The user deletes "wrod": it is dropped, not shown.
        let w = text.range(of: "wrod")
        text.deleteCharacters(in: w)
        s.textEdited(w, newLength: 0)
        while let c = s.nextChunk() { s.add(flagged(text, ["tpyo", "wrod", "mispeled"], in: c)) }
        s.skip()
        var seen: [String] = []
        while let i = s.advance() { #expect(text.substring(with: i.range) == i.word); seen.append(i.word); s.skip() }
        #expect(seen == ["mispeled", "tpyo"])
    }

    @Test func editingTheCurrentWordDropsIt() {
        let text = NSMutableString(string: "tpyo wrod")
        var s = SpellStepper(text: text, caret: 0)
        scanAll(&s, text, ["tpyo", "wrod"])
        s.advance()
        text.replaceCharacters(in: NSRange(location: 0, length: 4), with: "typo")
        s.textEdited(NSRange(location: 0, length: 4), newLength: 4)
        #expect(s.current == nil)
        #expect(s.advance()?.word == "wrod")
    }

    /// astra-412: every word found looked through all the words found before it.
    @Test func manyTyposAreAddedQuickly() {
        let n = 60_000
        var s = SpellStepper(anchor: 0, chunks: [])
        let items = (0..<n).map { SpellStepItem(range: NSRange(location: $0 * 5, length: 4), word: "tpyo") }
        let start = ContinuousClock.now
        s.add(items)
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(s.pending == items)
        // Found again, and out of order: once each, in order.
        s.add([items[n - 1], items[0], items[7]])
        #expect(s.pending.count == n)
        s.add([SpellStepItem(range: NSRange(location: 11, length: 2), word: "xx")])
        #expect(s.pending[3].word == "xx")
    }

    /// astra-417: another language, so other parts of the text are checked: what is left is looked through again.
    @Test func rescanLooksAgainFromTheWordShown() {
        let text = "one tpyo two mispeled three wrod four" as NSString
        let typos: Set = ["tpyo", "mispeled", "wrod"]
        var s = SpellStepper(text: text, caret: text.range(of: "two").location, chunkLength: 16)
        scanAll(&s, text, typos)
        #expect(s.advance()?.word == "mispeled")
        s.skip()
        #expect(s.advance()?.word == "wrod")
        // Now only "tpyo" and "four" are flagged; the skipped word isn't offered again.
        s.rescan(text, chunkLength: 16)
        #expect(s.current == nil && s.pending.isEmpty && !s.scanComplete)
        scanAll(&s, text, ["tpyo", "four", "mispeled"])
        #expect(s.pending.map(\.word) == ["four", "tpyo"])
        // After the wrap: only what is left before the start.
        #expect(s.advance()?.word == "four")
        s.skip()
        #expect(s.advance()?.word == "tpyo")
        s.rescan(text, chunkLength: 16)
        scanAll(&s, text, typos.union(["one", "two"]))
        #expect(s.pending.map(\.word) == ["tpyo"])
        // A finished pass starts over.
        _ = s.advance(); s.skip()
        #expect(s.isFinished)
        s.rescan(text, chunkLength: 16)
        scanAll(&s, text, typos)
        #expect(s.pending.map(\.word) == ["mispeled", "wrod", "tpyo"])
    }

    @Test func rescanStaysInTheSelectionAndStopsChangeAll() throws {
        let text = NSMutableString(string: "tpyo a tpyo b wrod c tpyo d tpyo")
        // "tpyo b wrod c tpyo": the first one changed to a longer word moves the end.
        var s = SpellStepper(text: text, selection: NSRange(location: 7, length: 18))
        scanAll(&s, text, ["tpyo", "wrod"])
        #expect(s.advance()?.range.location == 7)
        let change = s.change(to: "typographical")
        apply([try #require(change)], to: text)
        s.textEdited(NSRange(location: 0, length: 0), newLength: 2)
        text.insert("x ", at: 0)
        #expect(s.advance()?.word == "wrod")
        s.rescan(text)
        scanAll(&s, text, ["tpyo", "wrod"])
        #expect(s.pending.map(\.word) == ["wrod", "tpyo"], "nothing before or after the selection")
        #expect(s.advance()?.word == "wrod")
        apply(s.changeAll(to: "word"), to: text)
        s.rescan(text)
        #expect(s.changeAll.isEmpty)
        #expect(s.add([SpellStepItem(range: text.range(of: "word"), word: "wrod")]).isEmpty)
    }

    @Test func emptyAndNoTypos() {
        var s = SpellStepper(text: "" as NSString, caret: 0)
        #expect(s.isFinished)
        #expect(s.advance() == nil)
        var t = SpellStepper(text: "all fine here" as NSString, caret: 5)
        scanAll(&t, "all fine here", [])
        #expect(t.isFinished)
        #expect(t.progress == (0, 0, true))
    }

    @Test func linksAndPathsAreRecognised() {
        let text = "see https://exmple.com/pth and /usr/lcal/bin or me@exmple.org but tpyo" as NSString
        #expect(SpellScope.isInLinkOrPath(text, at: text.range(of: "exmple")))
        #expect(SpellScope.isInLinkOrPath(text, at: text.range(of: "lcal")))
        #expect(SpellScope.isInLinkOrPath(text, at: text.range(of: "exmple.org")))
        #expect(!SpellScope.isInLinkOrPath(text, at: text.range(of: "tpyo")))
    }
}
