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
