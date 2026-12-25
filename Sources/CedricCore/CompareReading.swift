import Foundation

/// A comparison as text, one line for each row, for VoiceOver to read: which
/// line it is, on which side, and what happened to it.
public struct CompareReading: Sendable {
    public let text: String
    /// Where each row starts in `text`, in UTF-16.
    private let starts: [Int]

    public init(left: [String], right: [String], rows: [LineDiff.Row]) {
        var all = "", starts: [Int] = [], at = 0
        starts.reserveCapacity(rows.count)
        for (i, row) in rows.enumerated() {
            starts.append(at)
            let line = Self.reading(row, left: left, right: right) + (i + 1 < rows.count ? "\n" : "")
            all += line
            at += line.utf16.count
        }
        text = all
        self.starts = starts
    }

    static func reading(_ row: LineDiff.Row, left: [String], right: [String]) -> String {
        let l = row.left.map { left[$0] } ?? "", r = row.right.map { right[$0] } ?? ""
        let ln = (row.left ?? 0) + 1, rn = (row.right ?? 0) + 1
        switch row.kind {
        case .same: return String(localized: "Line \(rn): \(r)")
        case .added: return String(localized: "Added, line \(rn): \(r)")
        case .removed: return String(localized: "Removed, line \(ln): \(l)")
        case .changed: return String(localized: "Changed, left line \(ln): \(l) Right line \(rn): \(r)")
        }
    }

    /// A line as the comparison draws it: four spaces for a tab.
    public static func shown(_ line: String) -> String { line.replacingOccurrences(of: "\t", with: "    ") }

    /// The part of `shown(a)` that differs from `b`: `a` minus what both lines begin and end with, compared as
    /// written, so a tab against four spaces is a difference (astra-391).
    public static func differingSpan(_ a: String, _ b: String) -> NSRange {
        let x = Array(a.utf16), y = Array(b.utf16)
        var p = 0
        while p < x.count, p < y.count, x[p] == y[p] { p += 1 }
        var s = 0
        while s < x.count - p, s < y.count - p, x[x.count - 1 - s] == y[y.count - 1 - s] { s += 1 }
        func width(_ units: ArraySlice<UInt16>) -> Int { units.reduce(0) { $0 + ($1 == 9 ? 4 : 1) } }
        return NSRange(location: width(x[..<p]), length: width(x[p..<(x.count - s)]))
    }

    public var length: Int { text.utf16.count }

    /// The row a character is in (the nearest one for a place outside the text).
    public func row(at location: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= location { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    /// A row's characters, its line break included.
    public func range(ofRow row: Int) -> NSRange {
        guard starts.indices.contains(row) else { return NSRange(location: NSNotFound, length: 0) }
        let end = row + 1 < starts.count ? starts[row + 1] : length
        return NSRange(location: starts[row], length: end - starts[row])
    }

    public func string(in range: NSRange) -> String? {
        guard range.location >= 0, range.length >= 0, range.location <= length, range.length <= length - range.location else { return nil }
        return (text as NSString).substring(with: range)
    }
}
