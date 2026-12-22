import Foundation

/// Find in the hex view (astra-377): the find bar of a tab showing a
/// binary file as hex searches the file's bytes, not the hidden empty
/// editor behind it.
///
/// The query is read two ways, and either can match:
/// - as text: its UTF-8 bytes, as the ASCII column shows them;
/// - as hex bytes, when it is only hex digits and spaces with an even
///   number of digits ("48 65 6C", "48656c"): those bytes.
/// Literal text ignores ASCII case unless Match Case is on; a hex query
/// never does. Whole Word keeps a text match only when the bytes on
/// either side are not letters, digits or "_". With Regex on, the query
/// is a regular expression over the bytes, each byte one character
/// (Latin-1), so "." and "\x00" match bytes.
///
/// Reads the file a chunk at a time through HexSource, so a large file
/// is never held whole (a regex search holds it, up to `maxRegexBytes`).
/// Matches don't overlap. A search that is cancelled throws
/// `FindError.cancelled`: never a partial list.
public enum HexFind {
    /// How many matches are listed and counted, as in the text find bar.
    /// `step` searches on past them.
    public static let maxMatches = FindEngine.findBarMatchCap
    static let chunkSize = 4 * 1024 * 1024
    /// The most of a file a regex search reads (the bytes become a string).
    public static let maxRegexBytes: Int64 = 256 * 1024 * 1024

    public struct Result: Equatable, Sendable {
        /// Byte ranges of the matches, in file order.
        public var matches: [Range<Int64>]
        /// More matches than the cap: only the first are listed.
        public var capped: Bool
        public init(matches: [Range<Int64>], capped: Bool) {
            self.matches = matches
            self.capped = capped
        }
    }

    public enum Failure: Error, Equatable {
        case invalidPattern
        case tooLargeForRegex
    }

    /// One byte sequence a literal query looks for.
    struct Needle {
        var bytes: [UInt8]
        /// The query as text: Match Case and Whole Word apply. Hex bytes are exact.
        var isText: Bool
    }

    /// The query's UTF-8, and its hex bytes when it reads as hex.
    static func needles(for query: String) -> [Needle] {
        let text = Array(query.utf8)
        guard !text.isEmpty else { return [] }
        var out = [Needle(bytes: text, isText: true)]
        if let hex = hexBytes(query) { out.append(Needle(bytes: hex, isText: false)) }
        return out
    }

    /// "48 65 6c" or "48656C": the bytes, or nil when the query isn't hex
    /// digits and spaces (an even count of digits).
    public static func hexBytes(_ query: String) -> [UInt8]? {
        let digits = query.unicodeScalars.filter { $0 != " " }
        guard !digits.isEmpty, digits.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var high: UInt8?
        for s in digits {
            guard s.value < 128, let d = hexValue(UInt8(s.value)) else { return nil }
            if let h = high { out.append(h << 4 | d); high = nil } else { high = d }
        }
        return out
    }

    private static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x41 + 10
        case 0x61...0x66: return c - 0x61 + 10
        default: return nil
        }
    }

    private static func fold(_ b: UInt8) -> UInt8 { b >= 0x41 && b <= 0x5A ? b + 0x20 : b }
    private static func isWord(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b >= 0x80
    }

    public static func find(_ query: String, options: FindOptions, in source: HexSource,
                            maxMatches: Int = maxMatches, isCancelled: @Sendable () -> Bool = { false }) throws -> Result {
        var out = Result(matches: [], capped: false)
        try scan(query, options: options, in: source, from: 0, to: source.length, isCancelled: isCancelled) { m in
            if out.matches.count >= maxMatches { out.capped = true; return false }
            out.matches.append(m)
            return true
        }
        return out
    }

    /// Every match starting in `from..<to`, in file order, until `each` returns false.
    private static func scan(_ query: String, options: FindOptions, in source: HexSource, from: Int64, to: Int64,
                             isCancelled: @Sendable () -> Bool, each: (Range<Int64>) -> Bool) throws {
        guard !query.isEmpty, from < min(to, source.length) else { return }
        if options.regex {
            try regexScan(query, options: options, in: source, from: from, to: to, isCancelled: isCancelled, each: each)
        } else {
            try literalScan(needles(for: query), options: options, in: source, from: from, to: to, isCancelled: isCancelled, each: each)
        }
    }

    private static func literalScan(_ needles: [Needle], options: FindOptions, in source: HexSource, from: Int64, to: Int64,
                                    isCancelled: @Sendable () -> Bool, each: (Range<Int64>) -> Bool) throws {
        guard let longest = needles.map(\.bytes.count).max() else { return }
        let folds = !options.caseSensitive
        // Text needles are folded once here; the file's bytes as they are compared.
        let needles = needles.map { n in folds && n.isText ? Needle(bytes: n.bytes.map(fold), isText: true) : n }
        // Bytes no match starts with are skipped with one look-up each.
        var starts = [Bool](repeating: false, count: 256)
        for n in needles {
            starts[Int(n.bytes[0])] = true
            if folds, n.isText, n.bytes[0] >= 0x61, n.bytes[0] <= 0x7A { starts[Int(n.bytes[0] - 0x20)] = true }
        }
        let end = min(to, source.length)
        var pos = from
        while pos < end {
            if isCancelled() { throw FindEngine.FindError.cancelled }
            // The chunk, the byte before it (Whole Word), and past its end what
            // a match starting in it can reach plus one byte (Whole Word).
            let lead = pos > 0 ? 1 : 0
            let buf = source.bytes(offset: pos - Int64(lead), count: lead + chunkSize + longest + 1)
            let stop = min(lead + chunkSize, lead + Int(min(end - pos, Int64(chunkSize))), buf.count)
            guard stop > lead else { return }   // the file shrank
            let base = pos - Int64(lead)
            var i = lead
            let more: Bool = buf.withUnsafeBufferPointer { b in
                starts.withUnsafeBufferPointer { starts in
                    while i < stop {
                        guard starts[Int(b[i])] else { i += 1; continue }
                        guard let n = needles.first(where: { matches($0, at: i, in: b, folds: folds, wholeWord: options.wholeWord) }) else { i += 1; continue }
                        let start = base + Int64(i)
                        i += n.bytes.count
                        if !each(start..<(start + Int64(n.bytes.count))) { return false }
                    }
                    return true
                }
            }
            guard more else { return }
            // Past the chunk's end when a match ran over it: matches don't overlap.
            pos = base + Int64(i)
        }
    }

    private static func matches(_ n: Needle, at i: Int, in b: UnsafeBufferPointer<UInt8>, folds: Bool, wholeWord: Bool) -> Bool {
        let end = i + n.bytes.count
        guard end <= b.count else { return false }
        for k in 0..<n.bytes.count {
            let c = b[i + k]
            if (folds && n.isText ? fold(c) : c) != n.bytes[k] { return false }
        }
        guard wholeWord, n.isText else { return true }
        return !(i > 0 && isWord(b[i - 1])) && !(end < b.count && isWord(b[end]))
    }

    private static func regexScan(_ query: String, options: FindOptions, in source: HexSource, from: Int64, to: Int64,
                                  isCancelled: @Sendable () -> Bool, each: (Range<Int64>) -> Bool) throws {
        guard source.length <= maxRegexBytes else { throw Failure.tooLargeForRegex }
        var flags: NSRegularExpression.Options = [.dotMatchesLineSeparators]
        if !options.caseSensitive { flags.insert(.caseInsensitive) }
        guard var re = try? NSRegularExpression(pattern: query, options: flags) else { throw Failure.invalidPattern }
        if options.wholeWord {
            // The same word bytes as `isWord`.
            let word = #"[0-9A-Za-z_\x{80}-\x{FF}]"#
            guard let whole = try? NSRegularExpression(pattern: "(?<!\(word))(?:\(query))(?!\(word))", options: flags)
            else { throw Failure.invalidPattern }
            re = whole
        }
        // One UTF-16 unit for each byte, made by Foundation in one step: a
        // Swift String built a Character at a time took 16 bytes for each.
        guard let text = source.latin1String() else { return }
        let end = min(to, Int64(text.length))
        guard from < end else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + FindEngine.timeLimit(forLength: text.length)
        var failure: FindEngine.FindError?
        re.enumerateMatches(in: text as String, options: [.reportProgress, .withoutAnchoringBounds, .withTransparentBounds],
                            range: NSRange(location: Int(from), length: text.length - Int(from))) { m, _, stop in
            if isCancelled() { failure = .cancelled; stop.pointee = true; return }
            if ProcessInfo.processInfo.systemUptime >= deadline { failure = .timedOut; stop.pointee = true; return }
            guard let r = m?.range, r.length > 0 else { return }
            if Int64(r.location) >= end || !each(Int64(r.location)..<Int64(r.location + r.length)) { stop.pointee = true }
        }
        if let failure { throw failure }
    }

    /// Next / Previous from `found`, this query's matches. When the list was
    /// capped and the answer lies past its end, the file is searched on from
    /// there, so every match can be reached.
    public static func step(_ query: String, options: FindOptions, in source: HexSource, found: Result, from: Int64, backwards: Bool,
                            isCancelled: @Sendable () -> Bool = { false }) throws -> Range<Int64>? {
        guard found.capped, let last = found.matches.last else { return step(found.matches, from: from, backwards: backwards) }
        if backwards {
            // Before a listed match (not the first): in the list.
            if from <= last.upperBound, let m = found.matches.last(where: { $0.lowerBound < from }) { return m }
            let wraps = from <= last.upperBound
            var hit: Range<Int64>?
            try scan(query, options: options, in: source, from: last.upperBound, to: wraps ? source.length : from, isCancelled: isCancelled) { hit = $0; return true }
            return hit ?? last
        }
        if let m = found.matches.first(where: { $0.lowerBound >= from }) { return m }
        var hit: Range<Int64>?
        try scan(query, options: options, in: source, from: max(from, last.upperBound), to: source.length, isCancelled: isCancelled) { hit = $0; return false }
        return hit ?? found.matches.first
    }

    /// Next / Previous: the match after (before) the byte offset, wrapping
    /// around. For next, the offset is the end of the current match or the
    /// caret; for previous, the start of the current match or the caret.
    public static func step(_ matches: [Range<Int64>], from: Int64, backwards: Bool) -> Range<Int64>? {
        guard !matches.isEmpty else { return nil }
        if backwards {
            return matches.last { $0.lowerBound < from } ?? matches.last
        }
        return matches.first { $0.lowerBound >= from } ?? matches.first
    }
}
