import Foundation

/// The errors, warnings and failures of a log, counted here for a question about them. A model sees a part of a long log,
/// and says "no warnings are present" with no doubt when that part has none.
public enum LogFigures {
    /// Longer logs get no figures: this runs on the main thread when the question is asked.
    static let maxLength = 8_000_000
    static let maxText = 1_600
    static let maxLine = 220

    private static let asked = try! NSRegularExpression(
        pattern: #"\b(?:errors?|warn(?:ings?|s|ed)?|fail(?:s|ed|ures?|ing)?|fatals?|criticals?|exceptions?|crash(?:es|ed|ing)?|panic(?:s|ked)?|problems?|issues?|wrong|trouble|broken?)\b"#,
        options: [.caseInsensitive])

    public static func asks(_ question: String) -> Bool {
        asked.firstMatch(in: question, range: NSRange(location: 0, length: (question as NSString).length)) != nil
    }

    public struct Figures: Equatable, Sendable {
        /// For the model: the counts, then one row ("2711| …") for each kind of line.
        public var text: String
        /// The lines (from 1) it holds.
        public var lines: IndexSet
    }

    enum Level: Int, CaseIterable {
        case fatal, error, warning, says
        var title: String {
            switch self {
            case .fatal: "FATAL or CRITICAL"
            case .error: "ERROR"
            case .warning: "WARNING"
            case .says: "other lines that say something failed"
            }
        }
    }

    private static let levels: [String: Level] = [
        "FATAL": .fatal, "CRITICAL": .fatal, "CRIT": .fatal, "EMERG": .fatal, "ALERT": .fatal, "PANIC": .fatal, "FAULT": .fatal,
        "SEVERE": .error, "ERROR": .error, "ERR": .error, "WARNING": .warning, "WARN": .warning,
    ]
    /// Levels that are no trouble.
    private static let calm: Set<String> = ["INFO", "DEBUG", "NOTICE", "TRACE", "DEFAULT", "VERBOSE"]
    private static let failing: Set<String> = ["fail", "fails", "failed", "failing", "failure", "failures", "exception", "exceptions", "traceback",
                                               "crash", "crashed", "crashes", "panic", "panicked", "aborted", "error", "errors", "fatal"]

    /// Half of a sample of its lines start with a time and have a level or a process, or start with a level.
    static func isLog(_ text: NSString, lines: LineIndex) -> Bool {
        var seen = 0, log = 0
        let step = max(1, lines.lineCount / 60)
        for i in stride(from: 0, to: lines.lineCount, by: step) {
            let r = lines.contentRange(ofLine: i)
            let t = text.substring(with: NSRange(location: r.location, length: min(r.length, maxLine))).trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            seen += 1
            if ProseDetector.looksLikeLog(t) || t.range(of: #"^[\[<]?(?:INFO|WARN|WARNING|ERROR|DEBUG|TRACE|FATAL|NOTICE)\b"#, options: .regularExpression) != nil { log += 1 }
        }
        return log >= 2 && log * 2 >= seen
    }

    /// The figures for `question`, or nil: it asks about something else, or this is no log.
    public static func figures(for question: String, in text: NSString, lines: LineIndex) -> Figures? {
        guard asks(question), text.length > 0, text.length <= maxLength, isLog(text, lines: lines) else { return nil }
        struct Kind { var first: Int; var last: Int; var count: Int }
        var counts = [Int](repeating: 0, count: Level.allCases.count)
        var kinds: [Level: [String: Kind]] = [:]
        var units = [unichar](repeating: 0, count: maxLine)
        for i in 0..<lines.lineCount {
            let r = lines.contentRange(ofLine: i)
            let n = min(r.length, maxLine)
            guard n > 0 else { continue }
            text.getCharacters(&units, range: NSRange(location: r.location, length: n))
            guard let (level, key) = classify(units, n) else { continue }
            counts[level.rawValue] += 1
            if var k = kinds[level]?[key] {
                k.last = i + 1; k.count += 1
                kinds[level]![key] = k
            } else if (kinds[level]?.count ?? 0) < 2_000 {
                kinds[level, default: [:]][key] = Kind(first: i + 1, last: i + 1, count: 1)
            }
        }
        // The empty line after the last line break is none.
        let total = grouped(lines.lineCount - (lines.contentRange(ofLine: lines.lineCount - 1).length == 0 && lines.lineCount > 1 ? 1 : 0))
        if counts.allSatisfy({ $0 == 0 }) {
            return Figures(text: "None of the \(total) lines has the level ERROR, WARNING or worse, or says that something failed.", lines: IndexSet())
        }
        var out = "In all \(total) lines: " + Level.allCases.filter { $0 != .says || counts[$0.rawValue] > 0 }
            .map { "\($0.title): \(grouped(counts[$0.rawValue]))" }.joined(separator: "; ") + "."
        var shown = IndexSet()
        for level in Level.allCases {
            guard let found = kinds[level] else { continue }
            // The most frequent first; each level gets a share of the room, and what it leaves goes to the next.
            let sorted = found.values.sorted { ($0.count, $1.first) > ($1.count, $0.first) }
            var room = (maxText - out.utf16.count) / (level == .says ? 1 : 2), left = 0
            out += "\n\(level.title):"
            for k in sorted {
                let r = lines.contentRange(ofLine: k.first - 1)
                var row = "\n\(k.first)| " + text.substring(with: text.rangeOfComposedCharacterSequences(for: NSRange(location: r.location, length: min(r.length, maxLine))))
                if k.count > 1 { row += " (and \(grouped(k.count - 1)) more like it, the last on line \(k.last))" }
                guard row.utf16.count <= room else { left += 1; continue }
                room -= row.utf16.count
                out += row
                shown.insert(k.first)
            }
            if left > 0 { out += "\n(\(grouped(left)) more kinds of line, not shown)" }
        }
        return Figures(text: out, lines: shown)
    }

    private static func grouped(_ n: Int) -> String {
        n.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }

    /// The level of a line, and what is left of it without its numbers: lines that differ only in those are one kind.
    /// The first level word decides ("INFO retry after error" is INFO). One in small letters counts where a level stands:
    /// "[error]", "level=error", "error:", or in a column of its own.
    static func classify(_ u: [unichar], _ n: Int) -> (Level, String)? {
        func letter(_ c: unichar) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        var level: Level?, decided = false, says = false, after = 0
        var i = 0
        while i < n {
            guard letter(u[i]) else { i += 1; continue }
            var j = i, upper = true
            while j < n, letter(u[j]) { if u[j] >= 97 { upper = false }; j += 1 }
            defer { i = j }
            let length = j - i
            guard length >= 3, !(i > 0 && (u[i - 1] == 95 || (u[i - 1] >= 48 && u[i - 1] <= 57))), !(j < n && u[j] == 95) else { continue }
            guard length <= 10 || !says else { continue }
            let word = String(decoding: u[i..<j], as: UTF16.self)
            let l = decided || length > 8 ? nil : levels[word.uppercased()]
            if l != nil || (!decided && length <= 8 && calm.contains(word.uppercased())) {
                let before = i > 0 ? u[i - 1] : 32, next = j < n ? u[j] : 32
                let column = next == 9 || (next == 32 && j + 1 < n && u[j + 1] == 32)
                if upper || [91, 61, 34, 60, 124].contains(before) || next == 58 || next == 93 || column {
                    level = l; decided = true; after = j
                    continue
                }
            }
            guard !says else { continue }
            let small = word.lowercased()
            guard failing.contains(small) || (length > 9 && word.hasSuffix("Exception")) || (length > 6 && word.hasSuffix("Error")) else { continue }
            // "0 failed", "no errors", "errors=0": nothing did.
            var b = i - 1
            while b >= 0, u[b] == 32 { b -= 1 }
            let none = b >= 0 && u[b] == 48 && (b == 0 || !(u[b - 1] >= 48 && u[b - 1] <= 57) && u[b - 1] != 46)
            let no = b >= 1 && (u[b] | 32) == 111 && (u[b - 1] | 32) == 110 && (b == 1 || !letter(u[b - 2]))
            var e = j
            while e < n, u[e] == 32 || u[e] == 58 || u[e] == 61 { e += 1 }
            let zero = e > j && e < n && u[e] == 48 && (e + 1 == n || !(u[e + 1] >= 48 && u[e + 1] <= 57) && u[e + 1] != 46 && !letter(u[e + 1]))
            if !none, !no, !zero { says = true }
        }
        guard let found = level ?? (says ? .says : nil) else { return nil }
        // Its message: from the level on, or all of it after the time.
        let key = u[after..<n].filter { !($0 >= 48 && $0 <= 57) }.prefix(90)
        return (found, String(decoding: key, as: UTF16.self))
    }
}
