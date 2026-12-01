import UIKit
import CedricCore

extension EditorViewController {
    // MARK: Mark All

    var hasMarks: Bool { markNeedle != nil }

    /// The status line as shown (for tests and VoiceOver).
    var statusText: String { statusLabel.text ?? "" }

    /// Mark All: every occurrence of the selection, or of the word under
    /// the caret (Occurrences.needle: literal, whole word as highlighting
    /// does), until Clear Marks. Only the needle is kept; the visible text
    /// is searched again after edits. Nothing to mark: nothing happens.
    @objc func markAll() {
        let text = textView.textStorage.string as NSString
        let selection = textView.selectedRange
        guard selection.location != NSNotFound, NSMaxRange(selection) <= text.length,
              let needle = Occurrences.needle(selection: selection, in: text) else { return }
        let had = hasMarks
        markCountTimer?.invalidate()
        markCountTimer = nil
        markNeedle = needle
        markCount = Occurrences.count(needle, in: text)
        refreshEditorHighlights()
        updateStatus()
        if !had { UIMenuSystem.main.setNeedsRebuild() }
    }

    @objc func clearMarks() {
        guard hasMarks else { return }
        markCountTimer?.invalidate()
        markCountTimer = nil
        markNeedle = nil
        markCount = nil
        refreshEditorHighlights()
        updateStatus()
        UIMenuSystem.main.setNeedsRebuild()
    }

    /// After an edit: count the marks again a moment later (documents up
    /// to `markRecountLimit`; a bigger one loses its count, not its marks).
    func scheduleMarkRecount() {
        guard let needle = markNeedle else { return }
        markCountTimer?.invalidate()
        markCountTimer = nil
        guard textView.textStorage.length <= Self.markRecountLimit else {
            if markCount != nil {
                markCount = nil
                updateStatus()
            }
            return
        }
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.markNeedle == needle else { return }
                self.markCountTimer = nil
                self.markCount = Occurrences.count(needle, in: self.textView.textStorage.string as NSString)
                self.updateStatus()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        markCountTimer = timer
    }

    func markActions() -> [UIAction] {
        let mark = UIAction(title: String(localized: "Mark All"), image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.markAll()
        }
        mark.accessibilityIdentifier = "editor.markAll"
        let clear = UIAction(title: String(localized: "Clear Marks"), image: UIImage(systemName: "eraser")) { [weak self] _ in
            self?.clearMarks()
        }
        clear.accessibilityIdentifier = "editor.clearMarks"
        if !hasMarks { clear.attributes = .disabled }
        return [mark, clear]
    }

    /// Paints Mark All's marks, the matching bracket pair (always, as on
    /// the Mac) and, with "Highlight occurrences" on, the other occurrences
    /// of the word or selection in view. `includeOccurrences: false` keeps the occurrences
    /// as they were (a selection change: the debounced pass catches up).
    func refreshEditorHighlights(includeOccurrences: Bool = true) {
        guard textView.markedTextRange == nil,
              let layout = textView.textLayoutManager, let manager = layout.textContentManager,
              let visible = editorVisibleRange(),
              let viewport = layout.textViewportLayoutController.viewportRange else { clearEditorHighlights(); return }
        let text = textView.textStorage.string as NSString
        let selection = textView.selectedRange
        guard selection.location != NSNotFound, NSMaxRange(selection) <= text.length else { clearEditorHighlights(); return }
        let wantOccurrences = AppSettings.highlightOccurrences
        let contrast = UIAccessibility.isDarkerSystemColorsEnabled
        let key = HighlightKey(values: [selection.location, selection.length, visible.location, visible.length, generation, editCount,
                                        wantOccurrences ? 1 : 0],
                               mark: markNeedle)
        let sameLook = highlightPalette == palette.findMatch && highlightCaretColor == palette.caret && highlightContrast == contrast
        if includeOccurrences, sameLook, highlightKey == key { return }
        let bracketKey = [selection.location, selection.length, generation]
        if highlightBracketKey != bracketKey {
            highlightBracketKey = bracketKey
            highlightBrackets = []
            if selection.length == 0, let (first, second) = AutoEdit.matchingBracket(in: text, caret: selection.location) {
                highlightBrackets = [first, second]
            }
        }
        var occurrences = highlightOccurrenceRanges
        var marks = highlightMarkRanges
        if includeOccurrences {
            occurrences = []
            marks = []
            let start = max(0, visible.location - 2_000)
            let end = min(text.length, NSMaxRange(visible) + 2_000)
            let searched = NSRange(location: start, length: end - start)
            if let markNeedle {
                marks = Occurrences.find(markNeedle, in: text, range: searched)
                    .map { NSIntersectionRange($0, visible) }.filter { $0.length > 0 }
            }
            if wantOccurrences, let needle = Occurrences.needle(selection: selection, in: text) {
                let found = Occurrences.find(needle, in: text, range: searched)
                let source = selection.length == 0 ? Occurrences.word(at: selection.location, in: text) : selection
                if found.count >= 2 || source.map({ !found.contains($0) }) == true {
                    occurrences = found.filter { $0 != selection }.map { NSIntersectionRange($0, visible) }.filter { $0.length > 0 }
                }
            }
            highlightOccurrenceRanges = occurrences
            highlightMarkRanges = marks
            highlightKey = key
        }
        if !wantOccurrences { occurrences = [] }
        if markNeedle == nil { marks = [] }
        // An occurrence that is also a mark keeps the mark's (full) colour,
        // as the Mac's half-alpha layer over a mark does.
        if !marks.isEmpty { occurrences = occurrences.filter { !marks.contains($0) } }
        let brackets = highlightBrackets.map { NSIntersectionRange($0, visible) }.filter { $0.length > 0 }
        let wanted = marks.map { ($0, HighlightKind.mark) } + occurrences.map { ($0, HighlightKind.occurrence) }
            + brackets.map { ($0, HighlightKind.bracket) }
        let unchanged = highlightPainted.count == wanted.count
            && zip(highlightPainted, wanted).allSatisfy { $0.range == $1.0 && $0.kind == $1.1 }
        let previousKey = highlightKey
        let canDiffBrackets = !includeOccurrences && sameLook && previousKey.map {
            Array($0.values[2...]) == Array(key.values[2...]) && $0.mark == key.mark
        } == true
        func color(_ kind: HighlightKind) -> UIColor {
            switch kind {
            // The theme's find colour is opaque: marks are already at full
            // strength, with or without Increase Contrast.
            case .mark: UIColor(hex: palette.findMatch)
            case .occurrence: UIColor(hex: palette.findMatch).withAlphaComponent(contrast ? 0.85 : 0.55)
            case .bracket: UIColor(hex: palette.caret).withAlphaComponent(contrast ? 0.65 : 0.3)
            }
        }
        if !unchanged && canDiffBrackets {
            let oldBrackets = highlightPainted.filter(\.bracket)
            let removed = oldBrackets.filter { !brackets.contains($0.range) }
            let added = brackets.filter { range in !oldBrackets.contains { $0.range == range } }
            let start = manager.offset(from: layout.documentRange.location, to: viewport.location)
            func paint(_ range: NSRange, kind: HighlightKind) -> HighlightPaint? {
                guard let a = manager.location(viewport.location, offsetBy: range.location - start),
                      let b = manager.location(a, offsetBy: range.length),
                      let r = NSTextRange(location: a, end: b) else { return nil }
                layout.addRenderingAttribute(.backgroundColor, value: color(kind), for: r)
                return HighlightPaint(range: range, textRange: r, kind: kind)
            }
            for old in removed {
                layout.removeRenderingAttribute(.backgroundColor, for: old.textRange)
                // Put back what the bracket covered, marks under occurrences.
                for (range, kind) in wanted where kind != .bracket {
                    let overlap = NSIntersectionRange(old.range, range)
                    if overlap.length > 0 { _ = paint(overlap, kind: kind) }
                }
            }
            highlightPainted.removeAll { paint in paint.bracket && removed.contains { $0.range == paint.range } }
            for range in added {
                if let painted = paint(range, kind: .bracket) { highlightPainted.append(painted) }
            }
        } else if !unchanged || !sameLook {
            // A handful of ranges: take all the paint off and put it back,
            // marks, then occurrences, then brackets, so a bracket on top
            // of one stays visible.
            for paint in highlightPainted { layout.removeRenderingAttribute(.backgroundColor, for: paint.textRange) }
            highlightPainted = []
            let start = manager.offset(from: layout.documentRange.location, to: viewport.location)
            for (range, kind) in wanted {
                guard let a = manager.location(viewport.location, offsetBy: range.location - start),
                      let b = manager.location(a, offsetBy: range.length),
                      let r = NSTextRange(location: a, end: b) else { continue }
                layout.addRenderingAttribute(.backgroundColor, value: color(kind), for: r)
                highlightPainted.append(HighlightPaint(range: range, textRange: r, kind: kind))
            }
        }
        highlightPalette = palette.findMatch
        highlightCaretColor = palette.caret
        highlightContrast = contrast
    }

    func findError(_ message: String, announce: Bool = true) {
        toast(message)
        if announce { announceAccessibility(message) }
    }

    @discardableResult
    func applyFindReplacement(range: NSRange, replacement: String, name: String) -> Bool {
        applyFindReplacements([(range, replacement)], name: name)
    }

    /// Find's replacements (ascending, not overlapping) as one undo step.
    @discardableResult
    func applyFindReplacements(_ edits: [(range: NSRange, replacement: String)], name: String) -> Bool {
        guard textView.isEditable, editGate.isEditable, textView.markedTextRange == nil, let last = edits.last else { return false }
        // The caret goes after the last replacement, in the new text.
        let caret = last.range.location + (edits.dropLast().reduce(0) { $0 + ($1.replacement as NSString).length - $1.range.length }) + (last.replacement as NSString).length
        return applyTextEdits(edits, selection: NSRange(location: caret, length: 0), actionName: name)
    }
}
