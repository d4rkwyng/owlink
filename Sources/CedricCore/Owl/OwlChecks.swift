import Foundation

/// What Owlink's offline checks currently say about a document, as a short
/// list for Ask Cedric (0.4.0): the check_document tool for models trusted
/// with tools, and the same list put into the prompt before the call for
/// a model without tools (Apple Intelligence) when the question is about
/// problems (TN3193's "run the tool before you call the model").
///
/// The sources are the ones the owl already has: the rules (writing
/// checks for Markdown links, headings and footnotes, the code checks of
/// each language pack, Style Check when it is on) and the grammar
/// checker's current findings, which the app passes in the snapshot. No
/// AI, nothing sent anywhere. Pure.
public enum OwlChecks {
    public struct Finding: Sendable, Equatable {
        /// 1-based line.
        public var line: Int
        /// The rule's id without the "rules." prefix ("md.broken-anchor"),
        /// or "grammar".
        public var rule: String
        public var message: String
        /// Document range (UTF-16) the finding is about, if it points at text.
        public var range: NSRange? = nil
        /// The text at `range` when the checks ran, so a later Fix it can
        /// tell whether the document changed.
        public var expected: String? = nil
        /// The rule's replacement for `range`, when it has one.
        public var replacement: String? = nil
        /// The hint id ("rules.trailing-whitespace"), or "grammar".
        public var id: String = ""
        /// Why it matters, in the rule's own words ("macOS can't read it as a property list: …"), for a model.
        public var detail: String? = nil
        /// The UTF-8 BOM hint: Fix it switches the encoding, it doesn't edit text.
        public var removesBOM: Bool = false

        public init(line: Int, rule: String, message: String, range: NSRange? = nil, expected: String? = nil,
                    replacement: String? = nil, id: String = "", removesBOM: Bool = false) {
            self.line = line
            self.rule = rule
            self.message = message
            self.range = range
            self.expected = expected
            self.replacement = replacement
            self.id = id
            self.removesBOM = removesBOM
        }

        /// Fix it can apply this finding: a text replacement, or removing the BOM.
        public var canFix: Bool {
            if removesBOM { return true }
            return range != nil && replacement != nil
        }

        /// Included in Fix All Safe: a deterministic rule replacement.
        /// Grammar suggestions and optional offers (pretty-print JSON, a
        /// to-do list turned into checkboxes) stay a per-row choice.
        public var safeForAll: Bool {
            guard canFix else { return false }
            if rule == "grammar" { return false }
            // A possible name is often a wrong guess.
            if id == PrivateInfo.Kind.name.id { return false }
            if id == RulesHintProvider.jsonID || id == RulesHintProvider.todoListID { return false }
            return true
        }
    }

    public struct Report: Sendable, Equatable {
        public var findings: [Finding]
        /// The lines the rules read: all of them, or a window around the
        /// visible text of a document too long to check whole.
        public var firstLine: Int
        public var lastLine: Int
        public var whole: Bool
    }

    /// The rules read at most this much text (UTF-16 units) in one go: a
    /// longer document is checked around the visible text.
    public static let ruleCap = 64 * 1024
    /// Findings listed, at most.
    public static let maxFindings = 30

    /// Hints that are about the file's state, not problems in its text.
    static let notProblems: Set<String> = [RulesHintProvider.reloadID, RulesHintProvider.saveCopyID,
                                           RulesHintProvider.letterID, RulesHintProvider.crlfID]

    /// Runs the rules over the snapshot (whole, or the window around the
    /// visible text) and adds the grammar findings, sorted by line.
    /// `forModel`: what goes to a model names no other file of the folder (a broken
    /// link's nearest-file suggestion does); the document's own words stay.
    public static func run(_ s: OwlDocumentSnapshot, forModel: Bool = false) -> Report {
        let ns = s.text as NSString
        let window = OwlContextWindow(text: ns, visible: s.visible, selection: nil, fileName: s.fileName, language: s.language,
                                      documentID: UUID(), editGeneration: s.generation, cap: ruleCap)
        var facts = s.facts
        facts.isWholeDocument = window.isWholeDocument
        // The file's state (changed on disk, unsaved for hours) isn't a problem in its text.
        facts.changedOnDisk = false
        facts.unsavedSince = nil
        if forModel, let probe = facts.fileExists { facts.fileExists = OwlFileProbe(exists: probe.exists) }
        let hints = RulesHintProvider().check(window.context, facts: facts)
        var out: [Finding] = []
        for h in hints where !notProblems.contains(h.id) && h.kind != .explain {
            let rule = h.id.hasPrefix("rules.") ? String(h.id.dropFirst(6)) : h.id
            let line = h.range.map { s.lineNumber(at: $0.location + window.offset) } ?? 1
            // A rule reports its first place "(and 3 more)": the others, each on its line.
            let others = h.detail.flatMap(andMore).flatMap { Int($0) }.map { more(h, count: $0, window: window.context, facts: facts) } ?? []
            var message = h.title
            if others.isEmpty, let d = h.detail, let n = andMore(d) { message += " (\(n) more like it)" }
            let range = h.range.map { NSRange(location: $0.location + window.offset, length: $0.length) }
            out.append(Finding(line: line, rule: rule, message: message, range: range, expected: expectedText(range, in: ns),
                               replacement: h.replacement, id: h.id, removesBOM: h.id == RulesHintProvider.utf8BOMID))
            if forModel, let d = h.detail?.replacingOccurrences(of: #"\s*\(and \d+ more\)"#, with: "", options: .regularExpression), !d.isEmpty {
                out[out.count - 1].detail = d
            }
            for o in others {
                let r = NSRange(location: o.range.location + window.offset, length: o.range.length)
                out.append(Finding(line: s.lineNumber(at: o.offset + window.offset), rule: rule, message: o.title,
                                   range: r, expected: expectedText(r, in: ns), replacement: o.replacement, id: h.id))
            }
        }
        for g in s.grammar where NSMaxRange(g.range) <= s.length {
            var m = "“\(g.original.prefix(40))”: \(g.description)"
            if let c = g.correction { m += " Suggestion: “\(c.prefix(40))”." }
            out.append(Finding(line: s.lineNumber(at: g.range.location), rule: "grammar", message: m,
                               range: g.range, expected: g.original, replacement: g.correction, id: "grammar"))
        }
        out.sort {
            if $0.line != $1.line { return $0.line < $1.line }
            return ($0.range?.location ?? -1) < ($1.range?.location ?? -1)
        }
        let first = s.lineNumber(at: window.offset)
        let last = s.lineNumber(at: max(window.offset, window.offset + (window.context.text as NSString).length - 1))
        return Report(findings: out, firstLine: first, lastLine: last, whole: window.isWholeDocument)
    }

    /// The rest of a language rule's places: the rule again with each place
    /// found blanked (same length, newlines kept), at most `count` (and 10).
    static func more(_ h: OwlHint, count: Int, window c: OwlContext, facts: OwlDocumentFacts) -> [(offset: Int, title: String, range: NSRange, replacement: String?)] {
        guard var r = h.range, let rule = RulesHintProvider.languageRules.first(where: { $0.id == h.id }) else { return [] }
        var units = Array((c.text as NSString).length > 0 ? c.text.utf16 : "".utf16)
        var out: [(Int, String, NSRange, String?)] = []
        for _ in 0..<min(count, 10) {
            guard NSMaxRange(r) <= units.count else { break }
            for i in r.location..<NSMaxRange(r) where units[i] != 10 { units[i] = 32 }
            let text = String(utf16CodeUnits: units, count: units.count)
            let ctx = OwlContext(fileName: c.fileName, language: c.language, text: text, textStart: c.textStart, visibleRange: c.visibleRange,
                                 selection: nil, documentID: c.documentID, editGeneration: c.editGeneration, isWholeDocument: c.isWholeDocument)
            let ns = text as NSString
            var next: (NSRange, String, String?)?
            RulesHintProvider().languageHints(ctx, facts: facts, text: ns, lines: RulesHintProvider.lines(ns), rules: [rule]) { _, _, title, _, range, replacement in
                if next == nil, let range { next = (range, title, replacement) }
            }
            guard let (nr, title, replacement) = next, nr != r else { break }
            out.append((nr.location, title, nr, replacement))
            r = nr
        }
        return out
    }

    /// "(and 3 more)" in a hint's detail: "3".
    static func andMore(_ detail: String) -> String? {
        guard let r = detail.range(of: #"\(and (\d+) more\)"#, options: .regularExpression) else { return nil }
        return detail[r].filter(\.isNumber)
    }

    /// "12| md.broken-anchor: The link …" per finding, capped at `bytes`
    /// (and `maxFindings`), with a header saying what was checked.
    /// `onlyLines`: keep the findings on those lines (a selection's or the visible text's), as the header says.
    /// `details`: with why each matters, if all of it fits; a finding is never left out for another's explanation.
    public static func listing(_ r: Report, bytes: Int = OwlTools.maxOutputBytes, onlyLines: ClosedRange<Int>? = nil, details: Bool = false) -> String {
        if details, r.findings.contains(where: { $0.detail != nil }) {
            var full = r
            for i in full.findings.indices { if let d = full.findings[i].detail { full.findings[i].message += " " + d } }
            let list = listing(full, bytes: .max, onlyLines: onlyLines)
            if list.utf8.count <= bytes { return list }
        }
        var r = r
        if let onlyLines {
            r.findings = r.findings.filter { onlyLines.contains($0.line) }
            r.firstLine = onlyLines.lowerBound; r.lastLine = onlyLines.upperBound; r.whole = false
        }
        var head = onlyLines != nil ? "Offline checks of lines \(r.firstLine)-\(r.lastLine) (the part you asked about)" : r.whole ? "Offline checks of the whole document" : "Offline checks of lines \(r.firstLine)-\(r.lastLine) (the file is too long to check whole)"
        if r.findings.isEmpty { return head + ": no problems found." }
        head += ": \(r.findings.count) finding\(r.findings.count == 1 ? "" : "s") (line| rule: message)"
        var lines = [head]
        for f in r.findings.prefix(maxFindings) { lines.append("\(f.line)| \(f.rule): \(f.message)") }
        if r.findings.count > maxFindings { lines.append("(\(r.findings.count - maxFindings) more not listed)") }
        return OwlTools.cap(lines.joined(separator: "\n"), bytes: bytes)
    }

    static func expectedText(_ r: NSRange?, in text: NSString) -> String? {
        guard let r, r.location >= 0, NSMaxRange(r) <= text.length else { return nil }
        return text.substring(with: r)
    }

    /// One text replacement Fix All Safe will make.
    public struct PlannedFix: Sendable, Equatable {
        public var range: NSRange
        public var replacement: String
        public init(range: NSRange, replacement: String) {
            self.range = range
            self.replacement = replacement
        }
    }

    /// Safe text fixes that still match the document, without overlaps.
    /// A later finding is skipped when it overlaps an earlier accepted one.
    /// The BOM is not a text edit; the caller applies it separately.
    public static func planSafeFixes(_ findings: [Finding], in text: NSString) -> [PlannedFix] {
        var chosen: [PlannedFix] = []
        let ordered = findings.filter { $0.safeForAll && !$0.removesBOM }.sorted {
            ($0.range?.location ?? 0) < ($1.range?.location ?? 0)
        }
        for f in ordered {
            guard let range = f.range, let replacement = f.replacement, let expected = f.expected else { continue }
            guard range.location >= 0, NSMaxRange(range) <= text.length else { continue }
            guard text.substring(with: range) == expected else { continue }
            // In order and apart, so only the last can reach this one (two at one place, when one of them is empty).
            // Asking all of them took most of a minute for 40,000.
            if chosen.suffix(2).contains(where: { overlaps($0.range, range) }) { continue }
            chosen.append(PlannedFix(range: range, replacement: replacement))
        }
        return chosen
    }

    /// Applies planned fixes from the end of the document so earlier ranges stay valid.
    public static func applying(_ fixes: [PlannedFix], to text: NSString) -> String {
        let out = NSMutableString(string: text)
        for fix in fixes.sorted(by: { $0.range.location > $1.range.location }) {
            guard fix.range.location >= 0, NSMaxRange(fix.range) <= out.length else { continue }
            out.replaceCharacters(in: fix.range, with: fix.replacement)
        }
        return out as String
    }

    /// Whether a finding's text is still what the checks saw.
    public static func stillMatches(_ f: Finding, in text: NSString) -> Bool {
        guard let range = f.range, let expected = f.expected else { return true }
        guard range.location >= 0, NSMaxRange(range) <= text.length else { return false }
        return text.substring(with: range) == expected
    }

    static func overlaps(_ a: NSRange, _ b: NSRange) -> Bool {
        if a.length == 0 && b.length == 0 { return a.location == b.location }
        return a.location < NSMaxRange(b) && b.location < NSMaxRange(a)
    }

    /// A typed question about problems, errors or the checks ("what
    /// problems does this file have?", "any broken links?", "check my
    /// grammar"): the one a model without tools gets the list for.
    public static func asksAboutProblems(_ question: String) -> Bool {
        let words = Set(question.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty })
        let q = question.lowercased()
        if !words.isDisjoint(with: problemWords) { return true }
        return ["what's wrong", "what is wrong", "whats wrong", "anything wrong", "go wrong", "proofread", "lint"].contains { q.contains($0) }
    }

    static let problemWords: Set<String> = ["problem", "problems", "error", "errors", "issue", "issues", "mistake", "mistakes",
                                            "broken", "check", "checks", "checker", "warning", "warnings", "typo", "typos",
                                            "grammar", "bug", "bugs", "wrong", "invalid", "dead", "lint", "linter", "fix", "fixes"]
}
