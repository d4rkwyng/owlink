import Foundation
import Testing
@testable import CedricCore

/// Edit validation (0.5.3): the proposal applied to a copy of the document,
/// then parsed and checked. Hard problems turn Apply off; warnings don't.
/// Only what the edit adds counts.
@Suite struct OwlEditValidationTests {
    static let inventory = """
    import Foundation

    struct Item {
        let name: String
        var count: Int
    }

    final class Inventory {
        private var items: [String: Item] = [:]

        func add(_ name: String, count: Int) {
            if var existing = items[name] {
                existing.count += count
                items[name] = existing
            } else {
                items[name] = Item(name: name, count: count)
            }
        }

        // BUG: removes even when count would go negative
        func remove(_ name: String, count: Int) {
            items[name]!.count -= count
        }

        func total() -> Int {
            var t = 0
            for (_, i) in items { t += i.count }
            return t
        }
    }

    """

    static let appJS = """
    const express = require('express');
    const app = express();

    function debounce(fn, ms) {
      let t;
      return (...args) => {
        clearTimeout(t);
        t = setTimeout(() => fn(...args), ms);
      };
    }

    app.get('/user/:id', async (req, res) => {
      const user = await db.find(req.params.id);
      res.send('<h1>' + user.name + '</h1>');   // FIXME: XSS
    });

    for (var i = 0; i < 3; i++) {
      setTimeout(() => console.log(i), 10);
    }

    app.listen(3000);

    """

    static let readonlyMD = """
    # Read-only

    This file is read-only. Try editing it.

    """

    static let brokenJSON = """
    {
      "name": "demo",
      "items": [1, 2, 3,],
      "ok": true
    }

    """

    static func check(_ text: String, _ language: String, _ fileName: String, find: String, replace: String) throws -> OwlEditProposal {
        let s = OwlDocumentSnapshot(text: text, generation: 1, fileName: fileName, language: language)
        var p = try OwlEditProposal.anchored(find: find, replace: replace, in: s).get()
        p.check = OwlEditValidation.validate(p, in: s, script: nil)
        return p
    }

    // MARK: inventory.swift

    @Test func swiftLetMutationIsAWarningWithApplyOn() throws {
        let p = try Self.check(Self.inventory, "swift", "inventory.swift", find: "items[name]!.count -= count",
                               replace: "guard let item = items[name] else { return };\nif item.count < count { return }\nitem.count -= count")
        #expect(!p.check.failsValidation)
        #expect(p.check.warnings.map(\.check) == [.swiftLetMutation])
        let w = try #require(p.check.warningText)
        #expect(w.contains("`item` is a `let`") && w.contains("if it’s a struct this won’t build"))
        #expect(w.contains("`items[name]?.count -= …`"))
        #expect(p.check.warnings.first?.line == 24)
        let text = Self.inventory as NSString
        #expect(p.canApply(text: text, generation: 1))
        #expect(p.state(text: text, generation: 1) == .ready(text.range(of: "items[name]!.count -= count")))
    }

    @Test func droppingABraceFailsTheBracketCheck() throws {
        let p = try Self.check(Self.inventory, "swift", "inventory.swift", find: "items[name]!.count -= count",
                               replace: "guard let item = items[name] else { return ;\nitem.count -= count")
        #expect(p.check.hardIssue?.check == .brackets)
        #expect(p.check.failureText?.hasPrefix("Doesn’t parse: ") == true)
        #expect(!p.canApply(text: Self.inventory as NSString, generation: 1))
        guard case .failsValidation(let why) = p.state(text: Self.inventory as NSString, generation: 1) else {
            Issue.record("Apply should be off"); return
        }
        #expect(why.hasPrefix("Doesn’t parse"))
        // The refresh the panel runs agrees.
        #expect(OwlEditProposal.refresh([p], text: Self.inventory as NSString, generation: 1, readOnly: false).states
                == [.failsValidation(why)])
    }

    /// Apply Anyway… (cedric-use-09): past the check, never past a changed text or a read-only document.
    @Test func ignoringTheCheckStillNeedsTheTextAndAWritableDocument() throws {
        let find = "items[name]!.count -= count"
        let p = try Self.check(Self.inventory, "swift", "inventory.swift", find: find,
                               replace: "guard let item = items[name] else { return ;\nitem.count -= count")
        let text = Self.inventory as NSString
        guard case .failsValidation(let why) = p.state(text: text, generation: 1) else { Issue.record("Apply should be off"); return }
        #expect(p.ignoringCheck.state(text: text, generation: 1) == .ready(text.range(of: find)))
        #expect(OwlApplyAnyway.message(why).hasPrefix(why))
        #expect(p.ignoringCheck.state(text: text, generation: 1, readOnly: true) == .readOnly)
        let changed = text.replacingOccurrences(of: "-= count", with: "-= 1") as NSString
        for q in [p, p.ignoringCheck] { #expect(q.state(text: changed, generation: 2) == .stale) }
        let twice = (Self.inventory + Self.inventory) as NSString
        for q in [p, p.ignoringCheck] { #expect(q.state(text: twice, generation: 2) == .stale) }
    }

    @Test func theCorrectFixHasNoWarning() throws {
        let p = try Self.check(Self.inventory, "swift", "inventory.swift", find: "items[name]!.count -= count",
                               replace: "guard let item = items[name], item.count >= count else { return }\n        items[name]?.count -= count")
        #expect(p.check == .clean)
        #expect(p.check.warningText == nil && p.check.failureText == nil)
    }

    @Test func ifVarAndSwiftLetIdiomsDoNotWarn() throws {
        let p = try Self.check(Self.inventory, "swift", "inventory.swift", find: "existing.count += count",
                               replace: "existing.count += max(0, count)")
        #expect(p.check == .clean)
        #expect(OwlEditValidation.swiftLetMutations(Self.inventory).isEmpty)
        let idioms = "if let x = x { print(x) }\nguard let y = y else { return }\nif let z { use(z) }\nlet w = w\nvar v = v\n"
        #expect(OwlEditValidation.ruleIssues(language: "swift", original: "a()", replacement: idioms, firstLine: 1).isEmpty)
        // Reassigning the let name itself is a warning too.
        let re = OwlEditValidation.ruleIssues(language: "swift", original: "a()", replacement: "let n = 1\nn += 2", firstLine: 1)
        #expect(re.map(\.check) == [.swiftLetMutation] && re.allSatisfy { $0.severity == .warning })
        // Deferred initialisation of a typed let is legal.
        #expect(OwlEditValidation.ruleIssues(language: "swift", original: "a()", replacement: "let n: Int\nif ok { n = 1 } else { n = 2 }",
                                             firstLine: 1).isEmpty)
        // Only what the edit adds: the same let mutation before and after isn't new.
        let same = "let item = items[k]!\nitem.count -= 1"
        #expect(OwlEditValidation.ruleIssues(language: "swift", original: same, replacement: same + "\nprint(1)", firstLine: 1).isEmpty)
    }

    // MARK: app.js (the JavaScriptCore part is in CedricAITests)

    @Test func constSelfInitIsHard() throws {
        let p = try Self.check(Self.appJS, "javascript", "app.js", find: "  setTimeout(() => console.log(i), 10);\n}",
                               replace: "  const i = i;\n  setTimeout(() => console.log(i), 10);\n}")
        #expect(p.check.hardIssue?.check == .selfInitialization)
        #expect(p.check.hardIssue?.line == 18)
        #expect(p.check.failureText?.hasPrefix("Won’t run: ") == true)
        #expect(p.check.retryFeedback?.contains("fix it and call propose_edit again") == true)
        #expect(!p.canApply(text: Self.appJS as NSString, generation: 1))
    }

    @Test func varSelfInitAndSelfAssignmentAreWarnings() {
        // Self-initialisation runs on the whole document (selfInitializationIssues).
        let v = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "x();", after: "var x = x;",
                                           original: "x();", replacement: "var x = x;", script: nil).issues
        #expect(v.map(\.severity) == [.warning] && v.first?.check == .selfInitialization)
        let a = OwlEditValidation.ruleIssues(language: "c", original: "f();", replacement: "  total = total;", firstLine: 1)
        #expect(a.map(\.check) == [.selfAssignment] && a.first?.severity == .warning)
        let py = OwlEditValidation.ruleIssues(language: "python", original: "pass", replacement: "x = x", firstLine: 1)
        #expect(py.map(\.check) == [.selfAssignment])
        // Keyword arguments, comparisons, strings and members are not self-assignment.
        for code in ["f(x=x)", "if x == x:", "s = \"x = x\"", "self.x = x", "a = b"] {
            #expect(OwlEditValidation.ruleIssues(language: "python", original: "pass", replacement: code, firstLine: 1).isEmpty, "\(code)")
        }
    }

    @Test func letLoopVariablePasses() throws {
        let p = try Self.check(Self.appJS, "javascript", "app.js", find: "for (var i = 0;", replace: "for (let i = 0;")
        #expect(p.check == .clean)
    }

    @Test func anUnclosedCallFailsTheBracketCheck() throws {
        let p = try Self.check(Self.appJS, "javascript", "app.js", find: "setTimeout(() => console.log(i), 10);",
                               replace: "setTimeout(() => console.log(i), 10;")
        #expect(p.check.hardIssue?.check == .brackets)
        // The "(" opened on line 18 meets the loop's "}" on line 19.
        #expect(p.check.hardIssue?.line == 18)
        #expect(p.check.hardIssue?.message == "“(” isn’t closed before the “}” on line 19")
    }

    @Test func bracketsInStringsAndCommentsDoNotCount() {
        #expect(OwlEditValidation.bracketProblems("let s = \"(\" // )\nf(s)\n", language: .swift).isEmpty)
        #expect(OwlEditValidation.bracketProblems("f(a]\n", language: .javascript).count == 1)
        // Already unbalanced: only getting worse fails.
        let before = "func a() {\n"
        let same = OwlEditValidation.validate(language: "swift", fileName: "a.swift", before: before, after: "func b() {\n",
                                              original: "a", replacement: "b", script: nil)
        #expect(same == .clean)
        let worse = OwlEditValidation.validate(language: "swift", fileName: "a.swift", before: before, after: "func b() {\n(\n",
                                               original: "a", replacement: "b", script: nil)
        #expect(worse.hardIssue?.check == .brackets)
        // Regex literals, template literals and triple-quoted strings, over the whole text.
        #expect(OwlEditValidation.bracketProblems("const re = /\\(/;\n", language: .javascript).isEmpty)
        #expect(OwlEditValidation.bracketProblems("const re = /[(]/;\n", language: .javascript).isEmpty)
        #expect(OwlEditValidation.bracketProblems("const s = `hello {`;\n", language: .javascript).isEmpty)
        #expect(OwlEditValidation.bracketProblems("s = \"\"\"\n( [ {\n\"\"\"\nf(s)\n", language: .python).isEmpty)
        #expect(OwlEditValidation.bracketProblems("let r = /[(]/\n", language: .swift).isEmpty)
        #expect(OwlEditValidation.bracketProblems("let r = #/[(]/#\n", language: .swift).isEmpty)
        // Interpolated code is code: its brackets count, the literal around it doesn't.
        #expect(OwlEditValidation.bracketProblems("let s = \"\\(items[0]\"\n", language: .swift).isEmpty == false)
        #expect(OwlEditValidation.bracketProblems("const t = `a ${b(}`;\n", language: .typescript).isEmpty == false)
        #expect(OwlEditValidation.bracketProblems("const t = `a ${b(c)}`;\n", language: .typescript).isEmpty)
        #expect(OwlEditValidation.bracketProblems("const t = `a ${b(c)} ) ${d[0]} [`;\n", language: .javascript).isEmpty)
        #expect(OwlEditValidation.bracketProblems("let s = \"(\\(a[0]) ]\\(f(\"x)\"))\"\n", language: .swift).isEmpty)
        #expect(OwlEditValidation.bracketProblems("let s = #\"(\\#(a[0]) ]\"#\n", language: .swift).isEmpty)
        // The lint rules' mask still blanks the interpolation; the bracket count's keeps it.
        let tpl = "const t = `a ${b(c)} )`;\n" as NSString
        #expect(CodeMask.make(tpl, language: "javascript")?.code.contains("b(c)") == false)
        #expect(CodeMask.make(tpl, language: "javascript", splitInterpolations: true)?.code.contains("{b(c)}") == true)
        #expect(CodeMask.make(tpl, language: "javascript", splitInterpolations: true)?.code.contains(")`") == false)
        // An unclosed interpolation no longer hides a closer further on.
        #expect(OwlEditValidation.bracketProblems("let s = \"\\(a\"\nf(x)\n", language: .swift).isEmpty == false)
        // Through validate: an edit adding the unclosed "[" turns Apply off.
        let interp = OwlEditValidation.validate(language: "swift", fileName: "a.swift", before: "let s = \"\\(items)\"\n",
                                                after: "let s = \"\\(items[0]\"\n", original: "items)", replacement: "items[0]", script: nil)
        #expect(interp.hardIssue?.check == .brackets)
        // A string past the highlighter's 20,000-unit line limit is still a string.
        let long = "const s = \"" + String(repeating: "a", count: 25_000) + "(\";\n"
        #expect(OwlEditValidation.bracketProblems(long, language: .javascript).isEmpty)
        // The same edits through validate: Apply stays on.
        for (lang, file, text) in [("javascript", "a.js", "const re = /\\(/;\n"), ("swift", "a.swift", "let r = /[(]/\n"),
                                   ("javascript", "a.js", "const s = `hello {`;\n")] {
            let c = OwlEditValidation.validate(language: lang, fileName: file, before: "", after: text,
                                               original: "", replacement: text, script: nil)
            #expect(!c.failsValidation, "\(text)")
        }
    }

    struct FakeScript: OwlScriptSyntaxChecker {
        var accepts: Bool
        func syntaxError(in script: String) -> OwlSyntaxError? { accepts ? nil : OwlSyntaxError(message: "SyntaxError", line: 1) }
    }

    @Test func javaScriptTheCheckerAcceptsIsNotFailedOnBrackets() {
        // An unbalanced count the lexer gets wrong can't block Apply once the parser accepts the text.
        let after = "f(a]\n"
        let ok = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "f(a)\n", after: after,
                                            original: ")", replacement: "]", script: FakeScript(accepts: true))
        #expect(ok == .clean)
        let bad = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "", after: after,
                                             original: "", replacement: after, script: FakeScript(accepts: false))
        #expect(bad.hardIssue?.check == .script)
    }

    @Test func rubyBracketsOnlyWarn() {
        // `%q{ hello ( }` is a string the highlighter doesn't know: a warning, Apply on.
        let after = "s = %q{ hello ( }\n"
        let c = OwlEditValidation.validate(language: "ruby", fileName: "a.rb", before: "s = 1\n", after: after,
                                           original: "1", replacement: "%q{ hello ( }", script: nil)
        #expect(!c.failsValidation)
        #expect(c.warnings.map(\.check) == [.brackets])
    }

    // MARK: readonly.md

    @Test func addingANegationWarnsWithApplyOn() throws {
        let p = try Self.check(Self.readonlyMD, "markdown", "readonly.md", find: "Try editing it.", replace: "Editing this file is not permitted.")
        #expect(!p.check.failsValidation)
        #expect(p.check.warnings.map(\.check) == [.negation])
        #expect(p.check.warningText == "May change the meaning: adds “not”")
        #expect(p.canApply(text: Self.readonlyMD as NSString, generation: 1))
        let q = try Self.check(Self.readonlyMD, "markdown", "readonly.md", find: "Try editing it.", replace: "Please try editing it.")
        #expect(q.check == .clean)
    }

    /// astra-757: a rewrite that joined two paragraphs was shown with no word about it.
    @Test func joiningTwoParagraphsWarnsWithApplyOn() throws {
        let head = "# Note for the team\n\n", tail = "\n\nThe customer wrote a letter.\n"
        let first = "We need the form in order to book the room.", second = "We basically send it on Monday."
        let text = head + first + "\n\n" + second + tail
        func check(_ find: String, _ replace: String, _ language: String = "markdown", in t: String? = nil) throws -> OwlEditCheck {
            try Self.check(t ?? text, language, "note.md", find: find, replace: replace).check
        }
        let both = first + "\n\n" + second
        for language in ["markdown", "plain"] {
            // The recorded answer, and the same on one line.
            for joined in ["We need the form to book the room.\nWe send it on Monday.", "We need the form to book the room. We send it on Monday."] {
                let c = try check(both, joined, language)
                #expect(!c.failsValidation)
                #expect(c.warningText == "Drops the blank line between two paragraphs (line 3)", "\(c)")
            }
        }
        // The blank line at the edge of the edit.
        #expect(try check(first + "\n\n", "We need the form. ").warnings.map(\.check) == [.paragraphs])
        #expect(try check("\n\n" + second, " We send it on Monday.").warnings.map(\.check) == [.paragraphs])
        // Kept, removed, split or put elsewhere: nothing to say.
        #expect(try check(both, "We need the form to book the room.\n\nWe send it on Monday.") == .clean)
        #expect(try check(both, "We need the form to book the room.") == .clean, "a paragraph removed")
        #expect(try check(both, "We need the form.\n\nIt books the room.\n\nWe send it on Monday.") == .clean)
        #expect(try check(both, second + "\n\n" + first) == .clean)
        // A heading's blank line, a loose list made tight and code are not paragraphs joined.
        #expect(try check("# Note for the team\n\nWe need", "# Note for the team\nWe need") == .clean)
        #expect(try check("- one apple\n\n- two pears", "- one apple\n- two pears", in: "Buy:\n\n- one apple\n\n- two pears\n") == .clean)
        #expect(try check("let a = 1\n\nlet b = 2", "let a = 1\nlet b = 2", in: "Code:\n\n```\nlet a = 1\n\nlet b = 2\n```\n") == .clean)
        #expect(try check("alpha = 1\n\nbeta = 2", "alpha = 1\nbeta = 2", "toml", in: "alpha = 1\n\nbeta = 2\n") == .clean)
    }

    @Test func negationCountsContractionsAndDrops() {
        #expect(OwlEditValidation.negationChange(original: "It never fails.", replacement: "It fails.") == "May change the meaning: drops “never”")
        #expect(OwlEditValidation.negationChange(original: "You can go.", replacement: "You can’t go.") == "May change the meaning: adds “can't”")
        #expect(OwlEditValidation.negationChange(original: "Do not run.", replacement: "Don't run.") == nil)
        #expect(OwlEditValidation.negationChange(original: "Smoking is allowed.", replacement: "Smoking is prohibited.") != nil)
        #expect(OwlEditValidation.negations(in: "Nobody, nothing, nowhere; neither nor none. Cannot go without it.").count == 8)
    }

    // MARK: broken.json

    @Test func jsonIsDifferential() throws {
        let fixed = try Self.check(Self.brokenJSON, "json", "broken.json", find: "[1, 2, 3,]", replace: "[1, 2, 3]")
        #expect(fixed.check == .clean)
        // Elsewhere in a document that was already invalid: not the edit's fault.
        let elsewhere = try Self.check(Self.brokenJSON, "json", "broken.json", find: "\"demo\"", replace: "\"demo2\"")
        #expect(elsewhere.check == .clean)
        // On a valid document, a trailing comma is the edit's.
        let valid = Self.brokenJSON.replacingOccurrences(of: "3,]", with: "3]")
        let broken = try Self.check(valid, "json", "ok.json", find: "[1, 2, 3]", replace: "[1, 2, 3,]")
        #expect(broken.check.hardIssue?.check == .json)
        #expect(broken.check.hardIssue?.line == 3)
        #expect(broken.check.failureText?.hasPrefix("Doesn’t parse: ") == true)
    }

    @Test func aNewErrorInAnAlreadyBrokenDocumentStillCounts() {
        // Removing the trailing comma and the "]": a different complaint, so it counts.
        let before = "{ \"items\": [1, 2,] }"
        let after = "{ \"items\": [1, 2 }"
        let c = OwlEditValidation.validate(language: "json", fileName: "a.json", before: before, after: after,
                                           original: "[1, 2,]", replacement: "[1, 2", script: nil)
        // The document already failed: a warning ("may not parse"), Apply on.
        #expect(!c.failsValidation && c.warnings.map(\.check) == [.json])
        #expect(c.warnings.first?.message.hasPrefix("May not parse: ") == true)
        // The same complaint as before: still not the edit's.
        let same = OwlEditValidation.validate(language: "json", fileName: "a.json",
                                               before: "{\"a\": 1, \"b\": [1,]}\n", after: "{\"a\": 1, \"b\": [1,]}\n",
                                               original: "", replacement: "", script: nil)
        #expect(same == .clean)
        // The same complaint, but now in the replacement while the old one wasn't in the replaced text: counts.
        let script = FakeLineScript()
        let inEdit = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "x(\nok\nok\n", after: "x(\nok\nbad\n",
                                                original: "ok", replacement: "bad", firstLine: 3, script: script)
        #expect(!inEdit.failsValidation && inEdit.warnings.first?.check == .script && inEdit.warnings.first?.line == 3)
    }

    @Test func aPartialFixOfABrokenJSONDocumentStaysClean() {
        // The parser stopped at the missing value; filling it in uncovers the
        // trailing comma that was already there. Not the edit's: Apply stays on.
        let before = "{ \"a\": , \"items\": [1,] }"
        let after = "{ \"a\": 1, \"items\": [1,] }"
        let c = OwlEditValidation.validate(language: "json", fileName: "a.json", before: before, after: after,
                                           original: "\"a\": ,", replacement: "\"a\": 1,", script: nil)
        #expect(c == .clean)
        // The same over several lines, with the old error on a later line.
        let mb = "{\n  \"a\": ,\n  \"items\": [1,]\n}\n"
        let ma = "{\n  \"a\": 1,\n  \"items\": [1,]\n}\n"
        let m = OwlEditValidation.validate(language: "json", fileName: "a.json", before: mb, after: ma,
                                           original: "  \"a\": ,\n", replacement: "  \"a\": 1,\n", firstLine: 2, script: nil)
        #expect(m == .clean)
    }

    @Test func aNewInvalidValueWithTheSameWordingCounts() {
        // Both "Invalid value", but the new one is where the edit typed it.
        let before = "{\"a\": 1,\n\"b\": ,\n\"c\": 3}\n"
        let after = "{\"a\": x,\n\"b\": ,\n\"c\": 3}\n"
        #expect(OwlEditValidation.comparable(OwlEditValidation.jsonError(before)!.message)
                == OwlEditValidation.comparable(OwlEditValidation.jsonError(after)!.message))
        let c = OwlEditValidation.validate(language: "json", fileName: "a.json", before: before, after: after,
                                           original: "1", replacement: "x", script: nil)
        // Before already failed: a warning on line 1, Apply on.
        #expect(!c.failsValidation && c.warnings.first?.check == .json)
        #expect(c.warnings.first?.line == 1)
    }

    @Test func serializationErrorsHaveALineAndAnOffset() {
        let e = OwlEditValidation.jsonError("{\n \"é\": 1,\n \"b\": x }")
        #expect(e?.line == 3)
        #expect(e?.offset == ("{\n \"é\": 1,\n \"b\": " as NSString).length)
        // An older system's wording: no line in the message, so from the offset.
        let ns = NSError(domain: NSCocoaErrorDomain, code: 3840, userInfo: [NSDebugDescriptionErrorKey: "Invalid value around character 9."])
        let old = OwlEditValidation.syntaxError(from: ns, fallback: "x", in: "{\"a\":\n  ,}")
        #expect(old.message == "Invalid value")
        #expect(old.offset == 9 && old.line == 2)
        #expect(OwlEditValidation.trailingComma("[1,\n2,]")?.offset == 5)
    }

    @Test func aFinalNewlineEndsTheLastEditedLine() {
        #expect(OwlEditValidation.lines("a\n", firstLine: 3) == 3...3)
        #expect(OwlEditValidation.lines("a\nb", firstLine: 3) == 3...4)
        #expect(OwlEditValidation.lines("", firstLine: 3) == 3...3)
        #expect(OwlEditValidation.lines("a\nb\n", firstLine: 1) == 1...2)
    }

    /// Always "Unexpected token": on the line of the first "bad", else line 1.
    struct FakeLineScript: OwlScriptSyntaxChecker {
        func syntaxError(in script: String) -> OwlSyntaxError? {
            let lines = script.components(separatedBy: "\n")
            return OwlSyntaxError(message: "Unexpected token", line: (lines.firstIndex(of: "bad") ?? 0) + 1)
        }
    }

    // MARK: Property lists and XML

    static let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>Name</key>
        <string>Demo</string>
    </dict>
    </plist>

    """

    @Test func plistPassesAndFails() throws {
        let ok = try Self.check(Self.plist, "xml", "Info.plist", find: "<string>Demo</string>", replace: "<string>Demo 2</string>")
        #expect(ok.check == .clean)
        let bad = try Self.check(Self.plist, "xml", "Info.plist", find: "<string>Demo</string>", replace: "<string>Demo</strin>")
        #expect(bad.check.hardIssue?.check == .plist)
    }

    static let xml = """
    <?xml version="1.0"?>
    <!DOCTYPE note [ <!ENTITY ext SYSTEM "http://127.0.0.1:9/never-fetched.txt"> ]>
    <note>
      <to>Tove</to>
    </note>

    """

    @Test func aUsedExternalEntityIsNotFetched() throws {
        // `&ext;` is used, and names a local file whose text is a marker. The
        // validation's parser never reads it: no marker in the parsed text,
        // and the check returns at once (no error: the entity is skipped).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-xml-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("ent.txt")
        try Data("EXTERNAL-MARKER".utf8).write(to: file)
        for url in [file.absoluteString, "http://127.0.0.1:9/never-fetched.txt"] {
            let doc = """
            <?xml version="1.0"?>
            <!DOCTYPE note [ <!ENTITY ext SYSTEM "\(url)"> ]>
            <note>&ext;</note>

            """
            let started = Date()
            #expect(OwlEditValidation.xmlError(doc) == nil)
            #expect(Date().timeIntervalSince(started) < 2)
            let p = OwlEditValidation.xmlParser(for: Data(doc.utf8))
            let text = TextCollector()
            p.delegate = text
            _ = p.parse()
            #expect(!text.text.contains("EXTERNAL-MARKER"))
        }
    }

    final class TextCollector: NSObject, XMLParserDelegate {
        var text = ""
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    }

    @Test func xmlPassesAndFailsWithoutExternalEntities() throws {
        #expect(OwlEditValidation.xmlParser(for: Data(Self.xml.utf8)).shouldResolveExternalEntities == false)
        let ok = try Self.check(Self.xml, "xml", "note.xml", find: "<to>Tove</to>", replace: "<to>Jani</to>")
        #expect(ok.check == .clean)
        let bad = try Self.check(Self.xml, "xml", "note.xml", find: "<to>Tove</to>", replace: "<to>Tove</from>")
        #expect(bad.check.hardIssue?.check == .xml)
        #expect(bad.check.hardIssue?.line == 4)
    }

    // MARK: Codex regressions (0.5.3, third round)

    @Test func selfInitIsCheckedOnTheWholeDocument() {
        // Inside a comment or a string the replacement is not code: no hit.
        for before in ["/* TODO */\nconst y = 1;\n", "const s = \"TODO\";\n"] {
            let after = before.replacingOccurrences(of: "TODO", with: "const x = x;")
            let c = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: before, after: after,
                                               original: "TODO", replacement: "const x = x;", firstLine: 1, script: nil)
            #expect(!c.issues.contains { $0.check == .selfInitialization }, "\(before)")
            #expect(!c.failsValidation, "\(before)")
        }
        // Changing only `1` to `x` in `const x = 1;` makes it read itself: hard, on its line.
        let c = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "f();\nconst x = 1;\n",
                                           after: "f();\nconst x = x;\n", original: "1", replacement: "x", firstLine: 2, script: nil)
        #expect(c.hardIssue?.check == .selfInitialization && c.hardIssue?.line == 2)
        // One that was already there isn't the edit's.
        let old = OwlEditValidation.validate(language: "typescript", fileName: "a.ts", before: "let x = x;\nf(1);\n",
                                             after: "let x = x;\nf(2);\n", original: "1", replacement: "2", firstLine: 2, script: nil)
        #expect(!old.issues.contains { $0.check == .selfInitialization })
    }

    @Test func anXMLPartialRepairKeepingALaterMismatchKeepsApplyOn() {
        // A whole-block replacement fixes <a></b> and leaves <c></d> as it was.
        let before = "<r>\n<a></b>\n<c></d>\n</r>\n"
        let after = "<r>\n<a></a>\n<c></d>\n</r>\n"
        #expect(OwlEditValidation.xmlError(before) != nil && OwlEditValidation.xmlError(after) != nil)
        let c = OwlEditValidation.validate(language: "xml", fileName: "a.xml", before: before, after: after,
                                           original: before, replacement: after, firstLine: 1, script: nil)
        #expect(!c.failsValidation)
        #expect(c.issues.allSatisfy { $0.severity == .warning })
        // On a well-formed document the same mismatch is the edit's: hard.
        let good = "<r>\n<a></a>\n<c></c>\n</r>\n"
        let hard = OwlEditValidation.validate(language: "xml", fileName: "a.xml", before: good, after: after,
                                              original: "<c></c>", replacement: "<c></d>", firstLine: 3, script: nil)
        #expect(hard.hardIssue?.check == .xml)
    }

    /// Rejects module syntax, like JavaScriptCore's classic-script check.
    struct ClassicScript: OwlScriptSyntaxChecker {
        func syntaxError(in script: String) -> OwlSyntaxError? {
            script.contains("export") || script.contains("import ")
                ? OwlSyntaxError(message: "Unexpected keyword 'export'", line: 1) : nil
        }
    }

    @Test func addingExportToAValidFileIsOnlyAWarning() {
        for file in ["a.js", "a.mjs"] {
            let c = OwlEditValidation.validate(language: "javascript", fileName: file, before: "const a = 1;\n",
                                               after: "export const a = 1;\n", original: "const", replacement: "export const",
                                               script: ClassicScript())
            #expect(!c.failsValidation, "\(file)")
            #expect(c.warnings.map(\.check) == [.script], "\(file)")
        }
        // A .mjs file whose text the checker rejects for another reason: still only a warning.
        let m = OwlEditValidation.validate(language: "javascript", fileName: "a.mjs", before: "f(1);\n", after: "f(1;\n",
                                           original: "1)", replacement: "1", script: FakeScript(accepts: false))
        #expect(!m.failsValidation)
        // Dynamic import() is a classic script: a rejection stays hard.
        #expect(!OwlEditValidation.usesModuleSyntax("const m = import('x');\n"))
        #expect(!OwlEditValidation.usesModuleSyntax("// export this\nconst s = 'import x';\n"))
        #expect(OwlEditValidation.usesModuleSyntax("const a = 1; export { a };\n"))
    }

    @Test func aTypeScriptRegexAfterAConditionDoesNotBlockApply() {
        let after = "if (ok) /\\(/.test(s);\n"
        let c = OwlEditValidation.validate(language: "typescript", fileName: "a.ts", before: "", after: after,
                                           original: "", replacement: after, script: nil)
        #expect(!c.failsValidation)
        // JavaScript the checker accepts isn't reported either.
        let js = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "", after: after,
                                            original: "", replacement: after, script: FakeScript(accepts: true))
        #expect(js == .clean)
        // TypeScript brackets are a warning, Swift's still hard.
        let ts = OwlEditValidation.validate(language: "typescript", fileName: "a.ts", before: "f(a)\n", after: "f(a\n",
                                            original: "a)", replacement: "a", script: nil)
        #expect(!ts.failsValidation && ts.warnings.map(\.check) == [.brackets])
        let sw = OwlEditValidation.validate(language: "swift", fileName: "a.swift", before: "f(a)\n", after: "f(a\n",
                                            original: "a)", replacement: "a", script: nil)
        #expect(sw.hardIssue?.check == .brackets)
    }

    /// Rejects a `let` name declared twice (as a JavaScript parser does).
    struct DuplicateLet: OwlScriptSyntaxChecker {
        func syntaxError(in script: String) -> OwlSyntaxError? {
            var seen = Set<String>()
            let re = try! NSRegularExpression(pattern: #"\blet\s+([A-Za-z_$][\w$]*)"#)
            for m in re.matches(in: script, range: NSRange(location: 0, length: (script as NSString).length)) {
                let name = (script as NSString).substring(with: m.range(at: 1))
                if !seen.insert(name).inserted { return OwlSyntaxError(message: "Cannot declare a let variable twice: '\(name)'") }
            }
            return nil
        }
    }

    @Test func aSecondCardIsRevalidatedAgainstTheLiveDocument() throws {
        let text = "let a = 1;\nlet b = 2;\n"
        let s = OwlDocumentSnapshot(text: text, generation: 1, fileName: "a.js", language: "javascript")
        var first = try OwlEditProposal.anchored(find: "let a = 1", replace: "let c = 1", in: s).get()
        var second = try OwlEditProposal.anchored(find: "let b = 2", replace: "let c = 2", in: s).get()
        first.check = OwlEditValidation.validate(first, in: s, script: DuplicateLet())
        second.check = OwlEditValidation.validate(second, in: s, script: DuplicateLet())
        #expect(first.check == .clean && second.check == .clean)
        // Unchanged document: the stored verdict stands.
        let same = second.revalidated(text: text as NSString, generation: 1, language: "javascript", fileName: "a.js", script: DuplicateLet())
        #expect(same == second)
        // The first card is applied: the second's anchor is still unique, but now it declares `c` twice.
        let live = (text as NSString).replacingOccurrences(of: "let a = 1", with: "let c = 1") as NSString
        #expect(second.state(text: live, generation: 2) == .ready(NSRange(location: 11, length: 9)))
        let now = second.revalidated(text: live, generation: 2, language: "javascript", fileName: "a.js", script: DuplicateLet())
        #expect(now.check.hardIssue?.check == .script)
        if case .failsValidation(let why) = now.state(text: live, generation: 2) {
            #expect(why.contains("twice"))
        } else { Issue.record("Apply should be off") }
        #expect(!now.canApply(text: live, generation: 2))
        // No longer applies: left as it was (stale).
        let gone = second.revalidated(text: "x" as NSString, generation: 3, language: "javascript", fileName: "a.js", script: DuplicateLet())
        #expect(gone == second && gone.state(text: "x", generation: 3) == .stale)
    }

    /// A status-bar language change leaves the text (and its generation)
    /// as it was. 0.5.3 kept the verdict worked out for the old language:
    /// an edit proposed in Plain Text stayed clean after the tab became
    /// JSON, and Apply could break valid JSON.
    @Test func aLanguageChangeRedoesTheVerdictAtTheSameGeneration() throws {
        let text = "{\"a\": 1, \"b\": 2}\n"
        let s = OwlDocumentSnapshot(text: text, generation: 4, fileName: "notes.txt", language: "plain")
        var byText = try OwlEditProposal.anchored(find: "\"b\": 2", replace: "\"b\": 2,", in: s).get()
        var byLines = try #require(OwlEditProposal.lines(1, 1, with: "{\"a\": 1, \"b\": 2,}", in: s))
        byText.validate(in: s, script: nil)
        byLines.validate(in: s, script: nil)
        #expect(byText.check == .clean && byLines.check == .clean, "Plain Text has no parser")
        #expect(byText.checkedAs == OwlEditValidation.Target(language: "plain", fileName: "notes.txt"))
        let live = text as NSString
        for p in [byText, byLines] {
            // Same language and file type: the verdict stands.
            #expect(p.revalidated(text: live, generation: 4, language: "plain", fileName: "notes.txt", script: nil) == p)
            // The tab is JSON now: the edit breaks it, Apply is off.
            let json = p.revalidated(text: live, generation: 4, language: "json", fileName: "notes.txt", script: nil)
            #expect(json.check.hardIssue?.check == .json, "\(p.anchor)")
            #expect(json.checkedAs == OwlEditValidation.Target(language: "json", fileName: "notes.txt"))
            #expect(!json.canApply(text: live, generation: 4))
            // And back: checked again, clean.
            let back = json.revalidated(text: live, generation: 4, language: "plain", fileName: "notes.txt", script: nil)
            #expect(back.check == .clean && back.canApply(text: live, generation: 4))
        }
        // The file type alone (a rename to .plist, still Plain Text) is a different target too.
        #expect(OwlEditValidation.Target(language: "plain", fileName: "a.plist") != OwlEditValidation.Target(language: "plain", fileName: "a.txt"))
        #expect(OwlEditValidation.Target(language: "plain", fileName: "A.TXT") == OwlEditValidation.Target(language: "plain", fileName: "b.txt"))
        // A verdict with nothing recorded is left as it was at its own generation.
        var bare = try OwlEditProposal.anchored(find: "\"b\": 2", replace: "\"b\": 2,", in: s).get()
        bare.check = OwlEditValidation.validate(bare, in: s, script: nil)
        #expect(bare.revalidated(text: live, generation: 4, language: "json", fileName: "notes.txt", script: nil) == bare)
    }

    // MARK: Codex regressions (0.5.3, fourth round)

    @Test func aSelfInitInsideAMissedRegexIsOnlyAWarning() {
        // The lexer reads `/TODO/` after `)` as a division: the "declaration" may be regex text.
        let before = "if (ok) /TODO/.test(s);\n"
        let after = "if (ok) /const x = x;/.test(s);\n"
        let c = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: before, after: after,
                                           original: "TODO", replacement: "const x = x;", firstLine: 1, script: FakeScript(accepts: true))
        #expect(!c.failsValidation)
        #expect(c.warnings.map(\.check) == [.selfInitialization])
        // A line whose only slashes are comment syntax stays hard.
        let commented = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "const x = 1; // one\n",
                                                   after: "const x = x; // one\n", original: "1", replacement: "x", script: nil)
        #expect(commented.hardIssue?.check == .selfInitialization)
    }

    @Test func importMetaIsModuleSyntax() {
        struct RejectsImportMeta: OwlScriptSyntaxChecker {
            func syntaxError(in script: String) -> OwlSyntaxError? {
                script.contains("import.meta") ? OwlSyntaxError(message: "import.meta is only valid inside modules.", line: 1) : nil
            }
        }
        let c = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "const url = \"\";\n",
                                           after: "const url = import.meta.url;\n", original: "\"\"", replacement: "import.meta.url",
                                           script: RejectsImportMeta())
        #expect(!c.failsValidation)
        #expect(c.warnings.map(\.check) == [.script])
        #expect(OwlEditValidation.usesModuleSyntax("f(import.meta.url);\n"))
        #expect(!OwlEditValidation.usesModuleSyntax("const s = 'import.meta';\nx.import.meta = 1;\n"))
    }

    @Test func importOrExportOutsideCommentsMakesARejectionAWarning() {
        // Strings, template interpolations, dynamic import() and member names all count.
        #expect(OwlEditValidation.mentionsImportOrExport("const s = `${import.meta.url}`;\n"))
        #expect(OwlEditValidation.mentionsImportOrExport("f(...import.meta.url);\n"))
        #expect(OwlEditValidation.mentionsImportOrExport("const s = 'export';\n"))
        #expect(OwlEditValidation.mentionsImportOrExport("const m = import('x');\n"))
        // Comments don't; nor does a longer word.
        #expect(!OwlEditValidation.mentionsImportOrExport("// import x\n/* export y */\nconst important = 1;\n"))
        // Nor a comment inside a template interpolation (PR #15 review: it
        // was merged into the string around it, and so counted).
        #expect(!OwlEditValidation.mentionsImportOrExport("const s = `${/* import */ 1}`;\n"))
        #expect(!OwlEditValidation.mentionsImportOrExport("const s = `a ${f(1) // export\n} b`;\n"))
        #expect(!OwlEditValidation.mentionsImportOrExport("const s = `${`${/* export */ 2}`}`;\n"), "nested")
        // The template's own text and code in the interpolation still count.
        #expect(OwlEditValidation.mentionsImportOrExport("const s = `${/* note */ import.meta.url}`;\n"))
        #expect(OwlEditValidation.mentionsImportOrExport("const s = `import ${/* x */ 1}`;\n"))
        struct RejectsUnclosed: OwlScriptSyntaxChecker {
            func syntaxError(in script: String) -> OwlSyntaxError? {
                script.contains("f(;") || script.contains("f(1;") ? OwlSyntaxError(message: "SyntaxError", line: 1) : nil
            }
        }
        // Either side counts: a rejection is a warning, Apply on.
        let c = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "f('import');\n", after: "f(;\n",
                                           original: "'import')", replacement: "", script: RejectsUnclosed())
        #expect(!c.failsValidation && c.warnings.map(\.check).contains(.script))
        // Neither side: hard.
        let h = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "// import\nf(1);\n", after: "// import\nf(1;\n",
                                           original: "1)", replacement: "1", script: RejectsUnclosed())
        #expect(h.hardIssue?.check == .script)
        // `import` only in a comment inside an interpolation: the rejection stays hard.
        let t = OwlEditValidation.validate(language: "javascript", fileName: "a.js", before: "const s = `${/* import */ 1}`;\nf(1);\n",
                                           after: "const s = `${/* import */ 1}`;\nf(1;\n", original: "1)", replacement: "1",
                                           script: RejectsUnclosed())
        #expect(t.hardIssue?.check == .script)
    }

    @Test func anEscapedBracketInCSSIsOnlyAWarning() {
        let c = OwlEditValidation.validate(language: "css", fileName: "a.css", before: ".example { color: red; }\n",
                                           after: ".\\( { color: red; }\n", original: ".example", replacement: ".\\(", script: nil)
        #expect(!c.failsValidation)
        #expect(c.warnings.map(\.check) == [.brackets])
    }

    // MARK: The gate

    @Test func gateRefusesTheFirstHardFailureOnceThenMarks() throws {
        let valid = Self.brokenJSON.replacingOccurrences(of: "3,]", with: "3]")
        let s = OwlDocumentSnapshot(text: valid, generation: 1, fileName: "ok.json", language: "json")
        var gate = OwlEditGate(script: nil)
        let bad = try OwlEditProposal.anchored(find: "[1, 2, 3]", replace: "[1, 2, 3,]", in: s).get()
        guard case .retry(let feedback) = gate.review(bad, in: s) else { Issue.record("not refused"); return }
        #expect(feedback.hasPrefix("the change doesn't parse: ") && feedback.contains("(line 3)")
                && feedback.hasSuffix("fix it and call propose_edit again"))
        guard case .propose(let marked) = gate.review(bad, in: s) else { Issue.record("not marked"); return }
        #expect(marked.check.failsValidation && !marked.canApply(text: valid as NSString, generation: 1))
        let good = try OwlEditProposal.anchored(find: "\"demo\"", replace: "\"demo2\"", in: s).get()
        guard case .propose(let fine) = gate.review(good, in: s) else { Issue.record("refused a valid edit"); return }
        #expect(fine.check == .clean)
    }

    @Test func theRefusalSummaryMatchesTheCardTitle() throws {
        let text = "let a = 1;\n"
        let s = OwlDocumentSnapshot(text: text, generation: 1, fileName: "a.js", language: "javascript")
        var gate = OwlEditGate(script: nil)
        let p = try OwlEditProposal.anchored(find: "let a = 1;", replace: "const a = a;", in: s).get()
        let r = gate.screen(OwlToolResult(text: "proposed", proposal: p, summary: "Proposed an edit", ok: true), in: s)
        #expect(!r.ok)
        #expect(r.summary == "Won’t run")
        var gate2 = OwlEditGate(script: nil)
        let q = try OwlEditProposal.anchored(find: "let a = 1;", replace: "let a = (1;", in: s).get()
        #expect(gate2.screen(OwlToolResult(text: "proposed", proposal: q, summary: "Proposed an edit", ok: true), in: s).summary == "Doesn’t parse")
    }

    @Test func noCompilesOrVerifiedWording() {
        let texts = [OwlEditCheck(issues: [OwlEditIssue(check: .json, severity: .hard, message: "m", line: 1)]).failureText,
                     OwlEditCheck(issues: [OwlEditIssue(check: .selfInitialization, severity: .hard, message: "m")]).retryFeedback,
                     OwlEditCheck.clean.failureText, OwlEditCheck.clean.warningText].compactMap { $0 }
        for t in texts { #expect(!t.lowercased().contains("compiles") && !t.lowercased().contains("verified"), "\(t)") }
    }
}
