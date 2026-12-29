import Foundation

/// Facts about all of a settings file or of notes, looked up here for a question about them: how many entries, which
/// has the most, what one named entry holds, which tasks are open. A model sees a part of a long file and answers from
/// that part with no doubt ("There are 27 services").
public enum StructureFigures {
    /// Longer files get no figures: this runs on the main thread when the question is asked.
    static let maxLength = 4_000_000
    static let maxText = 1_600
    static let maxLine = 220
    static let maxEntries = 200_000

    public struct Figures: Equatable, Sendable {
        /// For the model.
        public var text: String
        /// The lines (from 1) it holds or names.
        public var lines: IndexSet
    }

    /// The figures for `question`, or nil: it asks for nothing found here. `partial`: the model sees only a part, so an
    /// entry the question names is shown too.
    public static func figures(for question: String, in text: NSString, lines: LineIndex, language: String, partial: Bool) -> Figures? {
        guard text.length > 0, text.length <= maxLength, question.utf16.count <= 400 else { return nil }
        let q = Question(question)
        switch language {
        case "markdown", "plain":
            return tasks(q, text, lines, language) ?? headings(q, text, language)
        case "yaml", "json", "ini":
            guard let e = entries(in: text, lines: lines, language: language), !e.isEmpty else { return nil }
            return (partial ? named(q, e, text, lines) : nil) ?? count(q, e) ?? values(q, e, partial: partial)
        default:
            return nil
        }
    }

    /// The settings of a long file that occur once and stand outside `seen`: "How long are logs kept?" names none of
    /// them, but a model that reads "retention_days: 14" can tell. nil: there are none, or too many to send.
    public static func others(in text: NSString, lines: LineIndex, language: String, outside seen: ClosedRange<Int>) -> Figures? {
        guard ["yaml", "json", "ini"].contains(language), text.length > 0, text.length <= maxLength,
              let e = entries(in: text, lines: lines, language: language) else { return nil }
        var times: [String: Int] = [:]
        for x in e where !x.item && x.value != nil { times[x.key, default: 0] += 1 }
        let found = e.indices.filter { e[$0].value != nil && !e[$0].item && times[e[$0].key] == 1 && !seen.contains(e[$0].line) }
        guard (1...30).contains(found.count) else { return nil }
        var out: [String] = [], room = 1_200, shown = IndexSet()
        for i in found {
            let row = "\(e[i].line)| " + (e[i].parent >= 0 ? label(e[i].parent, e) + " › " : "") + setting(e[i].key, e[i].value!, limit: 100)
            room -= row.utf16.count
            guard room >= 0 else { return nil }
            out.append(row)
            shown.insert(e[i].line)
        }
        return Figures(text: out.joined(separator: "\n"), lines: shown)
    }

    /// The value after its label, and in quotes if it has a space: `SecretMask` then hides all of a password, as in the file.
    private static func setting(_ key: String, _ value: String, limit: Int = 200) -> String {
        let v = String(value.prefix(limit))
        return "\(key): " + (v.contains(" ") ? "\"\(v)\"" : v)
    }

    // MARK: The question

    struct Question {
        /// In small letters, without a plural "s".
        var words: [String]
        /// As typed, with what a name may hold.
        var names: Set<String>
        var text: String
        var counts: Bool
        /// 1: asks for the most, -1: for the least.
        var extreme: Int

        init(_ s: String) {
            text = s.lowercased()
            words = StructureFigures.parts(s).map(StructureFigures.singular)
            let mark = CharacterSet(charactersIn: ".,;:!?'\"`()[]{}<>“”‘’")
            names = Set(s.components(separatedBy: .whitespacesAndNewlines).map { $0.trimmingCharacters(in: mark) }.filter { $0.count >= 3 })
            counts = StructureFigures.has(#"\b(?:how\s+many|number\s+of|count)\b"#, text)
            extreme = StructureFigures.has(#"\b(?:most|highest|largest|biggest|greatest|maximum|max|longest)\b"#, text) ? 1
                : StructureFigures.has(#"\b(?:least|lowest|smallest|fewest|minimum|min|shortest)\b"#, text) ? -1 : 0
        }
    }

    static func has(_ pattern: String, _ s: String) -> Bool { s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    static func singular(_ w: String) -> String {
        if w.count > 4, w.hasSuffix("ies") { return w.dropLast(3) + "y" }
        return w.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") && !w.hasSuffix("us") && !w.hasSuffix("is") ? String(w.dropLast()) : w
    }

    /// The words of a name, in small letters: "timeoutSeconds" and "feature_12" have two each.
    static func parts(_ s: String) -> [String] {
        var out: [String] = [], now = "", lower = false
        for c in s {
            guard c.isLetter || c.isNumber else {
                if !now.isEmpty { out.append(now); now = "" }
                lower = false
                continue
            }
            if c.isUppercase, lower { out.append(now); now = "" }
            lower = c.isLowercase || c.isNumber
            now += c.lowercased()
        }
        if !now.isEmpty { out.append(now) }
        return out
    }

    // MARK: Tasks and headings

    private static let task = try! NSRegularExpression(pattern: #"^[ \t>]*(?:[-*+]|\d{1,9}[.)])[ \t]+\[([ xX])\][ \t]+\S"#, options: [.anchorsMatchLines])

    private static func tasks(_ q: Question, _ text: NSString, _ lines: LineIndex, _ language: String) -> Figures? {
        guard has(#"\b(?:to-?dos?|to\s+dos?|tasks?|action\s+(?:items?|points?)|check\s?box(?:es)?|check\s?lists?|unfinished|unchecked|unticked|left\s+to\s+do|(?:not|n[’']t)\s+(?:yet\s+)?(?:done|finished|completed?)|still\s+(?:open|to\s+do))\b"#, q.text) else { return nil }
        let fences = language == "markdown" ? FenceIndex() : nil
        var open: [Int] = [], done: [Int] = []
        task.enumerateMatches(in: text as String, range: NSRange(location: 0, length: text.length)) { m, _, _ in
            guard let m else { return }
            let n = lines.line(containing: m.range.location)
            if fences?.isInFence(text, index: lines, line: n) ?? false { return }
            if text.character(at: m.range(at: 1).location) == 32 { open.append(n + 1) } else { done.append(n + 1) }
        }
        guard !open.isEmpty || !done.isEmpty else { return nil }
        let wantsDone = has(#"\b(?:done|finished|completed?|ticked|checked)\b"#, q.text)
            && !has(#"\b(?:not|un\w+|open|left|remaining)\b|n[’']t\b"#, q.text)
        var out = "Tasks in all of the document: \(grouped(open.count)) open ([ ]), \(grouped(done.count)) done ([x])."
        let list = wantsDone ? done : open
        guard !list.isEmpty else { return Figures(text: out, lines: IndexSet()) }
        out += wantsDone ? "\nDone:" : "\nOpen:"
        let titles = language == "markdown" ? MarkdownOutline.headings(in: text as String) : []
        var shown = IndexSet(), h = 0
        for n in list {
            while h < titles.count, titles[h].line + 1 < n { h += 1 }
            var row = "\n" + numbered(n, text, lines)
            if h > 0 { row += " (under \"\(titles[h - 1].title.prefix(60))\")" }
            guard out.utf16.count + row.utf16.count <= maxText else { break }
            out += row
            shown.insert(n)
        }
        if shown.count < list.count { out += "\n(\(grouped(list.count - shown.count)) more, not shown)" }
        return Figures(text: out, lines: shown)
    }

    private static func headings(_ q: Question, _ text: NSString, _ language: String) -> Figures? {
        guard language == "markdown", q.counts, let noun = counted(q) else { return nil }
        let all = MarkdownOutline.headings(in: text as String)
        guard !all.isEmpty else { return nil }
        if ["heading", "section", "chapter", "headline"].contains(noun) {
            let levels = Dictionary(grouping: all, by: \.level).sorted { $0.key < $1.key }
            return Figures(text: "The document has \(grouped(all.count)) headings: "
                           + levels.map { "\(grouped($0.value.count)) of level \($0.key)" }.joined(separator: ", ") + ".", lines: IndexSet())
        }
        // "Meeting 12, week 3": what is counted starts its headings.
        let found = all.filter { parts($0.title).first.map(singular) == noun }
        guard found.count >= 2, let a = found.first, let b = found.last else { return nil }
        // No line numbers here or in `count`: a model makes "lines 2 to 401" of them, which it hasn't read.
        return Figures(text: "Number of \(noun) headings: \(grouped(found.count)). The first is \"\(a.title.prefix(80))\", the last \"\(b.title.prefix(80))\".",
                       lines: IndexSet())
    }

    /// The noun after "how many".
    private static func counted(_ q: Question) -> String? {
        guard let r = q.text.range(of: #"\b(?:how\s+many|number\s+of|count(?:\s+of)?)\s+(?:the\s+|different\s+|all\s+)*"#, options: .regularExpression) else { return nil }
        return parts(String(q.text[r.upperBound...])).first.map(singular)
    }

    // MARK: Settings files

    struct Entry: Equatable {
        var key: String
        /// nil: it holds entries of its own.
        var value: String?
        var line: Int
        var end: Int
        var parent: Int
        var item = false
        var children = 0
        /// Of a list's item: its "name", "id" or "title". Never its "key": that may be a password, which `SecretMask`
        /// knows only next to its label.
        var name: String?
    }

    private static func label(_ i: Int, _ e: [Entry]) -> String {
        var out: [String] = [], at = i
        while at >= 0, out.count < 3 {
            out.append(e[at].item ? (e[at].name ?? "item \(e[at].key)") : e[at].key)
            at = e[at].parent
        }
        return out.reversed().map { String($0.prefix(60)) }.joined(separator: " › ")
    }

    /// What an entry the question names holds.
    private static func named(_ q: Question, _ e: [Entry], _ text: NSString, _ lines: LineIndex) -> Figures? {
        guard !q.counts, q.extreme == 0 else { return nil }
        // A plain word ("level", "image") is no name: `values` has those.
        let names = Set(q.names.filter { n in n.dropFirst().contains { !$0.isLetter || $0.isUppercase } }.map { $0.lowercased() })
        guard !names.isEmpty else { return nil }
        let found = e.indices.filter { names.contains(e[$0].key.lowercased()) || (e[$0].name.map { names.contains($0.lowercased()) } ?? false) }
        guard (1...4).contains(found.count) else { return nil }
        var out = "", shown = IndexSet()
        for i in found {
            var part = (out.isEmpty ? "" : "\n") + "\(label(i, e)):", here = IndexSet()
            for n in e[i].line...min(e[i].end, e[i].line + 24) {
                let row = "\n" + numbered(n, text, lines)
                guard out.utf16.count + part.utf16.count + row.utf16.count <= maxText else { break }
                part += row
                here.insert(n)
            }
            guard !here.isEmpty else { continue }
            if let last = here.last, last < e[i].end { part += "\n(it goes on to line \(e[i].end))" }
            out += part
            shown.formUnion(here)
        }
        return shown.isEmpty ? nil : Figures(text: out, lines: shown)
    }

    private static func count(_ q: Question, _ e: [Entry]) -> Figures? {
        guard q.counts, let noun = counted(q) else { return nil }
        // "services": what it holds.
        let holders = e.indices.filter { e[$0].value == nil && e[$0].children > 0 && !e[$0].item && parts(e[$0].key).last.map(singular) == noun }
        if (1...6).contains(holders.count) {
            let rows = holders.map { i -> String in
                let total = "Number of \(label(i, e)): \(grouped(e[i].children))."
                guard e[i].children > 1, let a = e.indices.first(where: { e[$0].parent == i }), let b = e.indices.last(where: { e[$0].parent == i }) else { return total }
                func short(_ k: Int) -> String { e[k].item ? (e[k].name ?? e[k].value.map { String($0.prefix(60)) } ?? "item \(e[k].key)") : e[k].key }
                return total + " The first is \(short(a)), the last \(short(b))."
            }
            return Figures(text: rows.joined(separator: "\n"), lines: IndexSet())
        }
        // "feature_1", "feature_2": those whose names start with it.
        let found = e.indices.filter { !e[$0].item && parts(e[$0].key).count > 1 && parts(e[$0].key).first.map(singular) == noun }
        guard found.count >= 2, let a = found.first, let b = found.last, found.allSatisfy({ e[$0].parent == e[a].parent }) else { return nil }
        return Figures(text: "Number of \(noun) entries: \(grouped(found.count)). The first is \(e[a].key), the last \(e[b].key).", lines: IndexSet())
    }

    /// The values of a setting the question names: which is the largest, how many have each, and where the rare ones are.
    private static func values(_ q: Question, _ e: [Entry], partial: Bool) -> Figures? {
        var asked = Set(q.words)
        // "Which are disabled?" is about "enabled".
        if !asked.isDisjoint(with: ["disabled", "enabled", "off", "inactive", "active", "disable", "enable"]) {
            asked.formUnion(["disabled", "enabled", "active", "disable", "enable", "inactive"])
        }
        var groups: [String: [Int]] = [:], order: [String] = []
        for i in e.indices where e[i].value != nil && !e[i].item {
            if let g = groups[e[i].key] {
                if !g.isEmpty { groups[e[i].key]!.append(i) }
                continue
            }
            let p = parts(e[i].key).map(singular)
            let fits = !p.isEmpty && p.allSatisfy(asked.contains) && !(p.count == 1 && ["name", "id", "type", "version", "key", "value"].contains(p[0]))
            groups[e[i].key] = fits ? [i] : []
            if fits { order.append(e[i].key) }
        }
        var out = "", shown = IndexSet()
        for key in order.prefix(3) {
            let all = groups[key]!
            func place(_ i: Int) -> String {
                shown.insert(e[i].line)
                return e[i].parent >= 0 ? "\(label(e[i].parent, e)) (line \(e[i].line))" : "line \(e[i].line)"
            }
            func places(_ list: [Int]) -> String {
                list.prefix(6).map(place).joined(separator: ", ") + (list.count > 6 ? " and \(grouped(list.count - 6)) more" : "")
            }
            func set(_ v: String) -> String { setting(key, v) }
            var row = ""
            let numbers = all.compactMap { i in number(e[i].value!).map { (i, $0) } }
            if q.extreme != 0, all.count > 1, numbers.count == all.count {
                let best = q.extreme > 0 ? numbers.map(\.1).max()! : numbers.map(\.1).min()!
                let at = numbers.filter { $0.1 == best }.map(\.0)
                row = "\(places(at)) \(at.count > 1 ? "have" : "has") the \(q.extreme > 0 ? "highest" : "lowest") \(key) of all \(grouped(all.count)) (\(set(e[at[0]].value!)))."
            } else if all.count == 1 {
                guard partial else { continue }
                row = e[all[0]].parent >= 0 ? "\(place(all[0])) has \(set(e[all[0]].value!))." : "\(set(e[all[0]].value!)) (line \(e[all[0]].line))."
                shown.insert(e[all[0]].line)
            } else {
                let by = Dictionary(grouping: all) { e[$0].value! }.sorted { ($0.value.count, $0.value[0]) < ($1.value.count, $1.value[0]) }
                guard by.count <= 12 else { continue }
                // The rare values first: those are asked for.
                row = by.map { v, at in
                    at.count <= 12 ? "\(at.map(place).joined(separator: ", ")) \(at.count > 1 ? "have" : "has") \(set(v))."
                        : "\(grouped(at.count)) have \(set(v))."
                }.joined(separator: "\n")
            }
            guard out.utf16.count + row.utf16.count < maxText else { continue }
            out += (out.isEmpty ? "" : "\n") + row
        }
        return out.isEmpty ? nil : Figures(text: out, lines: shown)
    }

    /// "12", "1.5", "64Mi", "30s": the last two by their unit.
    static func number(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: "_", with: "")
        let digits = t.prefix { $0.isASCII && ($0.isNumber || $0 == "." || $0 == "-") }
        guard let n = Double(digits) else { return nil }
        let unit = t.dropFirst(digits.count)
        let sizes: [String: Double] = ["": 1, "k": 1e3, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12, "Ki": 1024, "Mi": 1_048_576, "Gi": 1_073_741_824, "Ti": 1_099_511_627_776,
                                       "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12, "ms": 0.001, "s": 1, "m": 60, "h": 3600, "d": 86_400]
        return sizes[String(unit)].map { n * $0 }
    }

    /// Without the "\r" of a Windows line break too.
    private static func content(_ i: Int, _ text: NSString, _ lines: LineIndex) -> NSRange {
        var r = lines.contentRange(ofLine: i)
        if r.length > 0, text.character(at: NSMaxRange(r) - 1) == 13 { r.length -= 1 }
        return r
    }

    private static func numbered(_ n: Int, _ text: NSString, _ lines: LineIndex) -> String {
        let r = content(n - 1, text, lines)
        let cut = text.rangeOfComposedCharacterSequences(for: NSRange(location: r.location, length: min(r.length, maxLine)))
        return "\(n)| " + text.substring(with: cut) + (cut.length < r.length ? "…" : "")
    }

    private static func grouped(_ n: Int) -> String {
        n.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }

    // MARK: Reading them

    /// nil: not read (an indent with tabs, a file with too many entries, or JSON that breaks off).
    static func entries(in text: NSString, lines: LineIndex, language: String) -> [Entry]? {
        guard var e = language == "json" ? json(text, lines) : language == "yaml" ? yaml(text, lines) : sections(text, lines) else { return nil }
        for i in e.indices where e[i].parent >= 0 {
            let p = e[i].parent
            e[p].children += 1
            if e[p].item, e[p].name == nil || e[i].key == "name", ["name", "id", "title"].contains(e[i].key), let v = e[i].value { e[p].name = v }
        }
        return e
    }

    private static func unquoted(_ s: String) -> String {
        guard s.count >= 2, let q = s.first, q == "\"" || q == "'", s.last == q else { return s }
        return String(s.dropFirst().dropLast())
    }

    /// The value without a comment after it.
    private static func bare(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let q = t.first, q == "\"" || q == "'" {
            guard let close = t.dropFirst().firstIndex(of: q) else { return t }
            return String(t[t.index(after: t.startIndex)..<close])
        }
        guard let r = t.range(of: #"(?:^|\s+)#.*$"#, options: .regularExpression) else { return t }
        return String(t[..<r.lowerBound])
    }

    private static func yaml(_ text: NSString, _ lines: LineIndex) -> [Entry]? {
        var e: [Entry] = []
        var stack: [(indent: Int, at: Int)] = []
        var items: [Int: Int] = [:]
        var block: Int?
        func close(to indent: Int, line: Int) {
            while let top = stack.last, top.indent >= indent { e[top.at].end = line; stack.removeLast() }
        }
        var last = 1
        for l in 0..<lines.lineCount {
            let r = content(l, text, lines)
            guard r.length > 0 else { continue }
            var line = Substring(text.substring(with: NSRange(location: r.location, length: min(r.length, 1_000))))
            var indent = line.prefix { $0 == " " }.count
            line = line.dropFirst(indent)
            guard let first = line.first, first != "#", first != "\r" else { continue }
            if let b = block {
                if indent > b { last = l + 1; continue }
                block = nil
            }
            if first == "\t" { return nil }
            if indent == 0, line.hasPrefix("---") || line.hasPrefix("...") { close(to: 0, line: last); continue }
            while line == "-" || line.hasPrefix("- ") {
                // A list may stand at the indent of its key, which then stays open.
                while let top = stack.last, top.indent > indent || (top.indent == indent && e[top.at].item) {
                    e[top.at].end = last
                    stack.removeLast()
                }
                let parent = stack.last?.at ?? -1
                items[parent, default: 0] += 1
                e.append(Entry(key: "\(items[parent]!)", value: nil, line: l + 1, end: l + 1, parent: parent, item: true))
                stack.append((indent, e.count - 1))
                let rest = line.dropFirst(), space = rest.prefix { $0 == " " }.count
                line = rest.dropFirst(space)
                indent += 1 + space
            }
            guard e.count < maxEntries else { return nil }
            if line.isEmpty { last = l + 1; continue }
            var colon: Substring.Index?
            if let q = line.first, q == "\"" || q == "'" {
                if let c = line.dropFirst().firstIndex(of: q) {
                    let after = line[line.index(after: c)...].drop { $0 == " " }
                    if after.first == ":" { colon = after.startIndex }
                }
            } else {
                colon = line.indices.first { line[$0] == ":" && (line.index(after: $0) == line.endIndex || line[line.index(after: $0)] == " ") }
            }
            guard let colon, line.first != "{", line.first != "[" else {
                // An item that is a value, or a line that goes on.
                if let top = stack.last, e[top.at].item, e[top.at].line == l + 1 { e[top.at].value = bare(String(line)) }
                last = l + 1
                continue
            }
            close(to: indent, line: last)
            let key = unquoted(line[..<colon].trimmingCharacters(in: .whitespaces))
            var value: String? = bare(String(line[line.index(after: colon)...]))
            // "base: &base" and "x: !tag": what follows is below.
            if let v = value, v.isEmpty || ((v.hasPrefix("&") || v.hasPrefix("!")) && !v.contains(" ")) { value = nil }
            if let v = value, v.hasPrefix("|") || v.hasPrefix(">") { block = indent }
            e.append(Entry(key: key, value: value, line: l + 1, end: l + 1, parent: stack.last?.at ?? -1))
            stack.append((indent, e.count - 1))
            last = l + 1
        }
        close(to: 0, line: last)
        return e
    }

    /// TOML and INI: "[section]" and "key = value".
    private static func sections(_ text: NSString, _ lines: LineIndex) -> [Entry]? {
        var e: [Entry] = [], section = -1
        for l in 0..<lines.lineCount {
            let r = content(l, text, lines)
            guard r.length > 0 else { continue }
            let line = text.substring(with: NSRange(location: r.location, length: min(r.length, 1_000))).trimmingCharacters(in: .whitespaces)
            guard let first = line.first, first != "#", first != ";" else { continue }
            guard e.count < maxEntries else { return nil }
            if first == "[", let close = line.lastIndex(of: "]") {
                e.append(Entry(key: line[..<close].trimmingCharacters(in: CharacterSet(charactersIn: "[] \"'")), value: nil, line: l + 1, end: l + 1, parent: -1))
                section = e.count - 1
            } else if let eq = line.firstIndex(of: "=") {
                e.append(Entry(key: unquoted(line[..<eq].trimmingCharacters(in: .whitespaces)), value: bare(String(line[line.index(after: eq)...])),
                               line: l + 1, end: l + 1, parent: section))
                if section >= 0 { e[section].end = l + 1 }
            }
        }
        return e
    }

    private static func json(_ text: NSString, _ lines: LineIndex) -> [Entry]? {
        let n = text.length
        var u = [unichar](repeating: 0, count: n)
        text.getCharacters(&u, range: NSRange(location: 0, length: n))
        var e: [Entry] = []
        // The entry each open object or list belongs to (-1: the file itself), and how many items a list has.
        var stack: [(at: Int, list: Bool, count: Int)] = []
        var key: String?, keyLine = 1, line = 1, at = 0
        // An entry for a value that starts here.
        func add(_ value: String?) -> Int? {
            guard let top = stack.last else { return -1 }
            if top.list {
                stack[stack.count - 1].count += 1
                e.append(Entry(key: "\(top.count + 1)", value: value, line: line, end: line, parent: top.at, item: true))
            } else {
                guard let k = key else { return nil }
                e.append(Entry(key: k, value: value, line: keyLine, end: line, parent: top.at))
                key = nil
            }
            return e.count - 1
        }
        while at < n {
            let c = u[at]
            switch c {
            case 10: line += 1; at += 1
            case 13:
                if at + 1 >= n || u[at + 1] != 10 { line += 1 }
                at += 1
            case 32, 9, 44, 58, 0xFEFF: at += 1
            case 47 where at + 1 < n && u[at + 1] == 47:
                while at < n, u[at] != 10, u[at] != 13 { at += 1 }
            case 47 where at + 1 < n && u[at + 1] == 42:
                at += 2
                while at + 1 < n, !(u[at] == 42 && u[at + 1] == 47) { if u[at] == 10 { line += 1 }; at += 1 }
                at = min(n, at + 2)
            case 123, 91:
                guard let i = add(nil), e.count < maxEntries, stack.count < 200 else { return nil }
                stack.append((i, c == 91, 0))
                at += 1
            case 125, 93:
                guard let top = stack.popLast() else { return nil }
                if top.at >= 0 { e[top.at].end = line }
                at += 1
            case 34:
                let start = at + 1
                at = start
                while at < n, u[at] != 34, u[at] != 10 { at += u[at] == 92 ? 2 : 1 }
                guard at < n, u[at] == 34 else { return nil }
                let s = String(decoding: u[start..<min(at, start + 1_000)], as: UTF16.self)
                at += 1
                if let top = stack.last, !top.list, key == nil { key = s; keyLine = line } else {
                    guard add(s) != nil, e.count < maxEntries else { return nil }
                }
            default:
                let start = at
                while at < n, ![44, 93, 125, 10, 13, 32, 9, 47].contains(u[at]) { at += 1 }
                if at == start { at += 1 }
                guard add(String(decoding: u[start..<min(at, start + 1_000)], as: UTF16.self)) != nil, e.count < maxEntries else { return nil }
            }
        }
        return stack.isEmpty ? e : nil
    }
}
