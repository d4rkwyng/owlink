import Foundation
import Testing
@testable import CedricCore

/// astra-526: the regex Replace template. `$0`...`$9` are groups, a
/// backslash before `$` or `\` is an escape, any other backslash is kept
/// as typed, and a group the pattern doesn't have is refused. One Core
/// function (`FindEngine.replacement`) serves the editor and Replace in Files.
@Suite struct ReplaceTemplateTests {
    func rx(_ pattern: String) throws -> NSRegularExpression {
        try FindEngine.regex(pattern, FindOptions(regex: true, caseSensitive: true))
    }

    /// Replace All of `pattern` in `text` by `template`, as the editor does.
    func run(_ text: String, _ pattern: String, _ template: String) throws -> String {
        try FindEngine.replaceAll(in: text, pattern: pattern, with: template, options: FindOptions(regex: true, caseSensitive: true)).0
    }

    func dir() throws -> URL {
        let d = tempDir()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.resolvingSymlinksInPath()
    }

    // MARK: FIX

    @Test func rifBackslashWordInReplacementStaysAsTyped() throws {
        #expect(try run("path: X", "X", #"C:\new"#) == #"path: C:\new"#)
    }

    @Test func rifBackslashDigitInReplacementStaysAsTyped() throws {
        #expect(try run("ab", "(a)b", #"\1"#) == #"\1"#)
        #expect(try run("ab", "(a)b", #"\1 $1"#) == #"\1 a"#)
    }

    @Test func rifGroupAboveThePatternsCountIsRefused() throws {
        #expect(FindEngine.templateError("$3", groupCount: 2) == "$3 but the pattern has 2 groups (type \\$3 for a literal)")
        #expect(FindEngine.templateError("x $1 $2", groupCount: 1)?.hasPrefix("$2 but the pattern has 1 group") == true)
        #expect(FindEngine.templateError("$1", groupCount: 1) == nil)
        #expect(FindEngine.templateError(#"\$3"#, groupCount: 0) == nil, "an escaped dollar is not a group")
    }

    /// The editor's Replace and Replace All call this with the find and replace
    /// fields before touching the text; a non-nil answer refuses them.
    @Test func rifEditorReplaceIsRefusedForAMissingGroup() throws {
        let on = FindOptions(regex: true, caseSensitive: true)
        #expect(FindEngine.templateError("$2", pattern: "(a)b", options: on) != nil)
        #expect(FindEngine.templateError("$0 $1", pattern: "(a)b", options: on) == nil)
        #expect(FindEngine.templateError("$2", pattern: "(a)b", options: FindOptions(regex: false, caseSensitive: true)) == nil, "plain-text search: the template is literal")
    }

    @Test func rifReplaceInFilesWritesABackslashTemplateToDisk() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let f = root.appendingPathComponent("a.txt")
        try Data("path: X\nsecond X\n".utf8).write(to: f)
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let q = ReplaceQuery(query: "X", template: #"C:\new"#, regex: true, caseSensitive: true)
        let cands = [FileReplace.Candidate(url: f, relativePath: "a.txt", searchStamp: DiskStamp.of(f))]
        let plan = try FileReplace.plan(q, root: root, candidates: cands)
        let report = FileReplace.apply(plan.files, query: q, root: root, store: store)
        #expect(report.written.count == 1 && report.replacements == 2)
        #expect(try Data(contentsOf: f) == Data("path: C:\\new\nsecond C:\\new\n".utf8))
    }

    @Test func rifReplaceInFilesRefusesAMissingGroupAndTouchesNoFile() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = Data("key=value\n".utf8)
        let f = root.appendingPathComponent("b.txt")
        try original.write(to: f)
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let q = ReplaceQuery(query: "(key)=value", template: "$3", regex: true, caseSensitive: true)
        let cands = [FileReplace.Candidate(url: f, relativePath: "b.txt", searchStamp: DiskStamp.of(f))]
        #expect(throws: FindEngine.FindError.badTemplate("$3 but the pattern has 1 group (type \\$3 for a literal)")) {
            _ = try FileReplace.plan(q, root: root, candidates: cands)
        }
        // Even a plan built another way cannot be applied.
        let sneaky = ReplaceQuery(query: "(key)=value", template: "ok", regex: true, caseSensitive: true)
        let plan = try FileReplace.plan(sneaky, root: root, candidates: cands)
        let report = FileReplace.apply(plan.files, query: q, root: root, store: store)
        #expect(report.written.isEmpty && report.operation == nil)
        #expect(try Data(contentsOf: f) == original)
    }

    // MARK: GUARD

    /// Adversarial review of rif4: a combining mark after the digit made
    /// `3` and the accent one Character, so the group went unseen.
    @Test func rifACombiningMarkAfterTheDigitStillMakesItAGroup() throws {
        #expect(FindEngine.templateError("$3\u{301}", groupCount: 1) != nil, "group 3 doesn't exist")
        #expect(try run("a", "(a)", "$1\u{301}") == "a\u{301}")
    }

    /// Adversarial review of rif4: single Replace re-checks the selected match
    /// with a lookahead that must see past the selection, as Find did.
    @Test func rifSingleReplaceKeepsALookaheadsCapture() throws {
        let text = "cats" as NSString
        let m = try #require(FindEngine.match(try rx("(cat)(?=s)|cat"), in: text, exactly: NSRange(location: 0, length: 3)))
        #expect(m.range(at: 1) == NSRange(location: 0, length: 3))
    }

    /// astra-09: single Replace re-checks the selection in its place in the whole text, so a lookbehind sees
    /// the text before the selection (`.anchored` with `.withTransparentBounds`, Find.swift:59).
    @Test func rifSingleReplaceSeesALookbehindBeforeTheSelection() throws {
        let re = try rx("(?<=a)b")
        let text = "ab cb" as NSString
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 1, length: 1))?.range == NSRange(location: 1, length: 1))
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 4, length: 1)) == nil, "the b after c is not a match")
    }

    /// astra-09: `^` is decided by the whole text, not the selection's edge: a selection mid-line is not a `^` match.
    @Test func rifSingleReplaceHonoursACaretAnchorInTheWholeText() throws {
        let re = try rx("^a")
        let text = "ab\nxa\na" as NSString
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 0, length: 1))?.range == NSRange(location: 0, length: 1))
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 4, length: 1)) == nil, "a mid-line `a` is not at a line start")
        #expect(FindEngine.match(re, in: text, exactly: NSRange(location: 6, length: 1))?.range == NSRange(location: 6, length: 1))
    }

    /// astra-09: Replace All with a lookbehind and with `^` (anchorsMatchLines) replaces only the real matches.
    @Test func rifReplaceAllHonoursALookbehindAndALineStartAnchor() throws {
        #expect(try run("ab cb ab", "(?<=a)b", "X") == "aX cb aX")
        #expect(try run("ab\nxa\na", "^a", "Y") == "Yb\nxa\nY")
    }

    // MARK: Go to Line column (astra-118)

    /// GUARD (pins today's behaviour): Go to Line's column is a UTF-16 offset in the line, as the editor computes it
    /// (`contentRange(ofLine:)` plus `OneBased.index(column, count: length + 1)`, EditorWindowController.swift:1937-1939):
    /// 1:3 lands after a leading emoji (2 units); 1:2 is the offset between its surrogates (not snapped). Mirrors
    /// the call in CedricApp, which SwiftPM cannot reach.
    @Test func goToLineColumnIsAUTF16OffsetInTheLine() {
        let text = "x\n\u{1F600}abc\nlast" as NSString
        let idx = LineIndex(text)
        func loc(_ line: Int, _ col: Int) -> Int {
            let r = idx.contentRange(ofLine: OneBased.index(line, count: idx.lineCount))
            return r.location + OneBased.index(col, count: r.length + 1)
        }
        #expect(loc(2, 1) == 2)
        #expect(loc(2, 2) == 3, "between the emoji's surrogates")
        #expect(loc(2, 3) == 4, "after the emoji")
        #expect(loc(2, 4) == 5)
        #expect(loc(2, 99) == 7, "past the end clamps to the line end")
    }

    @Test func rifGroupOneStillInsertsGroupOne() throws {
        #expect(try run("ab cd", "(\\w)(\\w)", "$2$1") == "ba dc")
        #expect(try run("ab", "(a)b", "[$0|$1]") == "[ab|a]")
    }

    @Test func rifEscapedDollarGivesADollar() throws {
        #expect(try run("ab", "(a)b", #"\$1"#) == "$1")
        #expect(try run("ab", "(a)b", #"\$"#) == "$")
    }

    @Test func rifEscapedBackslashGivesOneBackslash() throws {
        #expect(try run("ab", "(a)b", #"a\\b"#) == #"a\b"#)
        #expect(try run("ab", "(a)b", #"\\$1"#) == #"\a"#)
    }

    @Test func rifDollarBeforeANonDigitIsLiteral() throws {
        #expect(try run("ab", "(a)b", "$x ${n} $ y") == "$x ${n} $ y")
    }

    @Test func rifTrailingDollarIsLiteral() throws {
        #expect(try run("ab", "(a)b", "cost$") == "cost$")
    }

    @Test func rifTwoDigitGroupIsGroupOneThenADigit() throws {
        #expect(try run("ab", "(a)b", "$10") == "a0")
    }
}
