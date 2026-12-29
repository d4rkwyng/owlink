import UIKit
import CedricCore

extension EditorViewController {
    func writingModeMenu() -> UIMenu {
        let typewriter = UIAction(title: String(localized: "Typewriter Scrolling"), state: writing.typewriter ? .on : .off) { [weak self] _ in
            self?.toggleTypewriter()
        }
        let focus = UIAction(title: String(localized: "Focus"), state: writing.focus ? .on : .off) { [weak self] _ in
            self?.toggleWritingFocus()
        }
        let paragraph = UIAction(title: String(localized: "Focus on Paragraph"), state: AppSettings.focusUnit == .paragraph ? .on : .off) { _ in
            AppSettings.focusUnit = .paragraph
        }
        let sentence = UIAction(title: String(localized: "Focus on Sentence"), state: AppSettings.focusUnit == .sentence ? .on : .off) { _ in
            AppSettings.focusUnit = .sentence
        }
        return UIMenu(title: String(localized: "Writing Mode"), children: [typewriter, focus,
            UIMenu(options: .displayInline, children: [paragraph, sentence])])
    }

    @objc func toggleTypewriter() {
        writing.typewriter.toggle()
        updateWritingInset()
        scheduleWritingUpdate()
        if writing.typewriter, let reason = writingLargeReason { showWritingPaused(reason) }
    }

    @objc func toggleWritingFocus() {
        writing.focus.toggle()
        if !writing.focus { clearFocusRendering() }
        scheduleWritingUpdate()
        if writing.focus, let reason = writingLargeReason { showWritingPaused(reason) }
    }

    @objc func focusParagraph() { AppSettings.focusUnit = .paragraph }
    @objc func focusSentence() { AppSettings.focusUnit = .sentence }

    func updateWritingInset() {
        let active = writing.typewriter && writingLargeReason == nil
        if writingBaseInset == nil {
            guard active else { return }
            writingBaseInset = textView.contentInset
        }
        guard let original = writingBaseInset else { return }
        let base = max(0, textView.adjustedContentInset.bottom - writingInset)
        let height = max(0, textView.bounds.height - textView.adjustedContentInset.top - base)
        let line = textView.font?.lineHeight ?? 20
        let extra = active ? CGFloat(Typewriter.bottomInset(visibleHeight: Double(height), lineHeight: Double(line))) : 0
        guard abs(extra - writingInset) > 0.5 else { return }
        var inset = original
        inset.bottom += extra
        writingInset = extra
        textView.contentInset = inset
        if extra == 0 { writingBaseInset = nil }
    }

    func showWritingPaused(_ reason: LargeDocument.Reason) {
        switch reason {
        case .longLine: toast(String(localized: "Very long lines: coloring, spell check, the owl and Writing Mode are paused for speed."))
        case .size: toast(String(localized: "Large file: coloring, spell check, the owl and Writing Mode are paused for speed."))
        }
    }

    /// Re-checks the large-document pause after the whole text was replaced
    /// (the Mac leaves large mode only then, not while typing a long line shorter).
    func reevaluateWritingLarge() {
        updateLongLineWrap()
        let reason = LargeDocument.reason(for: lineIndex)
        guard reason != writingLargeReason else { return }
        writingLargeReason = reason
        clearFocusRendering()
        updateWritingInset()
        applyProseChecking()
        if reason != nil { foldingContextChanged() }
        // The text's own schedule came while the old reason still paused the owl.
        if reason == nil { scheduleWritingUpdate(); scheduleOwl() }
        else if !writing.isOff { showWritingPaused(reason!) }
    }

    /// Takes the dimming off the range painted last, and `current` if given
    /// (clamped to the text, so an edit that moved things cannot leave paint behind).
    func clearFocusRendering(also current: NSRange? = nil) {
        defer { focusPaintedRange = nil; focusCache = nil; focusPalette = nil }
        guard let layout = textView.textLayoutManager, let manager = layout.textContentManager else { return }
        let length = textView.textStorage.length
        var spans = [focusPaintedRange, current].compactMap { $0 }
            .map { NSIntersectionRange($0, NSRange(location: 0, length: length)) }.filter { $0.length > 0 }
            .sorted { $0.location < $1.location }
        if spans.count == 2, NSMaxRange(spans[0]) >= spans[1].location {
            spans = [NSUnionRange(spans[0], spans[1])]
        }
        let origin = layout.documentRange.location
        for span in spans {
            if let a = manager.location(origin, offsetBy: span.location),
               let b = manager.location(a, offsetBy: span.length),
               let range = NSTextRange(location: a, end: b) {
                layout.removeRenderingAttribute(.foregroundColor, for: range)
            } else {
                layout.removeRenderingAttribute(.foregroundColor, for: layout.documentRange)
                break
            }
        }
    }

    func scheduleWritingUpdate(center: Bool = true) {
        guard !writing.isOff, writingLargeReason == nil else { return }
        writingCenterPending = writingCenterPending || center
        guard !writingUpdatePending else { return }
        writingUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.writingUpdatePending = false
            let center = self.writingCenterPending
            self.writingCenterPending = false
            self.updateWriting(center: center)
        }
    }

    func updateWriting(center: Bool = true) {
        guard writingLargeReason == nil, textView.markedTextRange == nil else { return }
        if writing.typewriter && center {
            updateWritingInset()
            if !textView.isTracking, !textView.isDragging, let position = textView.selectedTextRange?.end {
                // Lay out up to the caret only when it is near the viewport:
                // a far-away caret would otherwise lay out everything between.
                if let layout = textView.textLayoutManager, let manager = layout.textContentManager,
                   let viewport = layout.textViewportLayoutController.viewportRange {
                    let start = manager.offset(from: layout.documentRange.location, to: viewport.location)
                    let viewportLength = manager.offset(from: viewport.location, to: viewport.endLocation)
                    let relative = NSMaxRange(textView.selectedRange) - start
                    if relative >= -3_000, relative <= viewportLength + 3_000,
                       let location = manager.location(viewport.location, offsetBy: relative) {
                        layout.ensureLayout(for: NSTextRange(location: location))
                    }
                    layout.textViewportLayoutController.layoutViewport()
                }
                let rect = textView.caretRect(for: position)
                let top = textView.adjustedContentInset.top
                let baseBottom = max(0, textView.adjustedContentInset.bottom - writingInset)
                let height = max(0, textView.bounds.height - top - baseBottom)
                if let target = Typewriter.scrollTarget(caretMidY: Double(rect.midY + top), visibleHeight: Double(height),
                    currentY: Double(textView.contentOffset.y + top), documentHeight: Double(textView.contentSize.height + top),
                    bottomInset: Double(writingInset)) {
                    let minY = -top
                    let maxY = max(minY, textView.contentSize.height + textView.adjustedContentInset.bottom - textView.bounds.height)
                    textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: min(maxY, max(minY, CGFloat(target) - top))), animated: false)
                }
            }
        }
        guard writing.focus, let layout = textView.textLayoutManager,
              let manager = layout.textContentManager,
              let visible = editorVisibleRange() else { return }
        let text = textView.textStorage.string as NSString
        let focus = FocusRange.range(AppSettings.focusUnit, in: text, caret: textView.selectedRange.location)
        let contrast = UIAccessibility.isDarkerSystemColorsEnabled
        let key = [focus.location, focus.length, visible.location, visible.length, text.length, editCount, contrast ? 1 : 0]
        if focusCache == key, focusPalette == palette.foreground { return }
        guard let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let viewportStart = manager.offset(from: layout.documentRange.location, to: viewport.location)
        guard let start = manager.location(viewport.location, offsetBy: visible.location - viewportStart) else { return }
        clearFocusRendering(also: visible)
        // Increase Contrast dims less, so the unfocused text stays readable.
        let color = UIColor(hex: palette.foreground).withAlphaComponent(contrast ? 0.6 : 0.4)
        for range in FocusRange.dimmed(visible: visible, focus: focus) {
            guard let a = manager.location(start, offsetBy: range.location - visible.location),
                  let b = manager.location(a, offsetBy: range.length),
                  let textRange = NSTextRange(location: a, end: b) else { continue }
            layout.addRenderingAttribute(.foregroundColor, value: color, for: textRange)
        }
        focusPaintedRange = visible
        focusCache = key
        focusPalette = palette.foreground
    }
}
