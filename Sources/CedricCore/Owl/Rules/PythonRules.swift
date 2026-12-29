import Foundation

/// Pack 2: Python. Sources: Ruff (W605, B006, E711, F632) and Python
/// 3.12's SyntaxWarning for invalid escapes. Patterns match only code (the
/// bracket lexer's strings and comments are blanked first).
enum PythonRules {
    static let escapeID = "rules.py.invalid-escape"
    static let mutableDefaultID = "rules.py.mutable-default"
    static let noneCompareID = "rules.py.none-compare"
    static let isLiteralID = "rules.py.is-literal"
    static let printID = "rules.py.print-statement"
    static let bareExceptID = "rules.py.bare-except"
    static let boolCompareID = "rules.py.bool-compare"
    static let regexDotID = "rules.py.regex-dot"

    static let python = LintRule.languages(["python"])

    // MARK: PY1 Invalid escapes

    /// After a backslash, in a str: valid escapes. Bytes don't have N, u, U.
    static let validEscapes = Set("\n\\'\"abfnrtv01234567xNuU".unicodeScalars.map(\.value))
    static let validBytesEscapes = Set("\n\\'\"abfnrtv01234567x".unicodeScalars.map(\.value))

    static let invalidEscape = LintRule(escapeID, applies: python) { input in
        guard input.string.contains("\\"), let mask = input.mask else { return nil }
        let s = input.text
        var edits: [(NSRange, String)] = []
        var strings = 0, example = ""
        for sp in mask.spans where sp.kind == .string && !sp.prefix.contains("r") {
            let r = sp.range
            guard r.length >= 2 else { continue }
            let q = s.character(at: r.location)
            guard q == 34 || q == 39, s.character(at: NSMaxRange(r) - 1) == q else { continue }
            // Triple-quoted strings (docstrings) are left alone.
            if r.length >= 6, s.character(at: r.location + 1) == q, s.character(at: r.location + 2) == q { continue }
            let bytes = sp.prefix.contains("b")
            var bad: [Int] = [], good = 0
            var k = r.location + 1
            let end = NSMaxRange(r) - 1
            while k < end {
                if s.character(at: k) == 92 {
                    let next = k + 1 < end ? s.character(at: k + 1) : 0
                    if next == 13 || (bytes ? validBytesEscapes : validEscapes).contains(UInt32(next)) { good += 1 } else { bad.append(k) }
                    k += 2
                    continue
                }
                k += 1
            }
            guard !bad.isEmpty else { continue }
            strings += 1
            if example.isEmpty { example = s.substring(with: NSRange(location: bad[0], length: min(2, end - bad[0]))) }
            if good == 0, !sp.prefix.contains("u") {
                // Nothing but invalid escapes: a raw string means the same.
                edits.append((NSRange(location: r.location - sp.prefix.utf16.count, length: 0), "r"))
            } else {
                for b in bad { edits.append((NSRange(location: b, length: 0), "\\")) }
            }
        }
        guard let fix = RulesHintProvider.spanEdit(s, edits) else { return nil }
        return LintFinding(kind: .fix, title: String(localized: "“\(example)” isn’t a string escape. Make it a raw string?"),
                           detail: String(localized: "Python 3.12 warns about it and a later version will refuse it. A raw string (r\"…\") keeps the backslash for a regular expression; where a string also has real escapes like \\n, the backslash is doubled instead.\(strings > 1 ? String(localized: " \(strings) strings.") : "")"),
                           range: fix.range, replacement: fix.replacement)
    }

    // MARK: PY6 A dot meant as a dot

    static let regexCall = try! NSRegularExpression(pattern: #"\bre\.(?:compile|match|fullmatch|search|findall|finditer|split|subn?)\([ \t\n]*[rRbBfFuU]{0,2}["']"#)
    /// `.csv` at the end of a pattern (or of an alternative or group), its dot not escaped and not repeated (`.*csv`).
    static let plainDotExtension = try! NSRegularExpression(pattern:
        #"(?<=[\w\]\)}*+?])\.(?:csv|tsv|txt|json|jsonl|log|xml|ya?ml|html?|pdf|png|jpe?g|gif|zip|gz|tar|py|md|xlsx?|docx?|sql|ini|cfg|conf|toml|com|org|net)(?=\$|\)|\||\\Z|\\b|$)"#)

    static let regexDot = LintRule(regexDotID, applies: python) { input in
        guard input.string.contains("re."), let mask = input.mask else { return nil }
        let s = input.text
        var edits: [(NSRange, String)] = []
        var example = ""
        for m in RulesHintProvider.matches(regexCall, input.code) {
            let quote = NSMaxRange(m.range) - 1
            guard let sp = mask.spans.first(where: { $0.kind == .string && NSLocationInRange(quote, $0.range) }), sp.range.location == quote else { continue }
            var open = 1
            if sp.range.length >= 6, s.character(at: quote + 1) == s.character(at: quote), s.character(at: quote + 2) == s.character(at: quote) { open = 3 }
            guard sp.range.length > open * 2 else { continue }
            let inside = NSRange(location: quote + open, length: sp.range.length - open * 2)
            let pattern = s.substring(with: inside)
            for d in RulesHintProvider.matches(plainDotExtension, pattern) {
                // In a class ("[a.txt]") a dot is a dot.
                let before = (pattern as NSString).substring(to: d.range.location)
                guard (before.range(of: "[", options: .backwards)?.lowerBound).map({ b in before[b...].contains("]") }) ?? true else { continue }
                if example.isEmpty { example = String((pattern as NSString).substring(with: d.range).dropFirst()) }
                edits.append((NSRange(location: inside.location + d.range.location, length: 0), sp.prefix.contains("r") ? "\\" : "\\\\"))
            }
        }
        guard let fix = RulesHintProvider.spanEdit(s, edits) else { return nil }
        return LintFinding(kind: .fix, title: String(localized: "“.\(example)” in this pattern also matches “X\(example)”. Escape the dot?"),
                           detail: String(localized: "In a regular expression an unescaped dot matches any character, so a name with another character there passes too. “\\.\(example)” matches only a real dot.\(RulesHintProvider.andMore(edits.count))"),
                           range: fix.range, replacement: fix.replacement)
    }

    // MARK: PY2 Mutable default arguments

    static let defStart = try! NSRegularExpression(pattern: #"\bdef[ \t]+\w+[ \t]*\("#)
    static let mutableCall = try! NSRegularExpression(pattern: #"\G(list|dict|set|bytearray|defaultdict|OrderedDict|deque|collections\.\w+)[ \t]*\("#)

    // Not in a .pyi stub: its defaults never run.
    static let mutableDefault = LintRule(mutableDefaultID, applies: { l, name in l == "python" && RulesHintProvider.ext(name) != "pyi" }) { input in
        let code = input.codeNS
        guard code.range(of: "def").location != NSNotFound else { return nil }
        let n = code.length
        var hits: [NSRange] = []
        for m in RulesHintProvider.matches(defStart, input.code) {
            var i = NSMaxRange(m.range), depth = 1
            while i < n, depth > 0 {
                let c = code.character(at: i)
                if c == 40 || c == 91 || c == 123 { depth += 1 } else if c == 41 || c == 93 || c == 125 { depth -= 1 }
                // `=` of a default at the parameters' level (not ==, <=, >=, !=).
                else if c == 61, depth == 1, i + 1 < n, code.character(at: i + 1) != 61, ![60, 62, 33, 61].contains(code.character(at: i - 1)) {
                    var j = i + 1
                    while j < n, code.character(at: j) == 32 || code.character(at: j) == 9 { j += 1 }
                    guard j < n else { break }
                    let v = code.character(at: j)
                    if v == 91 || v == 123 {
                        hits.append(NSRange(location: j, length: 1))
                    } else if mutableCall.firstMatch(in: input.code, range: NSRange(location: j, length: n - j)) != nil {
                        hits.append(NSRange(location: j, length: 1))
                    }
                }
                i += 1
            }
        }
        guard let first = hits.first else { return nil }
        // The whole default value, for Show Me.
        var e = first.location + 1, depth = 0
        let open = code.character(at: first.location)
        if open == 91 || open == 123 { depth = 1 } else {
            while e < n, code.character(at: e) != 40 { e += 1 }
            e += 1; depth = 1
        }
        while e < n, depth > 0 {
            let c = code.character(at: e)
            if c == 40 || c == 91 || c == 123 { depth += 1 } else if c == 41 || c == 93 || c == 125 { depth -= 1 }
            e += 1
        }
        return LintFinding(kind: .warning, title: String(localized: "A list or dict as a default is shared by every call."),
                           detail: String(localized: "Python makes the default once, when the function is defined: whatever one call adds to it, the next call sees, and calls that return it return the same list. Use None as the default and make a new one inside: “if x is None: x = []”.\(RulesHintProvider.andMore(hits.count))"),
                           range: NSRange(location: first.location, length: e - first.location))
    }

    // MARK: PY3 `== None`

    static let noneComparison = try! NSRegularExpression(pattern: #"(?<![=!<>])([!=]=)[ \t]*None\b|\bNone[ \t]*([!=]=)(?!=)"#)

    /// Inside a call's or a subscript's brackets on the line: `filter(x == None)`
    /// (SQLAlchemy) and `df[df.a == None]` (pandas) mean it elementwise.
    static func insideCallOrSubscript(_ code: NSString, line: NSRange, at offset: Int) -> Bool {
        var depth = 0
        var k = offset - 1
        while k >= line.location {
            let c = code.character(at: k)
            if c == 41 || c == 93 || c == 125 { depth += 1 } else if c == 40 || c == 91 || c == 123 {
                if depth == 0 {
                    if c == 123 { return true }
                    var p = k - 1
                    while p >= line.location, code.character(at: p) == 32 { p -= 1 }
                    guard p >= line.location, let u = UnicodeScalar(code.character(at: p)) else { return false }
                    if CharacterSet.alphanumerics.contains(u) || u == "_" || u == ")" || u == "]" {
                        // `if (`, `and (`, `not (`: grouping, not a call.
                        var w = p
                        while w >= line.location, let v = UnicodeScalar(code.character(at: w)), CharacterSet.alphanumerics.contains(v) || v == "_" { w -= 1 }
                        let word = code.substring(with: NSRange(location: w + 1, length: p - w))
                        return !["if", "elif", "while", "and", "or", "not", "return", "assert", "in", "is"].contains(word)
                    }
                    return false
                }
                depth -= 1
            }
            k -= 1
        }
        // A continuation line of a call opened on an earlier line.
        var prev = line.location - 1, d = 0
        while prev >= 0, line.location - prev < 400 {
            let c = code.character(at: prev)
            if c == 41 || c == 93 { d += 1 } else if c == 40 || c == 91 { if d == 0 { return true }; d -= 1 }
            prev -= 1
        }
        return false
    }

    static let noneCompare = LintRule(noneCompareID, applies: python) { input in
        let code = input.codeNS
        guard code.range(of: "None").location != NSNotFound else { return nil }
        var edits: [(NSRange, String)] = []
        for m in RulesHintProvider.matches(noneComparison, input.code) {
            let op = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
            guard let line = RulesHintProvider.lineRange(input.lines, containing: op.location),
                  !insideCallOrSubscript(code, line: line, at: m.range.location) else { continue }
            edits.append((op, code.substring(with: op) == "==" ? "is" : "is not"))
        }
        guard let fix = RulesHintProvider.spanEdit(input.text, edits) else { return nil }
        return LintFinding(kind: .fix, title: String(localized: "Compare with None using “is”. Fix it?"),
                           detail: String(localized: "“== None” calls the object’s own __eq__, which can say anything; “is None” always checks for None.\(RulesHintProvider.andMore(edits.count))"),
                           range: fix.range, replacement: fix.replacement)
    }

    // MARK: PY4 `is` with a literal

    static let isBeforeLiteral = try! NSRegularExpression(pattern: #"\bis([ \t]+not)?[ \t]+(?=[-+]?\d|[rRbBuUfF]{0,2}["'])"#)
    static let isAfterLiteral = try! NSRegularExpression(pattern: #"(["']|\b\d+(\.\d+)?)[ \t]+(is([ \t]+not)?)\b"#)

    static let isLiteral = LintRule(isLiteralID, applies: python) { input in
        let code = input.codeNS
        guard code.range(of: "is").location != NSNotFound else { return nil }
        var edits: [(NSRange, String)] = []
        for m in RulesHintProvider.matches(isBeforeLiteral, input.code) {
            let neg = m.range(at: 1).location != NSNotFound
            let end = neg ? NSMaxRange(m.range(at: 1)) : m.range.location + 2
            edits.append((NSRange(location: m.range.location, length: end - m.range.location), neg ? "!=" : "=="))
        }
        for m in RulesHintProvider.matches(isAfterLiteral, input.code) {
            // A number on the left must be a whole literal, not the end of a name (`x2 is y`).
            let lit = m.range(at: 1)
            if code.character(at: lit.location) != 34, code.character(at: lit.location) != 39, lit.location > 0,
               let u = UnicodeScalar(code.character(at: lit.location - 1)), CharacterSet.letters.contains(u) || u == "_" || u == "." { continue }
            let op = m.range(at: 3)
            if edits.contains(where: { NSIntersectionRange($0.0, op).length > 0 }) { continue }
            edits.append((op, m.range(at: 4).location != NSNotFound ? "!=" : "=="))
        }
        guard let fix = RulesHintProvider.spanEdit(input.text, edits) else { return nil }
        return LintFinding(kind: .fix, title: String(localized: "“is” with a literal compares identity. Use “==”?"),
                           detail: String(localized: "“x is \"a\"” or “x is 0” checks whether they are the same object, which depends on Python’s caching; Python warns about it. “==” compares the values.\(RulesHintProvider.andMore(edits.count))"),
                           range: fix.range, replacement: fix.replacement)
    }

    // MARK: PY5 Python 2 print

    static let printStatement2 = try! NSRegularExpression(pattern: #"(?m)^([ \t]*)print[ \t]+(?=["'\w]|>>)(?!(in|is|and|or|if|else|for|not)\b)"#)

    static let printStatement = LintRule(printID, applies: python) { input in
        let code = input.codeNS
        guard code.range(of: "print").location != NSNotFound else { return nil }
        var hits: [(NSRange, String?)] = []
        for m in RulesHintProvider.matches(printStatement2, input.code) {
            guard let line = RulesHintProvider.lineRange(input.lines, containing: m.range.location) else { continue }
            // Not a continuation line inside brackets opened earlier.
            if openBracketsBefore(code, line.location) { continue }
            let argStart = NSMaxRange(m.range)
            var argEnd = NSMaxRange(line)
            while argEnd > argStart, [32, 9, 13].contains(code.character(at: argEnd - 1)) { argEnd -= 1 }
            let start = NSMaxRange(m.range(at: 1))
            let whole = NSRange(location: start, length: argEnd - start)
            let codeArgs = code.substring(with: NSRange(location: argStart, length: argEnd - argStart))
            var args = input.text.substring(with: NSRange(location: argStart, length: argEnd - argStart))
            var balance = 0
            for u in codeArgs.unicodeScalars { if "([{".unicodeScalars.contains(u) { balance += 1 } else if ")]}".unicodeScalars.contains(u) { balance -= 1 } }
            guard balance == 0, !codeArgs.hasSuffix("\\"), !codeArgs.contains(";") else { hits.append((whole, nil)); continue }
            var tail = ""
            if codeArgs.hasPrefix(">>") {
                // print >>f, x  →  print(x, file=f)
                guard let comma = codeArgs.firstIndex(of: ",") else { hits.append((whole, nil)); continue }
                let cut = codeArgs.utf16.distance(from: codeArgs.utf16.startIndex, to: comma.samePosition(in: codeArgs.utf16)!)
                let ns = args as NSString
                tail = ", file=" + ns.substring(with: NSRange(location: 2, length: cut - 2)).trimmingCharacters(in: .whitespaces)
                args = ns.substring(from: cut + 1)
            }
            args = args.trimmingCharacters(in: .whitespaces)
            // A trailing comma: no newline after it.
            if args.hasSuffix(",") { args.removeLast(); tail += ", end=\" \"" }
            hits.append((whole, "print(" + args + tail + ")"))
        }
        guard let first = hits.first else { return nil }
        let fixable = hits.allSatisfy { $0.1 != nil }
        let fix = fixable ? RulesHintProvider.spanEdit(input.text, hits.map { ($0.0, $0.1!) }) : nil
        return LintFinding(kind: fixable ? .fix : .warning, title: String(localized: "Python 2 print. Make it print(…)?"),
                           detail: String(localized: "In Python 3, print is a function: “print \"hi\"” is a syntax error and the script won’t start.\(RulesHintProvider.andMore(hits.count))"),
                           range: fix?.range ?? first.0, replacement: fix?.replacement)
    }

    /// Sentences where the mask says code: a window that starts (and
    /// maybe ends) inside a docstring longer than itself. Python 3 code has
    /// no backticks and no line ending in “word.”.
    static let prose = try! NSRegularExpression(pattern: #"`|[a-z]{2}\.[ \t]*$"#, options: [.anchorsMatchLines])

    /// Whether a bracket opened before `offset` (in the last few lines) is still open.
    static func openBracketsBefore(_ code: NSString, _ offset: Int) -> Bool {
        var d = 0, k = offset - 1
        while k >= 0, offset - k < 2000 {
            let c = code.character(at: k)
            if c == 41 || c == 93 || c == 125 { d += 1 } else if c == 40 || c == 91 || c == 123 { if d == 0 { return true }; d -= 1 }
            k -= 1
        }
        return false
    }

    // MARK: Style: bare `except:` (E722)

    static let bareExceptLine = try! NSRegularExpression(pattern: #"(?m)^[ \t]*except[ \t]*:"#)

    static let bareExcept = LintRule(bareExceptID, tier: .style, applies: python) { input in
        let code = input.codeNS
        guard code.range(of: "except").location != NSNotFound else { return nil }
        var edits: [(NSRange, String)] = []
        for m in RulesHintProvider.matches(bareExceptLine, input.code) {
            let colon = NSMaxRange(m.range) - 1
            let kw = code.range(of: "except", options: [], range: m.range)
            edits.append((NSRange(location: NSMaxRange(kw), length: colon - NSMaxRange(kw)), " Exception"))
        }
        guard let fix = RulesHintProvider.spanEdit(input.text, edits) else { return nil }
        return LintFinding(kind: .fix, title: String(localized: "A bare “except:” also catches Ctrl-C. Use Exception?"),
                           detail: String(localized: "“except:” catches KeyboardInterrupt and SystemExit too, so the script can’t be stopped there. “except Exception:” catches errors only.\(RulesHintProvider.andMore(edits.count))"),
                           range: fix.range, replacement: fix.replacement)
    }

    // MARK: Style: `== True` / `== False` (E712)

    static let boolComparison = try! NSRegularExpression(pattern: #"^([ \t]*(?:if|elif|while)[ \t]+)([A-Za-z_][\w.]*)[ \t]*(==|!=)[ \t]*(True|False)[ \t]*:"#, options: .anchorsMatchLines)

    static let boolCompare = LintRule(boolCompareID, tier: .style, applies: python) { input in
        let code = input.codeNS
        guard code.range(of: "True").location != NSNotFound || code.range(of: "False").location != NSNotFound else { return nil }
        var edits: [(NSRange, String)] = []
        for m in RulesHintProvider.matches(boolComparison, input.code) {
            let name = code.substring(with: m.range(at: 2))
            let positive = (code.substring(with: m.range(at: 3)) == "==") == (code.substring(with: m.range(at: 4)) == "True")
            let span = NSRange(location: m.range(at: 2).location, length: NSMaxRange(m.range(at: 4)) - m.range(at: 2).location)
            edits.append((span, positive ? name : "not " + name))
        }
        guard let fix = RulesHintProvider.spanEdit(input.text, edits) else { return nil }
        return LintFinding(kind: .fix, title: String(localized: "No need to compare with True or False. Simplify?"),
                           detail: String(localized: "“if x == True:” reads better as “if x:” (and “== False” as “if not x:”). If x may be something other than a bool, keep “is True”.\(RulesHintProvider.andMore(edits.count))"),
                           range: fix.range, replacement: fix.replacement)
    }
}

extension LintInput {
    /// Prose outside the masked strings and comments of a Python window.
    var proseInCode: Bool {
        shared("python.prose") {
            !whole && context.textStart > 0 && PythonRules.prose.firstMatch(in: code, range: NSRange(location: 0, length: codeNS.length)) != nil
        }
    }
}
