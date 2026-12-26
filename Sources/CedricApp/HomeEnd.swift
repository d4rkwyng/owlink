import AppKit

// Home and End (astra-908). AppKit scrolls there in steps, and TextKit 2 corrects its height estimates on the way. In a
// long file that could leave the view partway: `keepAnchor` answered the new height by scrolling back to the last top
// line, which ended the scroll. So `keepAnchor` waits while Home or End is under way, and once the view has come to rest
// short of the text's start or end, it goes the rest of the way. Anything else the user does ends it.

extension EditorTextView {
    enum DocumentEnd { case top, bottom }
}

extension EditorWindowController {
    /// The user pressed Home or End.
    func headTo(_ end: EditorTextView.DocumentEnd, in pane: EditorPane) {
        pane.headingTo = end
        waitForRest(pane)
    }

    /// A key, typing, a click, a wheel or another jump: the view stays where that puts it.
    func stopHeading(_ pane: EditorPane) {
        guard pane.headingTo != nil else { return }
        pane.headingTo = nil
        pane.headingRest?.cancel()
        pane.headingRest = nil
    }

    /// Starts again at each step of the scroll.
    func waitForRest(_ pane: EditorPane) {
        guard pane.headingTo != nil else { return }
        pane.headingRest?.cancel()
        let rest = DispatchWorkItem { [weak self, weak pane] in
            guard let self, let pane, let end = pane.headingTo else { return }
            self.arrive(at: end, in: pane)
            self.stopHeading(pane)
        }
        pane.headingRest = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: rest)
    }

    private func arrive(at end: EditorTextView.DocumentEnd, in pane: EditorPane) {
        let tv = pane.textView, clip = pane.scrollView.contentView
        // A few passes, as in `reveal`: laying out the new place can change the height again.
        for _ in 0..<10 {
            let there = end == .top ? clip.bounds.minY < 1 : clip.bounds.maxY > tv.frame.height - 1
            if there { break }
            let before = clip.bounds.minY
            tv.scroll(NSPoint(x: clip.bounds.minX, y: end == .top ? 0 : tv.frame.height - clip.bounds.height))
            tv.textLayoutManager?.textViewportLayoutController.layoutViewport()
            if clip.bounds.minY == before { break }
        }
        pane.anchorLine = topLine(in: pane)
    }
}
