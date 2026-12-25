import UIKit
import CedricCore

/// Colours the text view from the core's `HighlightEngine`, as the Mac's
/// SyntaxColorizer does: only the lines near the viewport, as
/// foreground-colour attributes on the text storage. Tracks which lines are
/// coloured so scrolling back is free; an edit uncolours from the edited
/// line down (or only the edited lines for languages without cross-line
/// state).
@MainActor
final class SyntaxColorizer {
    private weak var textView: UITextView?
    let engine: HighlightEngine
    private var colored = IndexSet()
    private var colors: [TokenKind: UIColor] = [:]
    private(set) var foreground: UIColor = .label
    private var pending = false
    static let margin = 80
    /// Seconds one pass may spend scanning lines above the viewport.
    static let scanBudget: TimeInterval = 0.008
    var lineIndex: () -> LineIndex = { LineIndex() }

    init(textView: UITextView, language: Language) {
        self.textView = textView
        engine = HighlightEngine(language: language)
    }

    func setPalette(_ p: EditorPalette) {
        colors = Dictionary(uniqueKeysWithValues: TokenKind.allCases.map { ($0, UIColor(hex: p.color(for: $0))) })
        foreground = UIColor(hex: p.foreground)
        recolorAll()
    }

    func setLanguage(_ l: Language) {
        engine.setLanguage(l)
        recolorAll()
    }

    func recolorAll() {
        guard let tv = textView else { return }
        let storage = tv.textStorage
        colored = IndexSet()
        engine.invalidateAll()
        if storage.length > 0, tv.markedTextRange == nil {
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: foreground, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        colorViewport()
    }

    func textDidChange(firstLine: Int, lastLine: Int, lineDelta: Int) {
        engine.invalidate(fromLine: firstLine)
        if Languages.tokenizer(for: engine.language).carriesState || lineDelta != 0 {
            colored.remove(integersIn: firstLine..<Int.max)
        } else {
            colored.remove(integersIn: firstLine...max(firstLine, lastLine))
        }
        scheduleViewport()
    }

    func scheduleViewport() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            self.colorViewport()
        }
    }

    /// The UTF-16 range on screen.
    static func visibleRange(_ tv: UITextView) -> NSRange? {
        let r = tv.bounds
        // No size yet: nothing to measure a long line for.
        if r.isEmpty, r.origin == .zero, tv.textStorage.length >= longLine { return NSRange(location: 0, length: 0) }
        let end = laidOutEnd(above: r.maxY, in: tv)
        let last = longLineCharacters(at: CGPoint(x: r.maxX, y: end?.y ?? r.maxY), in: tv)
        if let last, let first = longLineCharacters(at: CGPoint(x: r.minX, y: r.minY), in: tv) {
            let start = min(first.location, last.location)
            return NSRange(location: start, length: max(NSMaxRange(first), NSMaxRange(last)) - start)
        }
        guard let a = tv.closestPosition(to: CGPoint(x: r.minX, y: r.minY)) else { return nil }
        let s = tv.offset(from: tv.beginningOfDocument, to: a), e: Int
        if let end {
            e = last.map { NSMaxRange($0) } ?? end.offset
        } else {
            guard let b = tv.closestPosition(to: CGPoint(x: r.maxX, y: r.maxY)) else { return nil }
            e = tv.offset(from: tv.beginningOfDocument, to: b)
        }
        return NSRange(location: min(s, e), length: abs(e - s))
    }

    /// Where the text laid out so far ends, when that is above `bottom` (a y in its last line, and its end's offset);
    /// nil when it goes on below. Found down from the top of the view, never by asking what is at `bottom`: below the
    /// text's end, after edits with no layout between them, TextKit looked for that forever and Owlink hung. Never
    /// asks for layout either: that can disturb a layout pass under way (on the Mac the text's height collapsed). Lines
    /// not laid out yet come with the next pass.
    private static func laidOutEnd(above bottom: CGFloat, in tv: UITextView) -> (y: CGFloat, offset: Int)? {
        guard let layout = tv.textLayoutManager, let manager = layout.textContentManager else { return nil }
        let inset = tv.textContainerInset.top
        let top = CGPoint(x: 0, y: max(0, tv.bounds.minY - inset))
        guard let first = layout.textLayoutFragment(for: top) else { return nil }
        var last = first, goesOn = false
        layout.enumerateTextLayoutFragments(from: first.rangeInElement.location, options: []) {
            guard $0.state == .layoutAvailable else { return false }
            last = $0
            goesOn = $0.layoutFragmentFrame.maxY + inset > bottom
            return !goesOn
        }
        guard !goesOn else { return nil }
        var end = manager.offset(from: layout.documentRange.location, to: last.rangeInElement.endLocation)
        if let shown = layout.textViewportLayoutController.viewportRange {
            end = max(end, manager.offset(from: layout.documentRange.location, to: shown.endLocation))
        }
        return (last.layoutFragmentFrame.maxY + inset - 1, min(end, tv.textStorage.length))
    }

    /// From this length on, a line is asked for the character at a point
    /// itself. `closestPosition(to:)` measures every caret position of the
    /// line first, about a second for 500,000 characters, on each call.
    static let longLine = 5_000

    /// The character (all of it, for an emoji) at a point of a long line;
    /// nil in a shorter one. A point below the text is in its last line.
    private static func longLineCharacters(at point: CGPoint, in tv: UITextView) -> NSRange? {
        guard tv.textStorage.length >= longLine,
              let layout = tv.textLayoutManager, let manager = layout.textContentManager else { return nil }
        let p = CGPoint(x: point.x - tv.textContainerInset.left, y: point.y - tv.textContainerInset.top)
        var found = layout.textLayoutFragment(for: p)
        if found == nil {
            layout.enumerateTextLayoutFragments(from: layout.documentRange.endLocation, options: .reverse) { found = $0; return false }
            if let last = found, last.layoutFragmentFrame.minY > max(p.y, 0) { return nil }
        }
        guard let fragment = found, let paragraph = fragment.textElement?.elementRange,
              manager.offset(from: paragraph.location, to: paragraph.endLocation) >= longLine else { return nil }
        if fragment.state != .layoutAvailable { layout.ensureLayout(for: fragment.rangeInElement) }
        let y = p.y - fragment.layoutFragmentFrame.minY
        let lines = fragment.textLineFragments
        guard fragment.state == .layoutAvailable,
              let line = lines.last(where: { $0.typographicBounds.minY <= y }) ?? lines.first else { return nil }
        let frame = line.typographicBounds
        let index = characterIndex(atX: p.x - fragment.layoutFragmentFrame.minX - frame.minX, in: line)
        let text = tv.textStorage.string as NSString
        let start = manager.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
        guard index != NSNotFound, start != NSNotFound else { return nil }
        let inLine = min(max(index, line.characterRange.location), max(line.characterRange.location, NSMaxRange(line.characterRange) - 1))
        guard start + inLine < text.length else { return NSRange(location: text.length, length: 0) }
        return text.rangeOfComposedCharacterSequence(at: start + inLine)
    }

    /// The character at `x` in a line, found by halving: the line's own
    /// `characterIndex(for:)` goes through every caret position too. That
    /// one is still asked where the text doesn't simply run left to right.
    private static func characterIndex(atX x: CGFloat, in line: NSTextLineFragment) -> Int {
        let range = line.characterRange
        var low = range.location, high = max(low, NSMaxRange(range) - 1)
        func position(_ i: Int) -> CGFloat { line.locationForCharacter(at: i).x }
        if position(high) > position(low) {
            if x <= position(low) { return low }
            while high - low > 1 {
                let middle = (low + high) / 2
                if position(middle) <= x { low = middle } else { high = middle }
            }
            if x >= position(high) { return high }
            // Next to right-to-left text the two can be far apart.
            if position(high) - position(low) < line.typographicBounds.height * 8 { return low }
        }
        return line.characterIndex(for: CGPoint(x: x, y: line.typographicBounds.height / 2))
    }

    /// About where the caret is in a long line, without measuring all of the
    /// line as `caretRect(for:)` does; nil in a shorter one.
    static func longLineCaret(at position: UITextPosition, in tv: UITextView) -> CGRect? {
        guard tv.textStorage.length >= longLine,
              let layout = tv.textLayoutManager, let manager = layout.textContentManager else { return nil }
        let offset = tv.offset(from: tv.beginningOfDocument, to: position)
        guard let location = manager.location(layout.documentRange.location, offsetBy: offset),
              let fragment = layout.textLayoutFragment(for: location), fragment.state == .layoutAvailable,
              let paragraph = fragment.textElement?.elementRange,
              manager.offset(from: paragraph.location, to: paragraph.endLocation) >= longLine else { return nil }
        let index = manager.offset(from: fragment.rangeInElement.location, to: location)
        guard let line = fragment.textLineFragments.last(where: { $0.characterRange.location <= index }) else { return nil }
        let point = line.locationForCharacter(at: min(index, max(line.characterRange.location, NSMaxRange(line.characterRange) - 1)))
        let frame = line.typographicBounds, origin = fragment.layoutFragmentFrame.origin
        return CGRect(x: origin.x + frame.minX + point.x + tv.textContainerInset.left,
                      y: origin.y + frame.minY + tv.textContainerInset.top, width: 2, height: frame.height)
    }

    /// Colors the lines near the viewport that aren't colored yet and returns
    /// how many. `wait`: all of them now, however long the scan takes (tests).
    @discardableResult
    func colorViewport(wait: Bool = false) -> Int {
        guard let tv = textView else { return 0 }
        let storage = tv.textStorage
        if tv.markedTextRange != nil { scheduleLater(); return 0 }
        guard storage.editedMask.isEmpty else { scheduleViewport(); return 0 }
        guard let vr = Self.visibleRange(tv) else { return 0 }
        let index = lineIndex()
        guard index.length == storage.length else { scheduleViewport(); return 0 }
        let first = max(0, index.line(containing: vr.location) - Self.margin)
        let last = min(index.lineCount, index.line(containing: min(index.length, vr.location + vr.length)) + Self.margin + 1)
        var todo = IndexSet(integersIn: first..<max(first, last))
        todo.subtract(colored)
        guard !todo.isEmpty else { return 0 }
        let text = storage.string as NSString
        if !wait {
            // Far below what has been scanned, the lines above come first:
            // a little on each turn, so a jump in a large file doesn't freeze.
            let ready = engine.readyLines(todo, in: text, index: index, budget: Self.scanBudget)
            if ready != todo { scheduleViewport() }
            todo = ready
            guard !todo.isEmpty else { return 0 }
        }
        var count = 0
        storage.beginEditing()
        for r in todo.rangeView {
            let start = index.starts[r.lowerBound]
            let end = r.upperBound < index.lineCount ? index.starts[r.upperBound] : index.length
            if end > start { storage.addAttribute(.foregroundColor, value: foreground, range: NSRange(location: start, length: end - start)) }
            for t in engine.tokens(forLines: r, in: text, index: index) {
                guard let c = colors[t.kind], t.start + t.length <= storage.length else { continue }
                storage.addAttribute(.foregroundColor, value: c, range: NSRange(location: t.start, length: t.length))
            }
            count += r.count
        }
        storage.endEditing()
        colored.formUnion(todo)
        return count
    }

    private func scheduleLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.colorViewport() }
    }
}
