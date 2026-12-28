#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

extension NSTextLayoutManager {
    /// Where a caret at `location` is, in the text container. TextKit leaves
    /// the line's own offset out of an empty range's rectangle, though not
    /// out of any other's: in a line that doesn't start at the left edge
    /// (right-to-left text since macOS 26, an indented paragraph) that
    /// rectangle is too far left.
    public func caretRect(at location: any NSTextLocation) -> CGRect? {
        guard let reported = reportedCaretRect(at: location) else { return nil }
        return reported.offsetBy(dx: lineOffset(of: reported, at: location), dy: 0)
    }

    /// How much too far left TextKit reports a caret at `location`.
    public func caretOffset(at location: any NSTextLocation) -> CGFloat {
        reportedCaretRect(at: location).map { lineOffset(of: $0, at: location) } ?? 0
    }

    private func reportedCaretRect(at location: any NSTextLocation) -> CGRect? {
        var rect: CGRect?
        enumerateTextSegments(in: NSTextRange(location: location), type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
            rect = frame
            return false
        }
        return rect
    }

    private func lineOffset(of caret: CGRect, at location: any NSTextLocation) -> CGFloat {
        guard let fragment = textLayoutFragment(for: location) else { return 0 }
        let y = caret.midY - fragment.layoutFragmentFrame.minY
        return fragment.textLineFragments.first { $0.typographicBounds.minY <= y && y < $0.typographicBounds.maxY }?.typographicBounds.minX ?? 0
    }
}
