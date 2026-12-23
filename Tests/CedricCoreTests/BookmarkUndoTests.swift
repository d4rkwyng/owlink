import Foundation
import Testing
@testable import CedricCore

/// Bookmarks through edits and their undo (astra-837). The editor moves them
/// by line counts (`adjust`) on every change, undo included; what that can't
/// bring back is kept with the undo step (`Bookmarks.lost`). `Editor` does
/// what the app's storageEdited, bookmarksWillChange and replaceAsOneStep do;
/// the `wired` test reads the app's source (not linkable from tests).
@Suite struct BookmarkUndoTests {
    struct Editor {
        var text: NSString
        var index: LineIndex
        var marks: Bookmarks
        var undoes: [(back: [(NSRange, String)], lost: Bookmarks.Lost?)] = []

        init(_ text: String, _ marks: [Int]) {
            self.text = text as NSString
            index = LineIndex(self.text)
            self.marks = Bookmarks(marks)
        }

        private mutating func change(_ r: NSRange, _ s: String) {
            let a = index.line(containing: r.location), b = index.line(containing: NSMaxRange(r))
            let whole = index.starts[a] == r.location && index.starts[b] == NSMaxRange(r)
            let lines = index.lineCount
            text = text.replacingCharacters(in: r, with: s) as NSString
            index.replace(r, newLength: (s as NSString).length, in: text)
            marks.adjust(firstLine: a, removed: b - a, inserted: index.lineCount - lines + b - a, wholeLines: whole)
        }

        /// One undo step, `edits` in the text before it, made last to first.
        mutating func edit(_ edits: [(range: NSRange, with: String)]) {
            let lost = marks.lost(byReplacing: edits, lines: index)
            var back: [(NSRange, String)] = []
            for e in edits.sorted(by: { $0.range.location > $1.range.location }) {
                back.append((NSRange(location: e.range.location, length: (e.with as NSString).length), text.substring(with: e.range)))
                change(e.range, e.with)
            }
            undoes.append((back.reversed(), lost))
        }

        mutating func undo() {
            let step = undoes.removeLast()
            for (r, s) in step.back { change(r, s) }
            step.lost?.giveBack(to: &marks)
        }
    }

    static let text = "zero\none\ntwo\nthree\nfour\nfive\n"

    /// Edits `text` with bookmarks `marks`: the lines after it, and after Undo.
    func through(_ marks: [Int], _ range: NSRange, _ s: String) -> (after: [Int], undone: [Int]) {
        var e = Editor(Self.text, marks)
        e.edit([(range, s)])
        let after = e.marks.lines
        e.undo()
        #expect(e.text as String == Self.text)
        return (after, e.marks.lines)
    }

    // MARK: FIX

    /// ⌫ at the start of line 2: one line now, two again after Undo.
    @Test func undoOfAJoinGivesBothBookmarksBack_FIX837() {
        let r = through([1, 2, 4], NSRange(location: 8, length: 1), "")
        #expect(r.after == [1, 3])
        #expect(r.undone == [1, 2, 4])
        // Only the lower line had one: it doesn't stay on the upper.
        #expect(through([2], NSRange(location: 8, length: 1), "").undone == [2])
    }

    /// From inside line 1 to inside line 4, typed over, and whole lines deleted.
    @Test func undoOfAMultiLineEditGivesThemAllBack_FIX837() {
        let over = through([1, 2, 3, 5], NSRange(location: 6, length: 15), "x")
        #expect(over.undone == [1, 2, 3, 5])
        let deleted = through([1, 2, 3], NSRange(location: 5, length: 8), "")
        #expect(deleted.after == [1], "deleting bookmarked lines still drops their bookmarks")
        #expect(deleted.undone == [1, 2, 3])
    }

    /// The same at several carets in one step.
    @Test func undoOfJoinsAtTwoCaretsGivesThemBack_FIX837() {
        var e = Editor(Self.text, [1, 2, 4, 5])
        e.edit([(NSRange(location: 8, length: 1), ""), (NSRange(location: 23, length: 1), "")])
        #expect(e.marks.lines == [1, 3])
        e.undo()
        #expect(e.text as String == Self.text && e.marks.lines == [1, 2, 4, 5])
    }

    /// The owl's Fix it, Find's Replace and Reload go through the paths that
    /// keep bookmarks, and every other change is asked before it is made.
    @Test func wiredInTheApp_FIX837() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func body(_ file: String, _ from: String, _ to: String) throws -> String {
            let s = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/\(file)"), encoding: .utf8)
            let a = try #require(s.range(of: from))
            let b = try #require(s.range(of: to, range: a.upperBound..<s.endIndex))
            return String(s[a.upperBound..<b.lowerBound])
        }
        let fix = try body("Owl/OwlController.swift", "func applyPresented() -> Bool {", "// MARK: Popover")
        #expect(fix.contains("applyFixes(") && !fix.contains("replaceCharacters("))
        let fixes = try body("EditingFeatures.swift", "func applyFixes(", "func replaceAsOneStep(")
        #expect(fixes.contains("return replaceAsOneStep("), "applyFixes is that path, with the line endings kept")
        let replace = try body("EditorWindowController.swift", "private func replaceSelectionAndStep() {", "private func replaceAll() {")
        #expect(replace.contains("replaceAsOneStep(") && !replace.contains("replaceCharacters("))
        let reload = try body("EditorWindowController.swift", "func reloadFromDisk() -> Bool {", "replaced else")
        #expect(reload.contains("bookmarks.replacing("))
        #expect(try body("EditorWindowController.swift", "textView.beforeChange = {", "postsBoundsChanged").contains("bookmarksWillChange("))
    }

    // MARK: GUARD

    /// The fix over several lines itself: every bookmark on its own line.
    @Test func aFixOverSeveralLinesKeepsThem_GUARD837() {
        let before = "one  \ntwo  \nthree  \nfour\n" as NSString
        let e = OwlEdit.minimal(in: before, range: NSRange(location: 0, length: 20), replacement: "one\ntwo\nthree\n")
        let kept = Bookmarks([0, 1, 2]).replacing(e.range, with: e.replacement, in: before, firstLine: 0)
        #expect(kept.lines == [0, 1, 2])
        // Formatting one-line JSON into several: the line above keeps its own.
        #expect(Bookmarks([0]).replacing(NSRange(location: 2, length: 7), with: "{\n  \"a\": 1\n}", in: "x\n{\"a\":1}", firstLine: 1).lines == [0])
    }

    /// Typing, Return and edits inside a line leave nothing to keep, so they
    /// start no undo step of their own.
    @Test func ordinaryTypingLosesNothing_GUARD837() {
        let m = Bookmarks([1, 2, 4]), index = LineIndex(Self.text as NSString)
        func lost(_ at: Int, _ n: Int, _ s: String) -> Bookmarks.Lost? { m.lost(byReplacing: [(NSRange(location: at, length: n), s)], lines: index) }
        #expect(lost(6, 0, "x") == nil)
        #expect(lost(6, 1, "") == nil)
        #expect(lost(6, 0, "\n") == nil)
        #expect(lost(5, 0, "\n") == nil)
        #expect(lost(5, 0, "a\nb") == nil)
        #expect(lost(5, 0, "a\nb\n") == nil)
        // Joining lines nobody marked.
        #expect(Bookmarks([0, 5]).lost(byReplacing: [(NSRange(location: 12, length: 1), "")], lines: index) == nil)
    }

    /// Bookmarks changed between the edit and its undo stay as changed.
    @Test func undoLeavesOtherBookmarksAlone_GUARD837() {
        var e = Editor(Self.text, [1, 2])
        e.edit([(NSRange(location: 8, length: 1), "")])
        e.marks.toggle(0)
        e.marks.toggle(3)
        e.undo()
        #expect(e.marks.lines.contains(0) && e.marks.lines.contains(4))
    }
}
