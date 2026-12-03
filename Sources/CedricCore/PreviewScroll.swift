import Foundation

/// The preview's scroll position as the editor takes it.
public enum PreviewScroll {
    /// The line (0-based, within `lineCount` lines) the page reports as its
    /// top, nil if it isn't a usable number. The page computes it from the
    /// blocks' `data-line` attributes, which a Markdown file can write itself
    /// (`data-line="abc"` gives NaN, a huge one infinity), and `Int(_:)` of
    /// those traps.
    public static func targetLine(_ line: Double, lineCount: Int) -> Int? {
        guard line.isFinite, lineCount > 0 else { return nil }
        return max(0, min(Int(max(-1, min(line.rounded(), Double(lineCount)))), lineCount - 1))
    }
}
