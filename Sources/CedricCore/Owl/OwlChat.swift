import Foundation

// Ask Cedric (the owl's chat panel): the pure parts. A frozen snapshot of
// the document taken when the user asks, the context the model is shown,
// the quick actions, the owl's read-only tools and the edit proposals
// that become diffs the user applies (or not). No AppKit, no engines:
// the engines are in CedricAI, the panel in the app.

// MARK: - JSON values

/// A JSON value that is Sendable and Equatable (tool arguments, schemas).
public enum OwlJSON: Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([OwlJSON])
    case object([String: OwlJSON])

    /// From JSONSerialization output.
    public init(any value: Any) {
        switch value {
        case let s as String: self = .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
        case let a as [Any]: self = .array(a.map { OwlJSON(any: $0) })
        case let d as [String: Any]: self = .object(d.mapValues { OwlJSON(any: $0) })
        default: self = .null
        }
    }

    /// For JSONSerialization.
    public var any: Any {
        switch self {
        case .string(let s): return s
        case .number(let n):
            // JSON has no NaN or infinity, and JSONSerialization raises on them: null instead.
            guard n.isFinite else { return NSNull() }
            return n.rounded() == n && abs(n) < 1e15 ? Int(n) as Any : n as Any
        case .bool(let b): return b
        case .null: return NSNull()
        case .array(let a): return a.map(\.any)
        case .object(let o): return o.mapValues(\.any)
        }
    }

    /// Parses JSON text; nil if it isn't JSON.
    public static func parse(_ text: String) -> OwlJSON? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return OwlJSON(any: obj)
    }

    /// Compact JSON, keys sorted (stable for tests and prompts).
    public var jsonString: String {
        if case .string(let s) = self {
            let d = (try? JSONSerialization.data(withJSONObject: [s], options: [])) ?? Data()
            let t = String(decoding: d, as: UTF8.self)
            return String(t.dropFirst().dropLast())
        }
        guard let d = try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .fragmentsAllowed]) else { return "null" }
        return String(decoding: d, as: UTF8.self)
    }

    public subscript(key: String) -> OwlJSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    /// Below this a whole `Double` converts to `Int` (Int.max is 9.22e18).
    private static let largestExactInt = 9.0e18

    public var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let n):
            // `Int(n)` traps outside Int's range (1e300 from a model or server), and for NaN and infinity.
            return n.isFinite && n.rounded() == n && abs(n) < Self.largestExactInt ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    /// Integers, also from "12" (small models quote numbers).
    public var int: Int? {
        switch self {
        case .number(let n): return n.isFinite && abs(n) < 1e9 ? Int(n) : nil
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    public var bool: Bool? {
        switch self {
        case .bool(let b): return b
        case .string(let s): return s == "true" ? true : s == "false" ? false : nil
        case .number(let n): return n != 0
        default: return nil
        }
    }

    public var object: [String: OwlJSON]? {
        if case .object(let o) = self { return o }
        return nil
    }
}

// MARK: - The document, frozen

/// The document as it was when the user asked: every tool reads this, never
/// the live text view, so a call can't race typing, and a proposal can be
/// checked against it before it is applied.
public struct OwlDocumentSnapshot: Sendable {
    public let text: String
    /// The document's edit generation (change count) at the snapshot.
    public let generation: Int
    /// UTF-16 ranges in `text`.
    public let selection: NSRange
    public let visible: NSRange
    public let fileName: String?
    /// `Language.rawValue`.
    public let language: String
    public let lines: LineIndex
    /// What the offline checks need beyond the text (check_document): the
    /// document facts the owl's rules read (Style Check's settings too).
    public let facts: OwlDocumentFacts
    /// The grammar checker's current findings (document ranges), as the
    /// editor has them; the checker itself runs in the app.
    public let grammar: [GrammarIssue]

    public init(text: String, generation: Int, selection: NSRange = NSRange(location: 0, length: 0),
                visible: NSRange? = nil, fileName: String? = nil, language: String = "plain",
                facts: OwlDocumentFacts = OwlDocumentFacts(), grammar: [GrammarIssue] = []) {
        let ns = text as NSString
        self.facts = facts
        self.grammar = grammar
        self.text = text
        self.generation = generation
        func clamp(_ r: NSRange) -> NSRange {
            let s = min(max(0, r.location), ns.length)
            return NSRange(location: s, length: min(max(0, r.length), ns.length - s))
        }
        self.selection = clamp(selection)
        self.visible = clamp(visible ?? NSRange(location: 0, length: ns.length))
        self.fileName = fileName
        self.language = language
        self.lines = LineIndex(ns)
    }

    public var length: Int { (text as NSString).length }
    public var lineCount: Int { lines.lineCount }
    /// Lines as a person counts them: a final newline's empty "line" is not one.
    public var countedLines: Int {
        lineCount > 1 && lines.contentRange(ofLine: lineCount - 1).length == 0 ? lineCount - 1 : lineCount
    }
    public var hasSelection: Bool { selection.length > 0 }

    /// 1-based line number of a UTF-16 offset.
    public func lineNumber(at offset: Int) -> Int { lines.line(containing: min(max(0, offset), length)) + 1 }

    /// The range of lines `first...last` (1-based, inclusive, clamped),
    /// without the last line's newline; nil if `first` is past the end.
    public func range(lines first: Int, _ last: Int) -> NSRange? {
        let n = lineCount
        let a = max(1, first), b = min(n, max(a, last))
        guard a <= n else { return nil }
        let start = lines.contentRange(ofLine: a - 1).location
        let end = NSMaxRange(lines.contentRange(ofLine: b - 1))
        return NSRange(location: start, length: end - start)
    }

    public func substring(_ r: NSRange) -> String { (text as NSString).substring(with: r) }

    /// The whole lines touching `r`, as a range (no trailing newline).
    public func lineSpan(_ r: NSRange) -> (range: NSRange, first: Int, last: Int) {
        let first = lineNumber(at: r.location)
        let endOffset = r.length > 0 ? NSMaxRange(r) - 1 : r.location
        var last = lineNumber(at: endOffset)
        // A selection that ends just after a newline doesn't take the next line.
        if r.length > 0, last > first, endOffset < length, (text as NSString).character(at: endOffset) == 10 {
            last = max(first, last - (lines.starts[last - 1] > endOffset ? 1 : 0))
        }
        let range = self.range(lines: first, last) ?? NSRange(location: 0, length: 0)
        return (range, first, last)
    }

    /// "12| text" for each line in `first...last`.
    public func numbered(lines first: Int, _ last: Int) -> String {
        guard let r = range(lines: first, last) else { return "" }
        let body = substring(r).components(separatedBy: "\n")
        return body.enumerated().map { "\(first + $0.offset)| \($0.element)" }.joined(separator: "\n")
    }

    /// The characters of `r` on line `line` (1-based), without its newline: all of the line, part of it, or "".
    public func piece(of r: NSRange, onLine line: Int) -> String {
        let c = lines.contentRange(ofLine: line - 1)
        let lo = max(c.location, r.location), hi = min(NSMaxRange(c), NSMaxRange(r))
        return hi > lo ? substring(NSRange(location: lo, length: hi - lo)) : ""
    }

    /// "12| text" for each line `r` touches (through line `through`, when given), holding only the characters
    /// of `r`: a selection that starts or ends mid-line shows only its part of that line (astra-301).
    public func numbered(_ r: NSRange, through: Int? = nil) -> String {
        let span = lineSpan(r)
        let last = min(span.last, through ?? span.last)
        guard span.first <= last else { return "" }
        return (span.first...last).map { "\($0)| " + piece(of: r, onLine: $0) }.joined(separator: "\n")
    }
}

// MARK: - What the model is shown

public enum OwlChatScope: String, Sendable, CaseIterable {
    case selection, visible, wholeDocument

    public var title: String {
        switch self {
        case .selection: return String(localized: "Selection")
        case .visible: return String(localized: "Visible text")
        case .wholeDocument: return String(localized: "Whole document")
        }
    }
}

/// The text attached to a question: whole lines, numbered with their real
/// line numbers ("12| "), so answers and edits can cite them. A selection
/// is the exception: only its own characters, numbered by the lines they are on.
public struct OwlChatContext: Sendable, Equatable {
    public let scope: OwlChatScope
    /// Document range of the text shown: the lines (no trailing newline), or for a selection the selected
    /// characters (up to the last line kept when trimmed).
    public let range: NSRange
    public let firstLine: Int
    public let lastLine: Int
    public let totalLines: Int
    public let numbered: String
    /// Some lines were left out to fit the budget.
    public let truncated: Bool

    /// A line-aligned whole-document review part.
    public static func reviewPart(_ s: OwlDocumentSnapshot, first: Int, last: Int) -> OwlChatContext {
        precondition(first >= 1 && first <= last && last <= s.countedLines)
        return OwlChatContext(scope: .wholeDocument, range: s.range(lines: first, last)!,
                              firstLine: first, lastLine: last, totalLines: s.countedLines,
                              numbered: s.numbered(lines: first, last),
                              truncated: first > 1 || last < s.countedLines)
    }

    /// "Selection (12 lines)", for the chip.
    public var label: String {
        if scope == .wholeDocument, truncated {
            return String(localized: "Lines \(firstLine)–\(lastLine) of \(totalLines) (trimmed to fit)")
        }
        let n = lastLine - firstLine + 1
        let lines = n == 1 ? String(localized: "1 line") : String(localized: "\(n) lines")
        return "\(scope.title) (\(lines)\(truncated ? ", " + String(localized: "trimmed") : ""))"
    }

    /// Selection is offered only with a selection; the other scopes are always available.
    public static func scopes(for s: OwlDocumentSnapshot, budget: Int) -> [OwlChatScope] {
        var out: [OwlChatScope] = []
        if s.hasSelection { out.append(.selection) }
        out.append(.visible)
        out.append(.wholeDocument)
        return out
    }

    /// Selection if there is one; otherwise the whole document.
    public static func defaultScope(for s: OwlDocumentSnapshot, budget: Int) -> OwlChatScope {
        if s.hasSelection { return .selection }
        return .wholeDocument
    }

    /// The context for `scope`, at most `budget` UTF-16 units of numbered
    /// text, without splitting lines. An oversized anchor line is kept.
    /// nil only when a selection was requested without one.
    public static func build(_ s: OwlDocumentSnapshot, scope: OwlChatScope, budget: Int) -> OwlChatContext? {
        func lineLength(_ line: Int) -> Int {
            s.lines.contentRange(ofLine: line - 1).length + String(line).count + 2
        }
        if scope == .wholeDocument {
            let total = s.countedLines
            let wholeLength = (1...total).reduce(0) { $0 + lineLength($1) } + total - 1
            var first = 1, last = total
            if wholeLength > budget {
                let midpoint = s.selection.location + s.selection.length / 2
                let anchor = min(total, s.lineNumber(at: midpoint))
                first = anchor
                last = anchor
                var used = lineLength(anchor)
                var below = true, canAbove = first > 1, canBelow = last < total
                while canAbove || canBelow {
                    if below && canBelow {
                        let length = lineLength(last + 1) + 1
                        if used + length <= budget { last += 1; used += length; canBelow = last < total }
                        else { canBelow = false }
                    } else if !below && canAbove {
                        let length = lineLength(first - 1) + 1
                        if used + length <= budget { first -= 1; used += length; canAbove = first > 1 }
                        else { canAbove = false }
                    }
                    below.toggle()
                }
            }
            let range = s.range(lines: first, last) ?? NSRange(location: 0, length: 0)
            return OwlChatContext(scope: scope, range: range, firstLine: first, lastLine: last, totalLines: total,
                                  numbered: s.numbered(lines: first, last), truncated: first > 1 || last < total)
        }
        let span: (range: NSRange, first: Int, last: Int)
        switch scope {
        case .selection:
            guard s.hasSelection else { return nil }
            // Only the selected characters (astra-301): a line the selection starts or ends inside is sent in part,
            // never the rest of it. Trimmed by whole lines of the selection, as the other scopes are.
            let sel = s.selection
            let whole = s.lineSpan(sel)
            func pieceLength(_ line: Int) -> Int { (s.piece(of: sel, onLine: line) as NSString).length + String(line).count + 2 }
            var kept = whole.last
            var spent = 0
            for line in whole.first...whole.last {
                let len = pieceLength(line) + (line == whole.first ? 0 : 1)
                if spent + len > budget, line > whole.first { kept = line - 1; break }
                spent += len
            }
            let end = kept == whole.last ? NSMaxRange(sel) : min(NSMaxRange(sel), NSMaxRange(s.lines.contentRange(ofLine: kept - 1)))
            return OwlChatContext(scope: scope, range: NSRange(location: sel.location, length: max(0, end - sel.location)),
                                  firstLine: whole.first, lastLine: kept, totalLines: s.countedLines,
                                  numbered: s.numbered(sel, through: kept), truncated: kept < whole.last)
        case .visible:
            span = s.lineSpan(s.visible)
        case .wholeDocument:
            preconditionFailure("Whole-document context is built above")
        }
        var last = span.last
        var used = 0
        for line in span.first...span.last {
            let len = lineLength(line) + (line == span.first ? 0 : 1)
            if used + len > budget, line > span.first { last = line - 1; break }
            used += len
        }
        let range = s.range(lines: span.first, last) ?? span.range
        return OwlChatContext(scope: scope, range: range, firstLine: span.first, lastLine: last, totalLines: s.countedLines,
                              numbered: s.numbered(lines: span.first, last), truncated: last < span.last)
    }
}

// MARK: - Quick actions

/// The panel's one-click questions. Each is a fixed, tested instruction
/// (OwlPrompts in CedricAI), which small models follow far better than
/// free text, and a small subset of the tools.
public enum OwlQuickAction: String, Sendable, CaseIterable {
    case explain, summarise, findProblems, rewrite, addComments
    /// Code: the selection, or the caret's line, explained.
    case explainLine
    /// Scripts: the offline scan (`ScriptSafety`), then the model's review.
    case scriptSafety

    public func title(prose: Bool) -> String {
        switch self {
        case .explainLine: return String(localized: "Explain Line")
        case .scriptSafety: return String(localized: "Check for Risks")
        case .explain: return String(localized: "Explain")
        case .summarise: return String(localized: "Summarize")
        case .findProblems: return String(localized: "Find Problems")
        case .rewrite: return prose ? String(localized: "Rewrite") : String(localized: "Simplify")
        case .addComments: return String(localized: "Add Comments")
        }
    }

    /// The answer is an edit (a proposal shown as a diff), not just words.
    public var proposesEdit: Bool { self == .rewrite || self == .addComments }

    /// Offered for this document: Summarise and Rewrite read prose; Explain
    /// Line and the script check are for code (the check only for scripts).
    public func isOffered(prose: Bool, language: Language) -> Bool {
        switch self {
        case .summarise: return prose
        case .addComments, .explainLine: return !prose
        case .scriptSafety: return !prose && ScriptSafety.isScript(language)
        default: return true
        }
    }

    /// The tools the model may use for this action.
    public var tools: [OwlToolName] {
        switch self {
        case .explain: return [.getLines, .searchDocument, .getOutline]
        case .summarise: return [.getOutline, .getLines, .documentStats]
        case .findProblems: return [.getLines, .searchDocument, .checkDocument]
        case .rewrite: return [.getSelection, .getLines, .proposeEdit]
        case .addComments: return [.getLines, .proposeEdit]
        case .explainLine: return [.getLines, .searchDocument]
        case .scriptSafety: return [.getLines, .searchDocument]
        }
    }
}

// MARK: - Tools

public enum OwlToolName: String, Sendable, CaseIterable {
    case getSelection = "get_selection"
    case getLines = "get_lines"
    case searchDocument = "search_document"
    case getOutline = "get_outline"
    case documentStats = "document_stats"
    case proposeEdit = "propose_edit"
    /// The offline checks' current findings (OwlChecks): writing checks,
    /// code checks, grammar (and Style Check when it is on).
    case checkDocument = "check_document"
    /// One Markdown section, by its heading (a close match counts); the
    /// headings when none matches.
    case readSection = "read_section"
    /// Renders the document's picture and reads it with Apple Vision, on
    /// this Mac (CedricAI's `OwlVision`). Offered only for a document that
    /// draws a picture (`OwlPicture`); `OwlTools.run` can't run it (no
    /// renderer here): the toolbox does.
    case describeImage = "describe_image"
}

/// Documents that draw a picture: an SVG is text (XML) that the preview
/// renders. Ask Cedric offers describe_image for these only.
public enum OwlPicture {
    public static func isPicture(fileName: String?) -> Bool {
        guard let fileName else { return false }
        return ["svg", "svgz"].contains((fileName as NSString).pathExtension.lowercased())
    }
}

/// A tool as the model sees it: a name, one line of description and a
/// JSON schema for its arguments.
public struct OwlToolSpec: Sendable, Equatable {
    public let name: OwlToolName
    public let description: String
    /// A JSON-schema object: {"type":"object","properties":{…},"required":[…]}.
    public let parameters: OwlJSON
}

/// A call the model asked for.
public struct OwlToolCall: Sendable, Equatable {
    public var id: String
    public var name: String
    public var arguments: OwlJSON

    public init(id: String = "", name: String, arguments: OwlJSON = .object([:])) {
        self.id = id; self.name = name; self.arguments = arguments
    }
}

/// An edit the model proposed: shown as a diff card, applied only by the
/// user's click, as one undo step. Two kinds of anchor:
///
/// - `.text` (propose_edit, 0.4.1): the exact text to find and its
///   replacement. It applies only while `original` occurs exactly once in
///   the document as it is now, wherever that is; edits elsewhere don't
///   matter, an edit that touches it (or makes it ambiguous) makes it stale.
/// - `.lines` (a quick action's ``` block): the lines the model was shown;
///   it applies only while the document is unchanged since asking.
public struct OwlEditProposal: Sendable, Equatable {
    public enum Anchor: String, Sendable, Equatable { case text, lines }

    /// Where the proposal stands against the live document.
    public enum ApplyState: Sendable, Equatable {
        /// Applies to this range of the live text.
        case ready(NSRange)
        /// The text changed under it, or isn't unique ("ask again").
        case stale
        /// The document can't be edited (read-only tab, iOS read mode).
        case readOnly
        /// The edit's validation found a hard problem (`OwlEditCheck`):
        /// "Doesn't parse: …". Apply stays off, and Apply Anyway… is offered
        /// (the text is there and can be edited: else `.stale`, `.readOnly`).
        case failsValidation(String)
    }

    /// Why propose_edit refused a find/replace pair.
    public enum Refusal: Error, Sendable, Equatable {
        case empty, tooLong, notFound, notUnique, noChange
    }

    /// Document range (UTF-16) in the snapshot of the text being replaced.
    public let range: NSRange
    /// The text replaced (`.text`: the model's `find`).
    public let original: String
    public let replacement: String
    public let reason: String
    public let firstLine: Int
    public let lastLine: Int
    /// The snapshot's edit generation.
    public let generation: Int
    public let anchor: Anchor
    // A find can deliberately start or end inside a word. Protect only the boundaries it had.
    private var requiresStartBoundary = false
    private var requiresEndBoundary = false
    /// The edit validation's verdict (`OwlEditValidation`); clean unless
    /// the propose_edit handler or the quick action's block path set it.
    public var check: OwlEditCheck = .clean
    /// The language and file type `check` was worked out for (`validate`,
    /// `revalidated`); nil when not recorded. A different one in the tab
    /// (the status-bar language changed) makes the verdict stale, as an
    /// edit does.
    public var checkedAs: OwlEditValidation.Target?
    /// The request was to add lines: the check requires the edit to keep every line it covers (cedric-use-19).
    public var insertionOnly = false
    /// A selection Ask: the selected lines' text and range when it was proposed. Apply searches for `original`
    /// only inside where that text is now (never elsewhere); nil for the other scopes.
    public var scopeText: String?
    public var scopeRange: NSRange?
    /// Hashes of the text before and after `scopeRange` when it was proposed (or last followed, `following`): the selected text found again after an
    /// edit counts only where it moved with everything above it (typing below) or below it (typing above), never a
    /// copy of it elsewhere when the selection itself was edited (`textHits`).
    public var scopeHead: Int?
    public var scopeTail: Int?
    /// How much text came after `scopeRange` when it was proposed.
    public var scopeTailLength: Int?

    /// Confines the proposal to the characters `box` of `text`, the selection it was proposed in.
    public mutating func confine(to box: NSRange, in text: NSString) {
        scopeText = text.substring(with: box)
        scopeRange = box
        scopeHead = Self.sideHash(text, NSRange(location: 0, length: box.location))
        scopeTail = Self.sideHash(text, NSRange(location: NSMaxRange(box), length: text.length - NSMaxRange(box)))
        scopeTailLength = text.length - NSMaxRange(box)
    }

    static func sideHash(_ text: NSString, _ r: NSRange) -> Int {
        var h = Hasher()
        h.combine(r.length)
        h.combine(text.substring(with: r))
        return h.finalize()
    }

    public init(range: NSRange, original: String, replacement: String, reason: String,
                firstLine: Int, lastLine: Int, generation: Int, anchor: Anchor = .lines) {
        // Text that goes into the user's file never holds the unread-line marker (`OwlCitations.flag`): a model that
        // echoes it from the history it was sent loses it here, unless the text it replaces already held it.
        self.range = range; self.original = original; self.reason = reason
        self.replacement = replacement.contains(OwlCitations.flag) && !original.contains(OwlCitations.flag)
            ? OwlCitations.hidingFlags(replacement) : replacement
        self.firstLine = firstLine; self.lastLine = lastLine; self.generation = generation; self.anchor = anchor
    }

    /// Lines `first...last` of the snapshot replaced by `text`; nil when
    /// the lines don't exist, the edit is empty or no change, or too big.
    public static func lines(_ first: Int, _ last: Int, with text: String, reason: String = "",
                             in s: OwlDocumentSnapshot) -> OwlEditProposal? {
        guard first >= 1, last >= first, first <= s.lineCount, last - first < OwlTools.maxEditLines,
              (text as NSString).length <= OwlTools.maxEditLength,
              let r = s.range(lines: first, min(last, s.lineCount)) else { return nil }
        let original = s.substring(r)
        var replacement = text
        // Models often end with a newline the range doesn't have.
        if replacement.hasSuffix("\n"), !original.hasSuffix("\n") { replacement.removeLast() }
        replacement = keepingFinalBreak(replacement, of: original)
        guard replacement != original else { return nil }
        return OwlEditProposal(range: r, original: original, replacement: replacement, reason: reason,
                               firstLine: first, lastLine: min(last, s.lineCount), generation: s.generation)
    }

    /// The exact characters `r` of the snapshot (a selection Ask's selected text) replaced by `text`; nil when
    /// `r` is empty or out of the text, the edit is no change, or too big. Apply needs `r` to still hold that
    /// text in the same generation, so it can never reach the unselected rest of a line (astra-301).
    public static func replacing(_ r: NSRange, with text: String, reason: String = "",
                                 in s: OwlDocumentSnapshot) -> OwlEditProposal? {
        guard r.length > 0, NSMaxRange(r) <= s.length, (text as NSString).length <= OwlTools.maxEditLength else { return nil }
        let span = s.lineSpan(r)
        guard span.last - span.first < OwlTools.maxEditLines else { return nil }
        let original = s.substring(r)
        var replacement = text
        if replacement.hasSuffix("\n"), !original.hasSuffix("\n") { replacement.removeLast() }
        replacement = keepingFinalBreak(replacement, of: original)
        guard replacement != original else { return nil }
        var p = OwlEditProposal(range: r, original: original, replacement: replacement, reason: reason,
                                firstLine: span.first, lastLine: span.last, generation: s.generation)
        p.confine(to: r, in: s.text as NSString)
        return p
    }

    /// `replacement` holds a token, a key or a [secret-N] placeholder that `original` doesn't have: an edit may keep one
    /// where it is, never add one, and never put a placeholder in a token's place.
    public static func addsSecret(_ replacement: String, over original: String, in s: OwlDocumentSnapshot) -> Bool {
        SecretMask.matches(in: replacement).contains { !original.contains((replacement as NSString).substring(with: $0.range)) }
            || (SecretMask.containsPlaceholder(replacement) && !SecretMask.containsPlaceholder(original)
                && !SecretMask.containsPlaceholder(s.text))
    }

    /// The least a fenced block must be of the lines it would replace (by
    /// length, blank space aside) when it is not the same kind of text.
    public static let minimumFenceShare = 0.5

    /// Whether the code block a quick action answered with (no propose_edit
    /// call) can stand for lines `first...last` of the snapshot. `tag` is
    /// the fence's info string ("swift", "").
    ///
    /// The rule is about kind, not size, so "make this shorter" keeps its card:
    /// - A fence of the same kind as the lines (code over code, prose over
    ///   prose) gets a card. Two guards for code over code, since the bug was
    ///   one function replacing a whole context of others: refuse when the
    ///   lines declare two or more functions or types and the fence names
    ///   fewer than half of them, or when the fence is under a tenth of 20 or
    ///   more lines.
    /// - A fence of the other kind (a code block over a prose selection, or
    ///   prose over code) needs at least `minimumFenceShare` of their length.
    /// The answer still shows the code when no card is made.
    public static func fenceCanReplace(_ block: String, tag: String? = nil, lines first: Int, _ last: Int,
                                       in s: OwlDocumentSnapshot) -> Bool {
        guard first >= 1, last >= first, let r = s.range(lines: first, min(last, s.lineCount)) else { return false }
        return fenceCanReplace(block, tag: tag, span: s.substring(r), lineCount: last - first + 1, language: s.language)
    }

    /// The same rule for the exact characters `r` (a selection Ask's fence replaces only the selected text).
    public static func fenceCanReplace(_ block: String, tag: String? = nil, range r: NSRange, in s: OwlDocumentSnapshot) -> Bool {
        guard r.length > 0, NSMaxRange(r) <= s.length else { return false }
        let lines = s.lineSpan(r)
        return fenceCanReplace(block, tag: tag, span: s.substring(r), lineCount: lines.last - lines.first + 1, language: s.language)
    }

    private static func fenceCanReplace(_ block: String, tag: String?, span: String, lineCount: Int, language: String) -> Bool {
        func size(_ t: String) -> Int { t.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count }
        let original = size(span)
        guard original > 0 else { return true }
        let new = size(block)
        guard new > 0 else { return false }
        let spanIsCode = readsAsCode(span, language: language)
        let fenceIsCode = readsAsCode(block, tag: tag)
        if spanIsCode != fenceIsCode { return Double(new) >= minimumFenceShare * Double(original) }
        guard spanIsCode else { return true }
        let wanted = declaredNames(span)
        if wanted.count >= 2 {
            let have = declaredNames(block)
            return Double(wanted.intersection(have).count) >= 0.5 * Double(wanted.count)
        }
        return !(lineCount >= 20 && Double(new) < 0.1 * Double(original))
    }

    private static let proseTags: Set<String> = ["", "text", "txt", "plain", "plaintext", "markdown", "md"]

    /// Code by the fence's language tag, or by what its lines look like; for
    /// the lines of a document, by its language (Plain Text and Markdown go
    /// by what the lines look like).
    private static func readsAsCode(_ text: String, tag: String? = nil, language: String? = nil) -> Bool {
        if let tag, !proseTags.contains(tag.trimmingCharacters(in: .whitespaces).lowercased()) { return true }
        if let language, let l = Language(rawValue: language), l != .plain, l != .markdown { return true }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return false }
        return Double(lines.filter(ProseDetector.looksLikeCode).count) >= 0.5 * Double(lines.count)
    }

    /// Names after func, class, struct, enum, protocol, extension, def, function, fn, interface.
    private static func declaredNames(_ text: String) -> Set<String> {
        guard let re = try? NSRegularExpression(pattern: #"\b(?:func|class|struct|enum|protocol|extension|actor|def|function|fn|interface)\s+([A-Za-z_]\w*)"#) else { return [] }
        let ns = text as NSString
        return Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
    }

    /// Try the literal find first. If every non-empty find line is numbered,
    /// also try without its numbers. Only strip the replacement on that
    /// fallback, and only if every non-empty replacement line is numbered.
    /// Retry either form without a final newline if needed.
    public static func anchored(find: String, replace: String, reason: String = "",
                                in s: OwlDocumentSnapshot) -> Result<OwlEditProposal, Refusal> {
        anchored(find: find, replace: replace, reason: reason, in: s, findLimit: OwlTools.maxFindLength)
    }

    fileprivate static func anchored(find: String, replace: String, reason: String,
                                     in s: OwlDocumentSnapshot, findLimit: Int) -> Result<OwlEditProposal, Refusal> {
        // The document's text holds only LF (TextCodec.decode normalizes a file's CRLF or CR to LF; save writes the file's
        // ending back), so a find the model copied with CRLF is compared as LF and matches the buffer's own text. The
        // replacement stays as the model gave it; `insertion` is what goes into the buffer (fable-16, sonnet-03).
        let find = lineFeeds(find)
        guard !find.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.empty) }
        guard (find as NSString).length <= findLimit, (replace as NSString).length <= OwlTools.maxReplaceLength
        else { return .failure(.tooLong) }
        let text = s.text as NSString
        var tries: [(find: String, replace: String)] = [(find, replace)]
        let bare = OwlTools.stripLineNumbers(find)
        if bare != find { tries.append((bare, OwlTools.stripLineNumbers(replace))) }
        for t in tries where t.find.hasSuffix("\n") && t.find.count > 1 {
            tries.append((String(t.find.dropLast()), lineFeeds(t.replace).hasSuffix("\n") ? String(t.replace.dropLast()) : t.replace))
        }
        var ambiguous = false
        for t in tries {
            let hits = occurrences(of: t.find, in: text)
            if hits.count > 1 { ambiguous = true; continue }
            guard let r = hits.first else { continue }
            var replacement = t.replace
            // "\r\n" is one Character, so a CRLF break is looked for in the LF reading.
            if lineFeeds(replacement).hasSuffix("\n"), !t.find.hasSuffix("\n") {
                // A trailing newline the model adds to a changed replacement is dropped. One added to an otherwise
                // unchanged find is the request for a line break after it, and stays (fable-16).
                let stripped = String(replacement.dropLast())
                if lineFeeds(stripped) != t.find { replacement = stripped }
            }
            replacement = keepingFinalBreak(replacement, of: t.find)
            guard lineFeeds(replacement) != t.find else { return .failure(.noChange) }
            let first = s.lineNumber(at: r.location)
            let last = s.lineNumber(at: max(r.location, NSMaxRange(r) - 1))
            let why = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(OwlTools.maxReasonLength))
            var p = OwlEditProposal(range: r, original: t.find, replacement: replacement, reason: why,
                                    firstLine: first, lastLine: last, generation: s.generation, anchor: .text)
            p.requiresStartBoundary = !insideWord(at: r.location, in: text)
            p.requiresEndBoundary = !insideWord(at: NSMaxRange(r), in: text)
            return .success(p)
        }
        return .failure(ambiguous ? .notUnique : .notFound)
    }

    /// The old text ends in a line break and the new text doesn't: the
    /// break stays, or the next line was joined on without the card's diff
    /// showing it (astra-477). Empty new text deletes the line, break and all.
    static func keepingFinalBreak(_ replacement: String, of original: String) -> String {
        guard original.hasSuffix("\n"), !replacement.isEmpty, !lineFeeds(replacement).hasSuffix("\n") else { return replacement }
        return replacement + "\n"
    }

    /// `text` with every CRLF and lone CR read as LF.
    public static func lineFeeds(_ text: String) -> String {
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Where `needle` occurs in `text` (overlapping matches count), at most
    /// `limit` of them: two are enough to know it isn't unique. A hit that
    /// splits a grapheme cluster does not count, and the search keeps going.
    public static func occurrences(of needle: String, in text: NSString, limit: Int = 2) -> [NSRange] {
        let n = (needle as NSString).length
        guard n > 0, n <= text.length else { return [] }
        var out: [NSRange] = []
        var at = 0
        while out.count < limit, at + n <= text.length {
            let r = text.range(of: needle, options: .literal, range: NSRange(location: at, length: text.length - at))
            if r.location == NSNotFound { break }
            // `.literal` can land inside a composed character (e + U+0301).
            // Count the hit only when it already sits on grapheme boundaries.
            if text.rangeOfComposedCharacterSequences(for: r) == r {
                out.append(r)
            }
            at = r.location + 1
        }
        return out
    }

    /// Against the live document: where it applies, or why it can't.
    public func state(text: NSString, generation: Int, readOnly: Bool = false) -> ApplyState {
        if readOnly { return .readOnly }
        switch anchor {
        case .text:
            let hits = textHits(in: text, generation: generation)
            return hits.count == 1 ? validated(.ready(hits[0])) : .stale
        case .lines:
            guard generation == self.generation, NSMaxRange(range) <= text.length,
                  text.substring(with: range) == original else { return .stale }
            return validated(.ready(range))
        }
    }

    /// What a stale card says: its own wording when the proposal is confined to a selection.
    public static let staleMessage = String(localized: "Text changed or isn’t unique; ask again.")
    public static let staleSelectionMessage = String(localized: "The selected text changed or now appears more than once; ask again.")
    public var staleText: String { scopeText == nil ? Self.staleMessage : Self.staleSelectionMessage }

    /// Where `original` is in the live text (at most two hits). A selection proposal looks only inside the
    /// selected text, found again when the document has changed; none when that text is gone.
    /// Found again counts only where the selection moved to: everything before it unchanged (typing below it) or
    /// everything after it unchanged (typing above it). A copy elsewhere, after the selection itself was edited, is
    /// never taken for it: that is stale.
    public func textHits(in text: NSString, generation: Int) -> [NSRange] {
        guard scopeText != nil, scopeRange != nil else {
            return checkingBoundaries(Self.occurrences(of: original, in: text), in: text)
        }
        guard let window = scopeNow(in: text, generation: generation) else { return [] }
        let inside = text.substring(with: window) as NSString
        let hits = Self.occurrences(of: original, in: inside).map { NSRange(location: $0.location + window.location, length: $0.length) }
        return checkingBoundaries(hits, in: text)
    }

    /// This proposal with its selection remembered where it is in `text` now, and with the text around it as it is
    /// now. Kept after each pause in typing, so an edit above the selection and a later one below it are each
    /// followed; compared with the text as it was at first, both sides would have changed (astra-788). The proposal
    /// itself when it isn't confined to a selection, or the selection can't be told.
    public func following(text: NSString, generation: Int) -> OwlEditProposal {
        guard generation != self.generation, let now = scopeNow(in: text, generation: generation) else { return self }
        var p = self
        p.confine(to: now, in: text)
        return p
    }

    /// Where the selection the proposal is confined to is in `text`; nil when that can't be told.
    private func scopeNow(in text: NSString, generation: Int) -> NSRange? {
        guard let scopeText, let scopeRange else { return nil }
        var window = scopeRange
        if generation != self.generation || NSMaxRange(scopeRange) > text.length || text.substring(with: scopeRange) != scopeText {
            guard let scopeHead, let scopeTail, let scopeTailLength else { return nil }
            // The place the selection has if only text below it changed, and if only text above it did. The selected
            // text may be elsewhere too (a lone `}`): these two places are the only ones looked at (astra-788).
            func at(_ location: Int) -> NSRange? {
                let w = NSRange(location: location, length: scopeRange.length)
                guard location >= 0, NSMaxRange(w) <= text.length, text.substring(with: w) == scopeText,
                      text.rangeOfComposedCharacterSequences(for: w) == w else { return nil }
                return w
            }
            let below = at(scopeRange.location).flatMap {
                Self.sideHash(text, NSRange(location: 0, length: $0.location)) == scopeHead ? $0 : nil
            }
            let above = at(text.length - scopeTailLength - scopeRange.length).flatMap {
                Self.sideHash(text, NSRange(location: NSMaxRange($0), length: scopeTailLength)) == scopeTail ? $0 : nil
            }
            // Positional: each side's hash includes its length, so a head match means the hit starts exactly where the
            // selection did, and a tail match means it ends exactly where the selection did. Accepted edge (HK-47
            // 2026-12-11): if the selection was deleted entirely next to an identical copy, that copy is taken. The
            // document is byte-identical either way, the edit lands at the selection's old position, and the user sees
            // the diff card before Apply.
            // Both, in two places: a copy was put in beside it, and nothing says which is which.
            guard let w = below ?? above, above == nil || above == w else { return nil }
            window = w
        }
        return window
    }

    private static func insideWord(at offset: Int, in text: NSString) -> Bool {
        offset > 0 && offset < text.length && Occurrences.isWordUnit(text.character(at: offset - 1))
            && Occurrences.isWordUnit(text.character(at: offset))
    }

    // Check the unique hit in document coordinates, including neighbors outside a selection.
    // Filtering before counting could turn an ambiguous match into a unique one.
    func checkingBoundaries(_ hits: [NSRange], in text: NSString) -> [NSRange] {
        guard hits.count == 1, let hit = hits.first else { return hits }
        if requiresStartBoundary && Self.insideWord(at: hit.location, in: text) { return [] }
        if requiresEndBoundary && Self.insideWord(at: NSMaxRange(hit), in: text) { return [] }
        return hits
    }

    /// A ready state, unless the validation failed (then Apply stays off).
    func validated(_ s: ApplyState) -> ApplyState {
        if case .ready = s, let why = check.failureText { return .failsValidation(why) }
        return s
    }

    /// The same edit without the validation's verdict, for Apply Anyway…: the check can be wrong, and the person
    /// asked for the edit. A changed text or a read-only document still refuses it (`state`).
    public var ignoringCheck: OwlEditProposal {
        var p = self
        p.check = .clean
        return p
    }

    /// Apply may be offered: ready, and nothing hard found by the validation.
    public func canApply(text: NSString, generation: Int, readOnly: Bool = false) -> Bool {
        if case .ready = state(text: text, generation: generation, readOnly: readOnly) { return true }
        return false
    }

    /// The edit can be applied to the live document now (`state`).
    public func isCurrent(text: NSString, generation: Int) -> Bool {
        if case .ready = state(text: text, generation: generation) { return true }
        return false
    }

    /// Overlaps `other` in the snapshot both were made from.
    public func overlaps(_ other: OwlEditProposal) -> Bool {
        NSIntersectionRange(range, other.range).length > 0 || range.location == other.range.location
    }

    /// What goes into the document for `replacement`: the buffer holds LF only (a CRLF or CR file is read as LF and written
    /// back with its own ending on save), so a CR the model wrote would save as a doubled or stray one (sonnet-03).
    public var insertion: String { Self.lineFeeds(replacement) }

    /// The diff rows (LineDiff) between the original and what will be inserted.
    public var diffLines: [(kind: LineDiff.RowKind, text: String)] {
        let new = insertion
        let a = LineDiff.lines(original)
        var b = LineDiff.lines(new)
        // A line break added at the end is a row of its own: it is what the edit adds (hunt30-23).
        if new.hasSuffix("\n"), !original.hasSuffix("\n") { b.append("") }
        var out: [(LineDiff.RowKind, String)] = []
        // By exact characters: "é" stored another way is a change the edit makes (hunt30-24).
        for row in LineDiff.rows(LineDiff.diffTextWithStatus(a, b).ops) {
            switch row.kind {
            case .same: out.append((.same, a[row.left!]))
            case .removed: out.append((.removed, a[row.left!]))
            case .added: out.append((.added, b[row.right!]))
            case .changed:
                out.append((.removed, a[row.left!]))
                out.append((.added, b[row.right!]))
            }
        }
        return out
    }

    /// "- old" / "+ new" / "  same", for the transcript's Markdown copy.
    public var unifiedText: String {
        diffLines.map { ($0.kind == .removed ? "- " : $0.kind == .added ? "+ " : "  ") + $0.text }.joined(separator: "\n")
    }
}

/// What a tool returned: text for the model, and possibly a proposal.
public struct OwlToolResult: Sendable, Equatable {
    public var text: String
    public var proposal: OwlEditProposal?
    /// One line for the transcript ("Looked at lines 40–80").
    public var summary: String
    public var ok: Bool
    /// The document lines the model was shown in full (get_lines), for
    /// what Cedric says he has seen.
    public var lines: ClosedRange<Int>?
    /// The line numbers of the numbered document rows ("12| text") this
    /// result was built with. Only these count as shown: a "31| …" that
    /// came from inside a row's or a key's text (an outline's JSON key
    /// with a newline in it) is not a row the tool emitted.
    public var rows: IndexSet

    public init(text: String, proposal: OwlEditProposal?, summary: String, ok: Bool, lines: ClosedRange<Int>? = nil,
                rows: IndexSet = IndexSet()) {
        self.text = text; self.proposal = proposal; self.summary = summary; self.ok = ok; self.lines = lines
        self.rows = rows
    }
}

/// The owl's v1 tools. All read the frozen snapshot; none touches the
/// network, a shell or any file; `propose_edit` only proposes. Output is
/// capped so a tool can't flood a 4K-token context.
public enum OwlTools {
    public static let maxOutputBytes = 1500
    public static let maxLines = 120
    public static let maxMatches = 20
    public static let maxPatternLength = 200
    /// A model-written regular expression: shorter, and a time limit on the search.
    public static let maxRegexLength = 100
    public static let searchTimeLimit: TimeInterval = 0.5
    /// Tool rounds per question, then the model must answer.
    public static let maxRounds = 3
    /// Calls honoured per round (more are refused).
    public static let maxCallsPerRound = 4
    public static let maxEditLines = 400
    public static let maxEditLength = 32_768
    /// propose_edit (UTF-16 units): the text to find, its replacement, the reason.
    /// Short enough that the card can show the whole replacement for review.
    public static let maxFindLength = 2_000
    public static let maxReplaceLength = 2_000
    public static let maxReasonLength = 120
    /// Edits proposed per answer; more are refused.
    public static let maxProposals = 5

    public static func spec(_ name: OwlToolName) -> OwlToolSpec {
        func obj(_ props: [String: OwlJSON], required: [String]) -> OwlJSON {
            .object(["type": .string("object"), "properties": .object(props), "required": .array(required.map { .string($0) })])
        }
        let int: OwlJSON = .object(["type": .string("integer")])
        let str: OwlJSON = .object(["type": .string("string")])
        switch name {
        case .getSelection:
            return OwlToolSpec(name: name, description: "The user's selected text, with line numbers.", parameters: obj([:], required: []))
        case .getLines:
            return OwlToolSpec(name: name, description: "Lines start to end of the document (1-based, at most 120), with line numbers.",
                               parameters: obj(["start": int, "end": int], required: ["start", "end"]))
        case .searchDocument:
            return OwlToolSpec(name: name, description: "Finds lines containing query (regex if regex is true); returns line numbers and text.",
                               parameters: obj(["query": .object(["type": .string("string"), "maxLength": .number(Double(maxPatternLength))]),
                                                "regex": .object(["type": .string("boolean")])], required: ["query"]))
        case .getOutline:
            return OwlToolSpec(name: name, description: "The whole document's headings or top-level structure, with line numbers; for Markdown also how many list items and table rows each section and the whole document have.", parameters: obj([:], required: []))
        case .documentStats:
            return OwlToolSpec(name: name, description: "Words, lines, characters, language and file name of the document.", parameters: obj([:], required: []))
        case .proposeEdit:
            return OwlToolSpec(name: name, description: "Proposes replacing the exact text find (copied from the document without line numbers, long enough to occur only once) with replace. It only proposes: the user reviews and applies it. One call per separate change.",
                               parameters: obj(["find": str, "replace": str,
                                                "reason": .object(["type": .string("string"), "maxLength": .number(Double(maxReasonLength))])],
                                               required: ["find", "replace", "reason"]))
        case .checkDocument:
            return OwlToolSpec(name: name, description: "Problems Owlink's offline checks found in the document (links, headings, footnotes, code rules, grammar), with line numbers.",
                               parameters: obj([:], required: []))
        case .readSection:
            return OwlToolSpec(name: name, description: "The text of one Markdown section, found by its heading (a close match is enough), with line numbers.",
                               parameters: obj(["heading": .object(["type": .string("string"), "maxLength": .number(Double(maxPatternLength))])], required: ["heading"]))
        case .describeImage:
            return OwlToolSpec(name: name, description: "Looks at the picture this document draws (rendered on this Mac): what it shows, any text in it, its size and colours.",
                               parameters: obj([:], required: []))
        }
    }

    public static func specs(_ names: [OwlToolName]) -> [OwlToolSpec] { names.map(spec) }

    /// The tools offered for a typed question (a model trusted with tools):
    /// get_lines, search_document and get_outline always, and each other
    /// tool only when the question or the document calls for it, so a
    /// small model chooses among few (Apple's TN3193: 3–5 tools at most)
    /// and a document's text can't talk the model into an edit nobody
    /// asked for. The tool eval offers the same set (`OwlToolEval`).
    /// Tools whose result holds text or facts from the whole document: not offered when the scope is a selection.
    public static let readsOutsideTheSelection: Set<OwlToolName> = [.getLines, .searchDocument, .getOutline, .documentStats,
                                                                    .checkDocument, .readSection, .describeImage]

    public static func typedTools(question: String, snapshot s: OwlDocumentSnapshot) -> [OwlToolName] {
        let q = question.lowercased()
        let words = Set(q.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty })
        var out: [OwlToolName] = [.getLines, .searchDocument, .getOutline]
        if s.hasSelection || !words.isDisjoint(with: ["select", "selected", "selection", "highlighted"]) { out.insert(.getSelection, at: 0) }
        if !words.isDisjoint(with: statsWords) || q.contains("how many") || q.contains("how long") || q.contains("file name") {
            out.append(.documentStats)
        }
        if OwlChecks.asksAboutProblems(question) { out.append(.checkDocument) }
        if asksAboutSection(words, snapshot: s) { out.append(.readSection) }
        if asksForChange(question) {
            out.append(.proposeEdit)
            // An edit request keeps to five tools: get_lines finds the text to
            // change; the outline goes first, then the stats, the section, the search.
            for spare in [OwlToolName.getOutline, .documentStats, .readSection, .searchDocument] where out.count > 5 {
                out.removeAll { $0 == spare }
            }
        }
        return out
    }

    /// The question asks for a change to the text ("Rewrite line 3",
    /// "Can you fix the typo?", "In helper10, change the multiplier…",
    /// "Translate this paragraph", "Format this as a table",
    /// "clean up the second paragraph"):
    /// some clause starts with an edit verb, after polite fillers ("please",
    /// "could you", "I want you to"). A question about the text ("Is line 3
    /// correct?", "What would you change?", "How do I fix it?") is not one,
    /// and neither is translating or formatting a phrase the question itself
    /// gives ("Translate 'good morning' into French", "Format of the dates?").
    /// Only then is propose_edit offered, so a question can't turn into an
    /// edit, and the document's text can't ask for one either.
    public static func asksForChange(_ question: String) -> Bool {
        let clauses = question.lowercased().components(separatedBy: CharacterSet(charactersIn: ".,;:!?\n()"))
        for clause in clauses {
            let words = clause.components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'’")).inverted)
                .filter { !$0.isEmpty }
            guard let verb = words.first(where: { !changeFillers.contains($0) }) else { continue }
            if editVerbs.contains(verb), (verb != "translate" && verb != "format") || pointsAtOpenText(words) { return true }
            if ticksOff(verb, words) { return true }
        }
        return false
    }

    /// "check off the first task", "cross out line 3", "mark it as done": edits only with the words that make them one
    /// ("check the spelling" and "check for off-by-one errors" are questions).
    private static func ticksOff(_ verb: String, _ words: [String]) -> Bool {
        switch verb {
        case "check": return zip(words, words.dropFirst() + [""]).contains { $0 == "off" && $1 != "by" }
        case "cross": return words.contains("off") || words.contains("out")
        case "mark": return !words.allSatisfy { !["done", "complete", "completed", "finished", "undone", "incomplete", "unfinished"].contains($0) }
        default: return false
        }
    }

    /// "translate" and "format" edit the open text when the clause points at
    /// it ("this", "paragraph", "line", "heading"). A phrase supplied in the
    /// question ("translate 'good morning' into French", "translate hello",
    /// "format of the dates") does not. Quotes stay stuck to the words they
    /// wrap, so they are not a pointer.
    private static func pointsAtOpenText(_ words: [String]) -> Bool {
        let points: Set<String> = ["this", "that", "it", "these", "those", "paragraph", "paragraphs", "line", "lines",
                                   "sentence", "sentences", "heading", "headings", "section", "sections", "text",
                                   "document", "selection", "title", "intro", "passage", "note", "notes", "file",
                                   "page", "word", "words", "list", "table", "column", "columns", "block"]
        return words.contains { points.contains($0) }
    }

    /// Words before the verb of a request ("please could you just …").
    static let changeFillers: Set<String> = ["please", "pls", "can", "could", "would", "will", "you", "kindly", "now", "then", "also", "just",
                                             "and", "so", "ok", "okay", "hey", "cedric", "help", "me", "let's", "lets", "let", "us", "go",
                                             "ahead", "try", "to", "i", "i'd", "i’d", "id", "want", "like", "need", "we", "first", "next", "finally"]
    /// Verbs that ask for an edit when they start a clause.
    static let editVerbs: Set<String> = ["change", "edit", "rewrite", "rename", "replace", "fix", "correct", "propose", "update",
                                         "add", "insert", "remove", "delete", "make", "convert", "shorten", "lengthen", "reword",
                                         "rephrase", "simplify", "improve", "reformat", "capitalize", "capitalise", "swap", "sort",
                                         "tidy", "polish", "proofread", "tighten", "trim", "condense", "expand",
                                         "turn", "set", "move", "put", "uncomment", "indent", "spell", "punctuate",
                                         "translate", "format", "wrap", "merge", "split", "bold", "clean", "tick", "untick", "uncheck"]

    /// "12| text" lines → "text", only when every non-empty line has a number.
    public static func stripLineNumbers(_ s: String) -> String {
        let prefix = /\s*\d+\| ?/
        var result = ""
        var start = s.startIndex
        // Copy the original separators, including blank lines, between prefixes.
        for line in s.split(whereSeparator: \.isNewline) {
            guard let match = line.prefixMatch(of: prefix) else { return s }
            result += s[start..<line.startIndex]
            start = match.range.upperBound
        }
        result += s[start...]
        return result
    }

    /// A fenced rewrite without the "N| " the app put before each line it showed. They go only when they can't be
    /// the text's own, as in "1042| Awaiting pickup": no line of `original` starts that way, every line of the
    /// rewrite that isn't blank does, and the numbers go up from `firstLine`, or from 1 (a model that counted
    /// anew). Gaps are lines the rewrite left out, and it may be longer than the original.
    public static func stripShownLineNumbers(_ s: String, firstLine: Int, original: String) -> String {
        let prefix = /\s*(\d+)\| ?/
        for line in original.split(whereSeparator: \.isNewline) where line.prefixMatch(of: prefix) != nil { return s }
        var result = ""
        var start = s.startIndex
        var previous: Int?
        for line in s.split(whereSeparator: \.isNewline) where !line.allSatisfy(\.isWhitespace) {
            guard let match = line.prefixMatch(of: prefix), let n = Int(match.output.1),
                  previous.map({ n > $0 }) ?? (n == firstLine || n == 1) else { return s }
            result += s[start..<line.startIndex]
            start = match.range.upperBound
            previous = n
        }
        return result + s[start...]
    }

    /// Whether the coverage note applies ("I can see lines 1–40 of 111…").
    /// On by default when the question is non-empty: a missing note reads
    /// as if the whole file had been seen, which is worse than an extra
    /// note. It stays off only for a pure sum ("what is 12 times 7",
    /// "3+4*2") or an explicit translation whose source text appears
    /// nowhere in the file ("translate hello into French"). A question
    /// about the open document keeps the note ("Who wrote the first
    /// section?", "Define the selected term"), and so does a
    /// general-knowledge question ("what is the capital of France").
    /// Not the tool gate (`typedTools`).
    public static func coverageNoteApplies(_ question: String, snapshot s: OwlDocumentSnapshot) -> Bool {
        let q = question.lowercased()
        if q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if isPureArithmetic(q) { return false }
        if let sources = translationSources(q), !sources.isEmpty,
           !sources.contains(where: { documentHasWord($0, in: s.text) }) {
            return false
        }
        return true
    }

    /// A sum and nothing else: digits, an operator or an arithmetic word
    /// ("plus", "times"), and question words. "How many games per system?"
    /// is not one; neither is "how many times does Sonic appear?".
    private static func isPureArithmetic(_ question: String) -> Bool {
        let words = normalizedWords(question)
        let arith: Set<String> = ["plus", "minus", "times", "divided", "multiply", "multiplied", "multiplying",
                                  "squared", "square", "percent", "percentage", "half"]
        let hasOperator = question.range(of: #"\d\s*[+*/×÷^\-]\s*\d"#, options: .regularExpression) != nil
            || question.range(of: #"\d\s+x\s+\d"#, options: .regularExpression) != nil
        let hasNumber = words.contains { $0.allSatisfy(\.isNumber) }
        guard hasNumber, hasOperator || words.contains(where: { arith.contains($0) }) else { return false }
        let filler: Set<String> = ["what", "whats", "is", "are", "was", "how", "much", "many", "does", "do", "did",
                                   "the", "a", "an", "of", "please", "equals", "equal", "calculate", "compute",
                                   "calculation", "sum", "product", "quotient", "difference", "by", "and", "to",
                                   "it", "me", "answer", "result"]
        return words.allSatisfy { filler.contains($0) || arith.contains($0) || $0.allSatisfy(\.isNumber) }
    }

    /// Words of the text an explicit translation request asks to translate
    /// ("translate hello into French" → hello, french). nil when the
    /// question is not a translation, so the coverage note stays. An empty
    /// list means the source is a pronoun ("translate this"): not clearly
    /// unrelated.
    private static func translationSources(_ question: String) -> [String]? {
        let translation = question.range(of: #"\btranslat(?:e|ion|ing)\b"#, options: .regularExpression) != nil
            || question.range(of: #"\bhow do you say\b"#, options: .regularExpression) != nil
        guard translation else { return nil }
        let words = normalizedWords(question)
        let boilerplate: Set<String> = [
            "translate", "translation", "translating", "into", "to", "from", "in", "the", "a", "an",
            "what", "whats", "is", "are", "of", "does", "do", "how", "you", "say", "please", "word",
            "phrase", "this", "that", "it", "me", "for", "and", "its", "my", "your",
        ]
        return words.filter { $0.count >= 2 && !boilerplate.contains($0) && !$0.allSatisfy(\.isNumber) }
    }

    /// `word` as a whole word in `text` (also the form without a trailing s, so "games" matches "game").
    private static func documentHasWord(_ word: String, in text: String) -> Bool {
        if textHasWord(word, in: text) { return true }
        if word.count >= 5, word.hasSuffix("s"), !word.hasSuffix("ss") {
            return textHasWord(String(word.dropLast()), in: text)
        }
        return false
    }

    private static func textHasWord(_ word: String, in text: String) -> Bool {
        let ns = text as NSString
        guard ns.length > 0, !word.isEmpty else { return false }
        var at = 0
        while at < ns.length {
            let r = ns.range(of: word, options: .caseInsensitive, range: NSRange(location: at, length: ns.length - at))
            if r.location == NSNotFound { return false }
            let before = r.location == 0 || !isAskWordChar(ns.character(at: r.location - 1))
            let end = r.location + r.length
            let after = end >= ns.length || !isAskWordChar(ns.character(at: end))
            if before && after { return true }
            at = max(end, r.location + 1)
        }
        return false
    }

    private static func isAskWordChar(_ u: unichar) -> Bool {
        guard let s = UnicodeScalar(u) else { return false }
        return Character(s).isLetter || Character(s).isNumber
    }

    /// A Markdown document with headings, and a question that names a
    /// section ("section", "heading", "chapter"…) or a word of a heading's title.
    static func asksAboutSection(_ words: Set<String>, snapshot s: OwlDocumentSnapshot) -> Bool {
        guard isMarkdown(s) else { return false }
        let heads = MarkdownOutline.headings(in: s.text, limit: 200)
        guard !heads.isEmpty else { return false }
        if !words.isDisjoint(with: ["section", "sections", "heading", "headings", "chapter", "chapters", "part", "subsection"]) { return true }
        let titleWords = Set(heads.flatMap { normalizedWords($0.title) }.filter { $0.count >= 4 })
        return !words.isDisjoint(with: titleWords)
    }

    static func isMarkdown(_ s: OwlDocumentSnapshot) -> Bool {
        s.language == "markdown" || (s.fileName?.lowercased().hasSuffix(".md") ?? false)
    }

    static func normalizedWords(_ t: String) -> [String] {
        t.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Words in a read_section argument that aren't part of the heading.
    static let sectionFillers: Set<String> = ["the", "section", "heading", "chapter", "part", "called", "named", "a", "an", "of", "on", "about"]

    /// The best-matching heading for `query`: the same words, then one
    /// containing the other, then most words in common, then a small typo.
    /// nil when nothing is close.
    public static func matchHeading(_ query: String, _ heads: [MarkdownOutline.Heading]) -> MarkdownOutline.Heading? {
        let qw = normalizedWords(query).filter { !sectionFillers.contains($0) }
        let q = qw.joined(separator: " ")
        guard !q.isEmpty else { return nil }
        var best: (score: Double, h: MarkdownOutline.Heading)?
        for h in heads {
            let hw = normalizedWords(h.title)
            let t = hw.joined(separator: " ")
            guard !t.isEmpty else { continue }
            var score = 0.0
            if t == q { score = 100 }
            else if t.contains(q) || q.contains(t) { score = 80 - Double(abs(t.count - q.count)) / 10 }
            else {
                let common = Set(qw).intersection(hw).count
                if common > 0 { score = 60 * Double(common) / Double(max(qw.count, hw.count)) }
                let d = editDistance(q, t, limit: 3)
                if d <= max(1, min(3, q.count / 4)) { score = max(score, 50 - Double(d)) }
            }
            if score >= 30, score > (best?.score ?? 0) { best = (score, h) }
        }
        return best?.h
    }

    /// Levenshtein distance, giving up (limit + 1) once it is over `limit`.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= limit else { return limit + 1 }
        var prev = Array(0...y.count)
        for i in 1...max(1, x.count) where !x.isEmpty {
            var cur = [i] + Array(repeating: 0, count: y.count)
            var rowMin = cur[0]
            for j in stride(from: 1, through: y.count, by: 1) {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return limit + 1 }
            prev = cur
        }
        return x.isEmpty ? y.count : prev[y.count]
    }

    /// read_section: the heading's line through the line before the next
    /// heading of the same or a higher level (its subsections included),
    /// numbered and capped; the headings when none matches.
    static func readSection(_ query: String, in s: OwlDocumentSnapshot) -> OwlToolResult {
        let summary = String(localized: "Read the section “\(String(query.prefix(40)))”")
        guard isMarkdown(s) else {
            return OwlToolResult(text: "error: read_section reads Markdown sections; use get_outline and get_lines", proposal: nil, summary: summary, ok: false)
        }
        let heads = MarkdownOutline.headings(in: s.text)
        guard !heads.isEmpty else {
            return OwlToolResult(text: "This document has no headings; use get_lines or search_document.", proposal: nil, summary: summary, ok: true)
        }
        guard let h = matchHeading(query, heads), let i = heads.firstIndex(of: h) else {
            let list = heads.prefix(60).map { "\($0.line + 1)| " + String(repeating: "#", count: $0.level) + " " + $0.title }.joined(separator: "\n")
            return OwlToolResult(text: cap("No heading matches “\(query.prefix(60))”. The headings are:\n" + list), proposal: nil, summary: summary, ok: true,
                                 rows: IndexSet(heads.prefix(60).map { $0.line + 1 }))
        }
        let first = h.line + 1
        let next = heads[(i + 1)...].first { $0.level <= h.level }
        var last = next.map { $0.line } ?? s.countedLines
        last = max(first, last)
        // Trailing blank lines are not part of it.
        while last > first, s.lines.contentRange(ofLine: last - 1).length == 0 { last -= 1 }
        let body = s.numbered(lines: first, last)
        let room = maxOutputBytes - 120
        if body.utf8.count <= room {
            return OwlToolResult(text: "Section (lines \(first)-\(last)):\n" + body, proposal: nil, summary: summary, ok: true, lines: first...last,
                                 rows: IndexSet(integersIn: first...last))
        }
        // Too long: the lines that fit whole, and where the rest is.
        var shown = first, used = 0
        for l in first...last {
            let n = s.numbered(lines: l, l).utf8.count + 1
            if used + n > room { break }
            used += n
            shown = l
        }
        let text = "Section (lines \(first)-\(last)), first part:\n" + s.numbered(lines: first, shown)
            + "\n[… cut: the section goes on to line \(last); call get_lines from line \(shown + 1) for the rest]"
        return OwlToolResult(text: text, proposal: nil, summary: summary, ok: true, lines: first...shown,
                             rows: IndexSet(integersIn: first...shown))
    }

    static let statsWords: Set<String> = ["words", "characters", "chars", "count", "length", "long", "filename", "language", "size", "stats", "statistics"]
    /// Caps `s` at `maxOutputBytes` of UTF-8 on a line boundary where possible.
    public static func cap(_ s: String, bytes: Int = maxOutputBytes) -> String {
        guard s.utf8.count > bytes else { return s }
        var out = ""
        var used = 0
        for line in s.components(separatedBy: "\n") {
            let n = line.utf8.count + 1
            if used + n > bytes - 20 {
                if out.isEmpty { out = String(decoding: Array(line.utf8.prefix(bytes - 20)), as: UTF8.self) }
                break
            }
            out += (out.isEmpty ? "" : "\n") + line
            used += n
        }
        return out + "\n[… cut]"
    }

    /// Runs `call` on the snapshot. Unknown tools, bad arguments and
    /// refusals come back as `ok: false` with a short reason the model
    /// can act on.
    public static func run(_ call: OwlToolCall, on s: OwlDocumentSnapshot, allowed: Set<OwlToolName> = Set(OwlToolName.allCases),
                           inlineSelection: String? = nil, searchBudget: TimeInterval = searchTimeLimit,
                           isCancelled: @Sendable () -> Bool = { false }) -> OwlToolResult {
        func fail(_ why: String) -> OwlToolResult { OwlToolResult(text: "error: " + why, proposal: nil, summary: why, ok: false) }
        guard let name = OwlToolName(rawValue: call.name) else { return fail("unknown tool \(call.name.prefix(40))") }
        guard allowed.contains(name) else { return fail("\(name.rawValue) is not available for this question") }
        let a = call.arguments
        switch name {
        case .getSelection:
            guard s.hasSelection else { return OwlToolResult(text: "(nothing selected)", proposal: nil, summary: String(localized: "Looked at the selection"), ok: true) }
            let span = s.lineSpan(s.selection)
            let text = s.substring(s.selection)
            // Only the selected characters (astra-301), never the rest of a line the selection starts or ends inside.
            let body = text.count <= 1500
                ? "Selected text (lines \(span.first)-\(span.last)):\n" + s.numbered(s.selection)
                : "Selected text (lines \(span.first)-\(span.last)), first part:\n" + s.numbered(s.selection, through: span.first + maxLines - 1)
            return OwlToolResult(text: cap(body), proposal: nil, summary: String(localized: "Looked at the selection"), ok: true,
                                 rows: IndexSet(integersIn: span.first...max(span.first, span.last)))
        case .getLines:
            guard let start = a["start"]?.int else { return fail("get_lines needs start and end") }
            let end = a["end"]?.int ?? start
            guard start >= 1, start <= s.lineCount else { return fail("start must be 1...\(s.lineCount)") }
            let last = min(s.lineCount, max(start, min(end, start + maxLines - 1)))
            let text = s.numbered(lines: start, last)
            // A capped result showed fewer lines: count only the ones that arrived whole.
            var shown = last
            // A first line longer than the cap comes back cut in the middle: it was not read in full, so nothing counts
            // as read or shown (opus-17).
            var firstRowCut = false
            if text.utf8.count > maxOutputBytes {
                let kept = cap(text).components(separatedBy: "\n")
                firstRowCut = kept[0] != text.components(separatedBy: "\n")[0]
                shown = firstRowCut ? start - 1 : start + max(0, kept.count - 3)
            }
            return OwlToolResult(text: cap(text), proposal: nil,
                                 summary: String(localized: "Looked at lines \(start)–\(last)"), ok: true,
                                 lines: shown >= start ? start...shown : nil,
                                 rows: firstRowCut ? IndexSet() : IndexSet(integersIn: start...last))
        case .searchDocument:
            guard let q = a["query"]?.string, !q.isEmpty else { return fail("search_document needs a query") }
            guard q.count <= maxPatternLength else { return fail("query too long") }
            let regex = a["regex"]?.bool ?? false
            // The model writes the pattern, and a prompt injection in the
            // document can ask for a catastrophic one: shorter for a regex,
            // and the search stops at a time limit with an error the model
            // can act on (security review 0.2.1).
            guard !regex || q.count <= maxRegexLength else { return fail("regular expression too long (at most \(maxRegexLength) characters)") }
            let re: NSRegularExpression
            do {
                re = try NSRegularExpression(pattern: regex ? q : NSRegularExpression.escapedPattern(for: q), options: [.caseInsensitive, .anchorsMatchLines])
            } catch { return fail("not a valid regular expression") }
            let ns = s.text as NSString
            var lines: [Int] = []
            var seen = Set<Int>()
            var total = 0
            var capped = false
            let deadline = Date().addingTimeInterval(searchBudget)
            var timedOut = false
            // .reportProgress: called now and then during a long match too,
            // so a pattern that backtracks forever can be stopped.
            re.enumerateMatches(in: s.text, options: [.reportProgress], range: NSRange(location: 0, length: ns.length)) { m, _, stop in
                if Date() > deadline || isCancelled() { timedOut = true; stop.pointee = true; return }
                guard let m else { return }
                let line = s.lineNumber(at: m.range.location)
                if seen.insert(line).inserted {
                    total += 1
                    if lines.count < maxMatches { lines.append(line) }
                }
                if total > 999 { capped = true; stop.pointee = true }
            }
            if timedOut { return fail("the search took too long and was stopped; use a plain query or a simpler regular expression") }
            let summary = String(localized: "Searched for “\(String(q.prefix(40)))”")
            guard !lines.isEmpty else { return OwlToolResult(text: "no matches", proposal: nil, summary: summary, ok: true) }
            var body = lines.map { l -> String in
                let r = s.lines.contentRange(ofLine: l - 1)
                let t = s.substring(NSRange(location: r.location, length: min(r.length, 200)))
                return "\(l)| \(t)"
            }.joined(separator: "\n")
            // The count stops at 1,000 matching lines: past it the number is a floor, not the total (astra-65).
            // The count line is kept outside the cap: long hits must not push it into the cut (Grok review).
            let more = total > lines.count ? "\n(\(capped ? "at least " : "")\(total - lines.count) more lines match)" : ""
            return OwlToolResult(text: cap(body, bytes: maxOutputBytes - more.utf8.count) + more, proposal: nil, summary: summary, ok: true,
                                 rows: IndexSet(lines))
        case .getOutline:
            let o = outlineRows(s)
            return OwlToolResult(text: cap(o.text), proposal: nil, summary: String(localized: "Read the outline"), ok: true, rows: o.rows)
        case .documentStats:
            let c = TextStats.count(s.text as NSString, range: NSRange(location: 0, length: s.length))
            var body = "lines: \(s.lineCount)\ncharacters: \(c?.characters ?? s.length)\n"
            if let w = c?.words { body += "words: \(w)\n" }
            body += "language: \(Language(rawValue: s.language)?.displayName ?? s.language)\n"
            if let f = s.fileName { body += "file: \(f)\n" }
            if s.hasSelection { body += "selection: lines \(s.lineSpan(s.selection).first)-\(s.lineSpan(s.selection).last)\n" }
            return OwlToolResult(text: body, proposal: nil, summary: String(localized: "Counted the document"), ok: true)
        case .proposeEdit:
            guard case .string(let find)? = a["find"], case .string(let replace)? = a["replace"] else {
                return fail("propose_edit needs find (the exact text to change), replace and reason")
            }
            // A span the secret rule flags (or a placeholder for one) stays as it is: the edit may keep it where it is
            // in `find`, never add one where find has none.
            if OwlEditProposal.addsSecret(replace, over: find, in: s) {
                return fail("replace holds a token, key or [secret-N] placeholder that find doesn't; leave that text out of the edit")
            }
            // Rewrite Selection must echo the entire selection. Only that exact find gets more room.
            let exactInline = s.selection.length > maxFindLength && s.selection.length <= maxEditLength
                && find == inlineSelection && find.utf16.elementsEqual(s.substring(s.selection).utf16)
            let findLimit = exactInline ? s.selection.length : maxFindLength
            switch OwlEditProposal.anchored(find: find, replace: replace, reason: a["reason"]?.string ?? "", in: s, findLimit: findLimit) {
            case .failure(.empty): return fail("find is empty; copy the exact text to change from the document")
            case .failure(.tooLong): return fail("too long: find at most \(findLimit) characters, replace at most \(maxReplaceLength); propose a smaller change")
            case .failure(.notFound): return fail("find was not found; copy it exactly from the document, without the \"12| \" line numbers (call get_lines to see the text)")
            case .failure(.notUnique): return fail("find occurs more than once; include more of the surrounding text so it occurs only once")
            case .failure(.noChange): return fail("replace is the same as find")
            case .success(let p):
                let at = p.firstLine == p.lastLine ? "line \(p.firstLine)" : "lines \(p.firstLine)-\(p.lastLine)"
                let summary = p.firstLine == p.lastLine ? String(localized: "Proposed a change to line \(p.firstLine)")
                    : String(localized: "Proposed a change to lines \(p.firstLine)–\(p.lastLine)")
                return OwlToolResult(text: "proposed: the user will review the change to \(at) and apply it or not. For another separate change call propose_edit again (at most \(maxProposals) in all); otherwise briefly say what you propose. Nothing is applied until the user presses Apply.",
                                     proposal: p, summary: summary, ok: true)
            }
        case .checkDocument:
            let r = OwlChecks.run(s, forModel: true)
            return OwlToolResult(text: OwlChecks.listing(r, bytes: maxOutputBytes, details: true), proposal: nil,
                                 summary: String(localized: "Ran the document checks"), ok: true)
        case .readSection:
            guard let q = a["heading"]?.string, !q.trimmingCharacters(in: .whitespaces).isEmpty else { return fail("read_section needs a heading") }
            guard q.count <= maxPatternLength else { return fail("heading too long") }
            return readSection(q, in: s)
        case .describeImage:
            // Needs a renderer: OwlToolbox runs it, with the document's picture.
            return fail(OwlPicture.isPicture(fileName: s.fileName) ? "describe_image is not available here" : "this document is text, not a picture")
        }
    }

    /// Per Markdown section: list items (nested ones too) and table data
    /// rows (not the header or the |---| line), outside fenced code.
    public struct SectionCount: Sendable, Equatable {
        public var heading: MarkdownOutline.Heading?
        /// 1-based lines of the section, its heading included.
        public var first: Int
        public var last: Int
        public var listItems = 0
        public var nestedItems = 0
        public var tableRows = 0
    }

    /// The sections of a Markdown document with their counts: a section
    /// runs from its heading to the line before the next heading (of any
    /// level); text before the first heading is a section with no heading.
    public static func sectionCounts(_ s: OwlDocumentSnapshot) -> [SectionCount] {
        let heads = MarkdownOutline.headings(in: s.text)
        var out: [SectionCount] = []
        if heads.first.map({ $0.line > 0 }) ?? true {
            out.append(SectionCount(heading: nil, first: 1, last: heads.first.map { $0.line } ?? s.lineCount))
        }
        for (i, h) in heads.enumerated() {
            let last = i + 1 < heads.count ? heads[i + 1].line : s.lineCount
            out.append(SectionCount(heading: h, first: h.line + 1, last: max(h.line + 1, last)))
        }
        let ns = s.text as NSString
        let item = try! NSRegularExpression(pattern: #"^(\s*)(?:[-*+]|\d{1,9}[.)])\s+\S"#)
        let sep = try! NSRegularExpression(pattern: #"^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$"#)
        var fence: Character?
        var section = 0
        var previousWasRow = false
        for i in 0..<s.lineCount {
            while section + 1 < out.count, out[section + 1].first <= i + 1 { section += 1 }
            let line = ns.substring(with: s.lines.contentRange(ofLine: i))
            let t = line.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if t.hasPrefix(String(repeating: f, count: 3)) { fence = nil }
                previousWasRow = false
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence = t.first; previousWasRow = false; continue }
            let full = NSRange(location: 0, length: (line as NSString).length)
            if let m = item.firstMatch(in: line, range: full) {
                out[section].listItems += 1
                if m.range(at: 1).length >= 2 { out[section].nestedItems += 1 }
            }
            if t.hasPrefix("|") {
                if sep.firstMatch(in: line, range: full) != nil {
                    // The row above was the header, not data.
                    if previousWasRow { out[section].tableRows -= 1 }
                } else {
                    out[section].tableRows += 1
                }
                previousWasRow = true
            } else {
                previousWasRow = false
            }
        }
        return out
    }

    /// "3 list items (1 nested), 2 table rows", or nil for none.
    static func countNote(_ c: SectionCount) -> String? {
        var parts: [String] = []
        if c.listItems > 0 { parts.append("\(c.listItems) list item\(c.listItems == 1 ? "" : "s")" + (c.nestedItems > 0 ? " (\(c.nestedItems) nested)" : "")) }
        if c.tableRows > 0 { parts.append("\(c.tableRows) table row\(c.tableRows == 1 ? "" : "s")") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Markdown headings; JSON top-level keys; CSV header; else lines that
    /// start at column 0 and look like declarations (code), at most 60.
    public static func outline(_ s: OwlDocumentSnapshot) -> String { outlineRows(s).text }

    /// `outline`, with the line numbers of the numbered rows in it.
    static func outlineRows(_ s: OwlDocumentSnapshot) -> (text: String, rows: IndexSet) {
        if s.language == "markdown" || (s.fileName?.lowercased().hasSuffix(".md") ?? false) {
            let h = MarkdownOutline.headings(in: s.text, limit: 60)
            if !h.isEmpty {
                // With each section's list items and table rows when it has
                // any, and the totals: a "how many" question needs them.
                let sections = sectionCounts(s)
                let byLine = Dictionary(sections.compactMap { c in c.heading.map { ($0.line, c) } }, uniquingKeysWith: { a, _ in a })
                var out = h.map { "\($0.line + 1)| " + String(repeating: "#", count: $0.level) + " " + $0.title
                    + (byLine[$0.line].flatMap(countNote).map { " [\($0)]" } ?? "") }
                let items = sections.reduce(0) { $0 + $1.listItems }, rows = sections.reduce(0) { $0 + $1.tableRows }
                if let before = sections.first, before.heading == nil, let n = countNote(before) {
                    out.insert("(before the first heading: \(n))", at: 0)
                }
                // First: the output is capped, and the totals must survive it.
                if items + rows > 0 {
                    let more = h.count < sections.filter({ $0.heading != nil }).count ? "; more headings than listed" : ""
                    out.insert("Total in all \(s.countedLines) lines: \(items) list items, \(rows) table rows\(more)", at: 0)
                }
                return (out.joined(separator: "\n"), IndexSet(h.map { $0.line + 1 }))
            }
        }
        if s.language == "json", let obj = OwlJSON.parse(s.text)?.object {
            return ("top-level keys: " + obj.keys.sorted().prefix(60).joined(separator: ", "), IndexSet())
        }
        if s.language == "csv" || s.language == "tsv" {
            // Genetic variants: the header row comes after the ## lines.
            var head = 0
            if CSV.isVariantCalls(s.text) {
                while head < s.lineCount - 1, s.substring(s.lines.contentRange(ofLine: head)).hasPrefix("##") { head += 1 }
            }
            let rows = (head + 1..<max(head + 1, s.lineCount)).filter { s.lines.contentRange(ofLine: $0).length > 0 }.count
            return ("\(rows) data rows; header: " + s.substring(s.lines.contentRange(ofLine: head)), IndexSet())
        }
        let decl = try! NSRegularExpression(pattern: #"^(?:export\s+|public\s+|private\s+|static\s+|async\s+)*(?:func|function|def|class|struct|enum|protocol|extension|interface|type|fn|impl|module|sub|procedure|const|let|var)\b"#)
        var out: [String] = []
        var numbers = IndexSet()
        let ns = s.text as NSString
        for i in 0..<s.lineCount where out.count < 60 {
            let r = s.lines.contentRange(ofLine: i)
            guard r.length > 0, r.length < 400 else { continue }
            let line = ns.substring(with: r)
            let isHeading = line.hasPrefix("#") && s.language != "python" && s.language != "shell"
            if isHeading || decl.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
                out.append("\(i + 1)| \(line)")
                numbers.insert(i + 1)
            }
        }
        return (out.isEmpty ? "(no outline: \(s.lineCount) lines)" : out.joined(separator: "\n"), numbers)
    }
}

// MARK: - The conversation

/// The notes on one part of a whole-document answer (lines `first`–`last`),
/// shown collapsed under the one answer they were combined into.
public struct OwlChatSection: Sendable, Equatable {
    public var first: Int
    public var last: Int
    public var text: String

    public init(first: Int, last: Int, text: String) {
        self.first = first; self.last = last; self.text = text
    }

    /// "Lines 1–40".
    public var title: String {
        first == last ? String(localized: "Line \(first)") : String(localized: "Lines \(first)–\(last)")
    }

    /// "Section notes (6)", the collapsed disclosure's title.
    public static func disclosureTitle(count: Int) -> String {
        String(localized: "Section notes (\(count))")
    }
}

/// One entry in a document's Ask Cedric history (kept in memory only).
public struct OwlChatEntry: Sendable, Equatable {
    /// `scan`: the offline script check's findings (no AI).
    public enum Role: String, Sendable { case user, owl, tool, note, scan }
    public var role: Role
    public var text: String
    /// The edits proposed with this answer, in the order proposed.
    public var proposals: [OwlEditProposal]
    public var proposal: OwlEditProposal? { proposals.first }
    /// A whole-document answer's per-part notes, below the answer and
    /// collapsed (never sent back to the model as history).
    public var sections: [OwlChatSection]
    /// Where this entry's text was sent or came from (`OwlChatDestination`): an on-device engine, or one server's
    /// scheme, host and port. Only a request to the same destination carries the entry as history; nil (no tag)
    /// is never sent to a server.
    public var destination: String?
    /// What this question or answer was about (`OwlChatSubject`). A request about a selection or the visible text
    /// carries the entry only when it was about text inside that part; nil (not known) is not carried there.
    public var subject: OwlChatSubject?

    public init(role: Role, text: String, proposals: [OwlEditProposal] = [], sections: [OwlChatSection] = [],
                destination: String? = nil, subject: OwlChatSubject? = nil) {
        self.role = role; self.text = text; self.proposals = proposals; self.sections = sections
        self.destination = destination; self.subject = subject
    }

    public init(role: Role, text: String, proposal: OwlEditProposal?) {
        self.init(role: role, text: text, proposals: proposal.map { [$0] } ?? [])
    }

    /// The history as Markdown (Copy as Markdown).
    public static func markdown(_ entries: [OwlChatEntry], fileName: String?) -> String {
        var out = "# Ask Cedric" + (fileName.map { " — \($0)" } ?? "") + "\n"
        for e in entries {
            switch e.role {
            case .user: out += "\n**You:** \(e.text)\n"
            case .owl:
                out += "\n**Cedric:** \(OwlCitations.displayText(e.text))\n"
                for p in e.proposals {
                    if !p.reason.isEmpty { out += "\n_\(p.reason)_\n" }
                    out += "\n```diff\n\(p.unifiedText)\n```\n"
                }
                if !e.sections.isEmpty {
                    out += "\n<details><summary>\(OwlChatSection.disclosureTitle(count: e.sections.count))</summary>\n"
                    for sec in e.sections { out += "\n**\(sec.title):** \(OwlCitations.displayText(sec.text))\n" }
                    out += "\n</details>\n"
                }
            case .tool: out += "\n> _\(e.text)_\n"
            case .note: out += "\n_\(e.text)_\n"
            case .scan: out += "\n**Offline scan:**\n\(e.text)\n"
            }
        }
        return out
    }
}
