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
/// is never held whole. Matches don't overlap.
public enum HexFind {
    public static let maxMatches = 10_000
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

    /// The byte sequences a literal query looks for: its UTF-8, and its
    /// hex bytes when it reads as hex.
    public static func needles(for query: String) -> [[UInt8]] {
        var out = [Array(query.utf8)]
        if let hex = hexBytes(query), hex != out[0] { out.append(hex) }
        return out.filter { !$0.isEmpty }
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
                            maxMatches: Int = maxMatches, isCancelled: () -> Bool = { false }) throws -> Result {
        guard !query.isEmpty, source.length > 0 else { return Result(matches: [], capped: false) }
        if options.regex { return try regexFind(query, options: options, in: source, maxMatches: maxMatches, isCancelled: isCancelled) }
        let needles = needles(for: query)
        guard let longest = needles.map(\.count).max() else { return Result(matches: [], capped: false) }
        let foldCase = !options.caseSensitive
        let folded = needles.map { foldCase ? $0.map(fold) : $0 }
        var matches: [Range<Int64>] = []
        var pos: Int64 = 0
        let length = source.length
        while pos < length {
            if isCancelled() { break }
            // The chunk plus the bytes a match starting in it can reach.
            let want = Int(min(Int64(chunkSize) + Int64(longest), length - pos))
            let buf = source.bytes(offset: pos, count: want)
            if buf.isEmpty { break }
            let chunkEnd = min(Int64(chunkSize), length - pos)  // matches start before this
            var i = 0
            while Int64(i) < chunkEnd && i < buf.count {
                var hit: Int?
                for n in folded where i + n.count <= buf.count {
                    var k = 0
                    while k < n.count {
                        let b = foldCase ? fold(buf[i + k]) : buf[i + k]
                        if b != n[k] { break }
                        k += 1
                    }
                    if k == n.count { hit = n.count; break }
                }
                guard let len = hit else { i += 1; continue }
                var ok = true
                if options.wholeWord {
                    let start = pos + Int64(i)
                    if start > 0 {
                        let before = i > 0 ? buf[i - 1] : (source.bytes(offset: start - 1, count: 1).first ?? 0)
                        if isWord(before) { ok = false }
                    }
                    if ok, start + Int64(len) < length {
                        let after = i + len < buf.count ? buf[i + len] : (source.bytes(offset: start + Int64(len), count: 1).first ?? 0)
                        if isWord(after) { ok = false }
                    }
                }
                if ok {
                    matches.append((pos + Int64(i))..<(pos + Int64(i + len)))
                    if matches.count > maxMatches { return Result(matches: Array(matches.prefix(maxMatches)), capped: true) }
                    i += len
                } else {
                    i += 1
                }
            }
            pos += chunkEnd
        }
        return Result(matches: matches, capped: false)
    }

    private static func regexFind(_ query: String, options: FindOptions, in source: HexSource,
                                  maxMatches: Int, isCancelled: () -> Bool) throws -> Result {
        guard source.length <= maxRegexBytes else { throw Failure.tooLargeForRegex }
        var flags: NSRegularExpression.Options = [.dotMatchesLineSeparators]
        if !options.caseSensitive { flags.insert(.caseInsensitive) }
        guard let re = try? NSRegularExpression(pattern: query, options: flags) else { throw Failure.invalidPattern }
        let bytes = source.bytes(offset: 0, count: Int(source.length))
        let text = String(bytes.map { Character(UnicodeScalar($0)) })
        let ns = text as NSString
        var matches: [Range<Int64>] = []
        var capped = false
        re.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { m, _, stop in
            if isCancelled() { stop.pointee = true; return }
            guard let m, m.range.length > 0 else { return }
            let r = Int64(m.range.location)..<Int64(m.range.location + m.range.length)
            if options.wholeWord {
                if r.lowerBound > 0, isWord(bytes[Int(r.lowerBound - 1)]) { return }
                if r.upperBound < Int64(bytes.count), isWord(bytes[Int(r.upperBound)]) { return }
            }
            matches.append(r)
            if matches.count >= maxMatches { capped = true; stop.pointee = true }
        }
        return Result(matches: matches, capped: capped)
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
