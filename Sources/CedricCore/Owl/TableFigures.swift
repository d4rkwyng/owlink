import Foundation

/// Counts and sums over a table in the document (CSV, TSV, a Markdown table), worked out here for a question that asks
/// for one ("How many rows are for the North region?", "total units in the West"). A language model counts badly, and
/// one that sees a part of the table counts only that part, and says so with no doubt (cedric-use-06).
public enum TableFigures {
    /// Longer documents get no figures: the table is read on the main thread when the question is asked (0.2 s here).
    static let maxLength = 1_500_000
    static let maxText = 1_200

    // MARK: The question

    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let asked = regex(#"\bhow\s+(?:many|much)\b|\b(?:number|count|sum|total|average|mean)\s+(?:of|for|number|units?|amount)\b|\b(?:count|add\s+up|sum\s+up|total|totals|sum|average|altogether)\b"#)
    /// Conditions these figures can't hold. Figures without them would answer another question.
    private static let unhandled = regex(#"\b(?:not|no|never|except|excluding|without|other\s+than|besides|before|after|since|until|between|from\s+\S+\s+to|first|last|top|bottom|or|either|neither|if|(?<!at\s)(?:most|least)|highest|lowest|percent|percentage|ratio|difference|compared?|versus|vs|words?|characters|lines?|times|sheets?)\b|n[’']t\b|%"#)
    private static let different = regex(#"\b(?:different|distinct|unique)\b"#)
    private static let grouped = regex(#"\b(?:per|by|for\s+each|in\s+each|for\s+every|in\s+every|each|every)\s+"#)
    private static let compared = regex(#"\b(more\s+than|over|above|greater\s+than|at\s+least|less\s+than|under|below|fewer\s+than|at\s+most|exactly)\s+[$€£]?(-?\d[\d,]*(?:\.\d+)?)"#)
    private static let goesOn = regex(#"^\s*(?:and|what\s+about|how\s+about|same)\b"#)

    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// Whether `question` asks for a count or a sum. `earlier` is the question before it: "And for the South?" asks for
    /// the same again.
    public static func asks(_ question: String, after earlier: String? = nil) -> Bool {
        if has(asked, question) { return true }
        guard let earlier, question.count <= 80, has(goesOn, question) else { return false }
        return has(asked, earlier)
    }

    /// Lower case, words only, one space around each: " how many rows ". A phrase is looked for in the same form, so
    /// only whole words match.
    static func words(_ s: String) -> String {
        " " + s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
    }

    private static let plain: Set<String> = [
        "how", "many", "much", "number", "count", "sum", "total", "totals", "average", "mean", "altogether", "add", "up", "of", "for", "the",
        "a", "an", "in", "on", "at", "to", "by", "per", "each", "every", "is", "are", "was", "were", "be", "been", "do", "does", "did", "has",
        "have", "had", "there", "it", "its", "this", "that", "these", "those", "all", "and", "with", "what", "which", "about", "same", "give",
        "me", "tell", "show", "please", "can", "could", "you", "we", "i", "they", "row", "rows", "record", "records", "entry", "entries", "item",
        "items", "table", "file", "document", "csv", "tsv", "column", "columns", "value", "values", "data", "list", "listed", "different",
        "distinct", "unique", "whole", "entire", "overall", "s", "from", "then"]

    // MARK: The table

    struct Table {
        var header: [String]
        var rows: [[String]]
        /// Rows left out: they add up the others.
        var totals = 0
        var first = 0, last = 0

        func cell(_ r: Int, _ c: Int) -> String { c < rows[r].count ? rows[r][c].trimmingCharacters(in: .whitespaces) : "" }

        init?(_ all: [[String]], lines: [Int]) {
            let kept = all.indices.filter { !all[$0].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } && !(all[$0].first?.hasPrefix("#") ?? false) }
            guard kept.count >= 2, let start = kept.first, let end = kept.last, all[start].count >= 2 else { return nil }
            var body = kept.dropFirst().map { all[$0] }
            let names = all[start].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            // A number at the top of a column of numbers: the file has no header.
            if names.indices.contains(where: { c in
                TableFigures.number(names[c], comma: false) != nil && body.allSatisfy { c >= $0.count || $0[c].isEmpty || TableFigures.number($0[c], comma: false) != nil }
            }) {
                header = names.indices.map { "column \($0 + 1)" }
                body.insert(all[start], at: 0)
            } else {
                header = names
            }
            let sums = body.filter { row in
                let lead = TableFigures.words(row.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "")
                return [" total ", " totals ", " subtotal ", " grand total ", " sum "].contains { lead.hasPrefix($0) }
            }.count
            rows = sums == 0 ? body : body.filter { row in
                let lead = TableFigures.words(row.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "")
                return ![" total ", " totals ", " subtotal ", " grand total ", " sum "].contains { lead.hasPrefix($0) }
            }
            totals = sums
            first = lines[start] + 1
            last = lines[end] + 1
            guard !rows.isEmpty else { return nil }
        }
    }

    static func tables(in text: NSString, language: String?, fileName: String?) -> [Table] {
        guard text.length > 0, text.length <= maxLength else { return [] }
        let ext = ((fileName ?? "") as NSString).pathExtension.lowercased()
        if language == "csv" || ["csv", "tsv", "tab", "psv"].contains(ext) {
            let dialect = CSV.dialect(for: text, fileName: fileName)
            guard !dialect.variantCalls else { return [] }
            let t = CSV.parse(text, dialect: dialect)
            guard t.unclosedQuoteLine == nil, !t.truncated else { return [] }
            return Table(t.rows, lines: t.rowLines).map { [$0] } ?? []
        }
        guard language == "markdown" || ["md", "markdown"].contains(ext), text.range(of: "|").location != NSNotFound else { return [] }
        var out: [Table] = [], block: [String] = [], from = 0, fenced: Character?
        let lines = (text as String).split(separator: "\n", omittingEmptySubsequences: false)
        func close() {
            if block.count >= 3, MarkdownTable.isDelimiter(block[1]), !MarkdownTable.isDelimiter(block[0]) {
                let at = [from] + (2..<block.count).map { from + $0 }
                let cells = ([block[0]] + block.dropFirst(2)).map { MarkdownTable.cells($0).map(\.text) }
                if let t = Table(cells, lines: at) { out.append(t) }
            }
            block = []
        }
        for (i, l) in lines.enumerated() {
            let line = String(l.last == "\r" ? l.dropLast() : l), lead = line.drop { $0 == " " }
            if lead.hasPrefix("```") || lead.hasPrefix("~~~") {
                close()
                if fenced == nil { fenced = lead.first } else if fenced == lead.first { fenced = nil }
            } else if fenced == nil, line.contains("|"), MarkdownTable.isRow(line) {
                if block.isEmpty { from = i }
                block.append(line)
            } else if !block.isEmpty {
                close()
            }
        }
        close()
        return out
    }

    // MARK: Numbers

    private static let point = regex(#"^-?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$"#), commaDecimal = regex(#"^-?(?:\d+|\d{1,3}(?:\.\d{3})+)(?:,\d+)?$"#)

    private static let posix = Locale(identifier: "en_US_POSIX")

    /// A cell as a number: "1,234.50", "$12", "€ 1.234,50" (`comma`: a comma starts the decimals). nil for anything else.
    static func number(_ cell: String, comma: Bool) -> Decimal? {
        var s = cell.trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥ \u{A0}\u{202F}\t"))
        guard !s.isEmpty, s.utf16.count <= 30 else { return nil }
        s = s.replacingOccurrences(of: "−", with: "-")
        if s.hasPrefix("-") { s = "-" + s.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥ \u{A0}")) }
        // Most cells: digits and at most one point.
        if !comma, s.utf8.count <= 15, s.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || $0 == 46 }), s.utf8.filter({ $0 == 46 }).count <= 1,
           s.utf8.first != 46, s.utf8.last != 46 {
            return Decimal(string: s, locale: posix)
        }
        guard has(comma ? commaDecimal : point, s) else { return nil }
        s = comma ? s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") : s.replacingOccurrences(of: ",", with: "")
        return Decimal(string: s, locale: posix)
    }

    /// The column's numbers, one for each row (nil: a blank cell). nil when any cell is something else.
    static func numbers(_ t: Table, _ c: Int) -> [Decimal?]? {
        // One way of writing for the whole column: "3,5" next to "1,234" is a decimal comma in both.
        for comma in [false, true] {
            var out: [Decimal?] = [], any = false, ok = true
            for r in t.rows.indices {
                let s = t.cell(r, c)
                if s.isEmpty { out.append(nil); continue }
                guard let n = number(s, comma: comma) else { ok = false; break }
                out.append(n)
                any = true
            }
            if ok, any { return out }
        }
        return nil
    }

    // MARK: The figures

    /// The figures for `question` over the document's tables, as plain lines, or nil: it asks for none, there is no
    /// table, or it has a condition these can't hold.
    public static func text(for question: String, after earlier: String? = nil, in text: NSString, language: String?, fileName: String?) -> String? {
        guard asks(question, after: earlier) else { return nil }
        let goes = !has(asked, question)
        let whole = goes ? question + " " + (earlier ?? "") : question
        guard !has(unhandled, question), !goes || !has(unhandled, whole) else { return nil }
        let tables = tables(in: text, language: language, fileName: fileName)
        guard !tables.isEmpty, tables.count <= 20 else { return nil }
        // More than one table: only those with something the question names.
        let read = tables.map { figures($0, question: question, columnsFrom: whole, named: tables.count > 1) }
        let out = read.compactMap { $0 }
        guard !out.isEmpty, out.count <= 2 else { return nil }
        let joined = out.joined(separator: "\n")
        return joined.utf16.count <= maxText ? joined : nil
    }

    private static func figures(_ t: Table, question: String, columnsFrom whole: String, named: Bool) -> String? {
        var asked = words(question)
        let all = words(whole)
        func names(_ c: Int, in s: String) -> Bool {
            let n = words(t.header[c]).dropFirst().dropLast()
            guard !n.isEmpty, n.count > 1 || t.header[c].count > 1 else { return false }
            return s.contains(" \(n) ") || s.contains(" \(n)s ") || (n.hasSuffix("s") && s.contains(" \(n.dropLast()) "))
        }
        let columns = t.header.indices.filter { names($0, in: all) }
        // Only the columns it takes: those named, and for a sum with none named the first four of numbers.
        var numeric: [Int: [Decimal?]] = [:]
        for c in columns { numeric[c] = numbers(t, c) }
        let wantsSum = all.range(of: " (how much|total|totals|sum|average|mean|add|altogether) ", options: .regularExpression) != nil
        if numeric.isEmpty, wantsSum {
            for c in t.header.indices where numeric.count < 4 { numeric[c] = numbers(t, c) }
        }

        // "more than 10 units": the number belongs to the one column of numbers the question names.
        var keep = Array(repeating: true, count: t.rows.count), conditions: [String] = []
        let ns = question as NSString
        let limits = compared.matches(in: question, range: NSRange(location: 0, length: ns.length))
        if !limits.isEmpty {
            let named = columns.filter { numeric[$0] != nil }
            guard limits.count == 1, named.count == 1, let c = named.first, let values = numeric[c],
                  let limit = number(ns.substring(with: limits[0].range(at: 2)), comma: false) else { return nil }
            let how = words(ns.substring(with: limits[0].range(at: 1))).trimmingCharacters(in: .whitespaces)
            for r in t.rows.indices {
                guard let v = values[r] else { keep[r] = false; continue }
                switch how {
                case "more than", "over", "above", "greater than": keep[r] = v > limit
                case "at least": keep[r] = v >= limit
                case "less than", "under", "below", "fewer than": keep[r] = v < limit
                case "at most": keep[r] = v <= limit
                default: keep[r] = v == limit
                }
            }
            conditions.append("\(t.header[c]) \(how) \(limit)")
            asked = words(ns.replacingCharacters(in: limits[0].range, with: " "))
        }

        // The cells the question names, whole and word for word.
        var found: [(column: Int, value: String, key: String)] = []
        let headers = Set(t.header.map(words)), room = question.utf8.count + 8
        for c in t.header.indices {
            var seen = Set<String>(), before: String?
            for r in t.rows.indices where c < t.rows[r].count {
                let raw = t.rows[r][c]
                // Cheap first, a long table has many cells: the same as above, or longer than the question.
                guard raw != before, !raw.isEmpty, raw.utf8.count <= room, seen.insert(raw).inserted else { continue }
                before = raw
                let v = raw.trimmingCharacters(in: .whitespaces)
                let key = words(v)
                guard key.count > 2, !headers.contains(key), !plain.contains(key.trimmingCharacters(in: .whitespaces)),
                      asked.contains(key) || asked.contains(key.dropLast() + "s ") else { continue }
                // One letter ("A") must be written as it is in the table.
                if key.count == 3, !question.contains(v) { continue }
                if !found.contains(where: { $0.column == c && $0.key == key }) { found.append((c, v, key)) }
            }
        }
        // "New York" also names "York": the longer one is meant.
        found = found.filter { f in !found.contains { $0.key != f.key && $0.key.contains(f.key) } }
        // The same word in two columns: the one the question names, else it isn't clear which.
        for key in Set(found.map(\.key)) {
            let here = found.filter { $0.key == key }.map(\.column)
            guard here.count > 1 else { continue }
            let one = here.filter { columns.contains($0) }
            guard one.count == 1 else { return nil }
            found.removeAll { $0.key == key && $0.column != one[0] }
        }
        if named, found.isEmpty, columns.isEmpty { return nil }

        // Columns to add up: those named, else none ("how many rows") or, when a sum is asked for, a few.
        var sums = columns.filter { numeric[$0] != nil }
        if sums.isEmpty { sums = numeric.keys.sorted() }

        func show(_ d: Decimal) -> String { NSDecimalNumber(decimal: d).description(withLocale: posix) }
        func line(_ what: String, _ rows: [Int]) -> String {
            var s = "\(what): \(rows.count) \(rows.count == 1 ? "row" : "rows")"
            for c in sums {
                let v = rows.compactMap { numeric[c]![$0] }
                guard !v.isEmpty else { continue }
                let sum = v.reduce(Decimal(0), +)
                var mean = sum / Decimal(v.count), short = Decimal()
                NSDecimalRound(&short, &mean, 2, .plain)
                s += "; \(t.header[c]): sum \(show(sum)), average \(show(short))"
                if v.count != rows.count { s += " (\(rows.count - v.count) blank)" }
            }
            return s
        }
        var matches: [String: Bool] = [:]
        func same(_ r: Int, _ c: Int, _ key: String) -> Bool {
            guard c < t.rows[r].count, t.rows[r][c].utf8.count <= room else { return false }
            let k = key + t.rows[r][c]
            if let known = matches[k] { return known }
            let equal = words(t.rows[r][c]) == key
            matches[k] = equal
            return equal
        }
        let kept = t.rows.indices.filter { keep[$0] }
        var out = ["Table on lines \(t.first)-\(t.last), columns: \(t.header.prefix(20).joined(separator: ", ")).",
                   line("All rows", Array(t.rows.indices))]
        if t.totals > 0 { out.append("Left out: \(t.totals) \(t.totals == 1 ? "row" : "rows") of totals.") }

        let byColumn = Dictionary(grouping: found, by: \.column)
        // Two values of one column ("North and South") are two groups; values of different columns hold together.
        let several = byColumn.values.filter { $0.count > 1 }
        guard several.count <= 1 else { return nil }
        let fixed = byColumn.values.filter { $0.count == 1 }.map { $0[0] }.sorted { $0.column < $1.column }
        let base = kept.filter { r in fixed.allSatisfy { same(r, $0.column, $0.key) } }
        conditions = fixed.map { "\(t.header[$0.column]) is \($0.value)" } + conditions
        let label = conditions.isEmpty ? "" : "Rows where " + conditions.joined(separator: " and ")
        if !conditions.isEmpty { out.append(line(label, base)) }
        for f in several.first ?? [] {
            out.append(line((label.isEmpty ? "Rows where " : label + " and ") + "\(t.header[f.column]) is \(f.value)", base.filter { same($0, f.column, f.key) }))
        }

        // "per region", "different products".
        let perColumn = has(grouped, question) ? t.header.indices.filter { c in
            let n = words(t.header[c]).trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { return false }
            return all.range(of: " (per|by|each|every) (the )?\(NSRegularExpression.escapedPattern(for: n))s? ", options: .regularExpression) != nil
        } : []
        let distinct = has(different, question) ? columns : []
        guard !has(grouped, question) || !perColumn.isEmpty, !has(different, question) || !distinct.isEmpty else { return nil }
        for c in Set(perColumn + distinct).sorted() {
            var groups: [String: [Int]] = [:], order: [String] = []
            for r in base where !t.cell(r, c).isEmpty {
                let k = words(t.cell(r, c))
                if groups[k] == nil { order.append(k) }
                groups[k, default: []].append(r)
            }
            out.append("Different values of \(t.header[c]): \(order.count)")
            if perColumn.contains(c) {
                guard order.count <= 12 else { return nil }
                for k in order { out.append(line("\(t.header[c]) \(t.cell(groups[k]![0], c))", groups[k]!)) }
            }
        }

        // Said outright: a condition no cell matches would otherwise be answered with the count of all rows.
        var rest = asked
        for f in found { rest = rest.replacingOccurrences(of: f.key.dropLast(), with: " ") }
        for h in t.header { rest = rest.replacingOccurrences(of: words(h).dropLast(), with: " ") }
        let unused = rest.split(separator: " ").map(String.init).filter { !plain.contains($0) && $0.count > 1 }
        if !unused.isEmpty { out.append("Not taken into account: the question's words \(unused.prefix(8).joined(separator: ", ")).") }
        return out.joined(separator: "\n")
    }
}
