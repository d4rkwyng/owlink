import XCTest
import UIKit
import CedricCore

@MainActor
final class InvisiblesTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var oldSetting: Any?
    private var oldWrap: Any?
    private var oldPasteboard: [[String: Any]] = []

    override func setUp() async throws {
        oldSetting = AppSettings.defaults.object(forKey: AppSettings.Key.showInvisibles)
        oldWrap = AppSettings.defaults.object(forKey: AppSettings.Key.wrap)
        oldPasteboard = UIPasteboard.general.items
        AppSettings.showInvisibles = false
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        UIPasteboard.general.items = oldPasteboard
        if let oldSetting { AppSettings.defaults.set(oldSetting, forKey: AppSettings.Key.showInvisibles) }
        else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.showInvisibles) }
        if let oldWrap { AppSettings.defaults.set(oldWrap, forKey: AppSettings.Key.wrap) }
        else { AppSettings.defaults.removeObject(forKey: AppSettings.Key.wrap) }
        AppSettings.post()
    }

    private func editor(_ text: String) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.text = text
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        editor.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        windows.append(window)
        return editor
    }

    private func drainRefresh() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @discardableResult
    private func draw(_ editor: EditorViewController) async -> UIImage {
        editor.textView.layoutIfNeeded()
        editor.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        editor.invisiblesOverlay.refresh()
        await drainRefresh()
        let overlay = editor.invisiblesOverlay
        return UIGraphicsImageRenderer(size: overlay.bounds.size).image { _ in
            overlay.draw(overlay.bounds)
        }
    }

    func testSettingAndMenuStates() async throws {
        XCTAssertEqual(AppSettings.Key.showInvisibles, "showInvisibles")
        AppSettings.defaults.removeObject(forKey: AppSettings.Key.showInvisibles)
        XCTAssertFalse(AppSettings.showInvisibles)
        let editor = editor("a b")
        func action() throws -> UIAction {
            // The View › submenu (0.5.2 (18): at the top without a preview,
            // else in More ›; it was the first group itself).
            let view = try XCTUnwrap(allSubmenus(editor.moreMenuItems()).first { $0.title == "View" })
            return try XCTUnwrap(view.children.compactMap { $0 as? UIAction }.first { $0.accessibilityIdentifier == "editor.menu.showInvisibles" })
        }
        let command = UICommand(title: "Show Invisibles", action: #selector(EditorViewController.toggleInvisibles))
        XCTAssertEqual(try action().state, .off)
        XCTAssertEqual(try action().title, "Show Invisibles")
        editor.validate(command)
        XCTAssertEqual(command.state, .off)
        editor.toggleInvisibles()
        XCTAssertTrue(AppSettings.defaults.bool(forKey: "showInvisibles"))
        XCTAssertEqual(try action().state, .on)
        XCTAssertEqual(try action().title, "Hide Invisibles")
        editor.validate(command)
        XCTAssertEqual(command.state, .on)
        XCTAssertFalse(editor.invisiblesOverlay.isHidden)
        await drainRefresh()
        XCTAssertGreaterThan(editor.invisiblesOverlay.displayRequests, 0)
        editor.invisiblesOverlay.layer.displayIfNeeded()
        XCTAssertEqual(editor.invisiblesOverlay.lastGlyphCount, 1)
        editor.toggleInvisibles()
        XCTAssertTrue(editor.invisiblesOverlay.isHidden)
    }

    func testDrawingPreservesTextSelectionUndoAndCopy() async throws {
        let original = "one \ttwo\nthree"
        let editor = editor(original)
        let tv = editor.textView
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: (original as NSString).length, length: 0)
        tv.insertText("!")
        let selection = tv.selectedRange
        let undo = try XCTUnwrap(tv.undoManager)
        XCTAssertTrue(undo.canUndo)
        AppSettings.showInvisibles = true
        let storage = NSAttributedString(attributedString: tv.textStorage)
        let image = await draw(editor)
        XCTAssertEqual(editor.invisiblesOverlay.lastGlyphCount, 3)
        XCTAssertEqual(tv.textStorage, storage)
        let blank = UIGraphicsImageRenderer(size: image.size).image { _ in }
        XCTAssertNotEqual(image.pngData(), blank.pngData())
        XCTAssertEqual(tv.text, original + "!")
        XCTAssertEqual(tv.selectedRange, selection)
        XCTAssertTrue(undo.canUndo)
        tv.selectedRange = NSRange(location: 0, length: tv.textStorage.length)
        let count = UIPasteboard.general.changeCount
        tv.copy(nil)
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, count)
        XCTAssertEqual(tv.text(in: try XCTUnwrap(tv.selectedTextRange)), original + "!")
        undo.undo()
        XCTAssertEqual(tv.text, original)
    }

    func testOnlyVisibleLinesAreDrawnAsViewportMoves() async throws {
        let text = (0..<500).map { "line \($0)\t value" }.joined(separator: "\n")
        let editor = editor(text)
        AppSettings.showInvisibles = true
        editor.invisiblesOverlay.tracksDrawnRange = true
        await draw(editor)
        let first = try XCTUnwrap(editor.invisiblesOverlay.lastDrawnRange)
        XCTAssertGreaterThan(editor.invisiblesOverlay.lastGlyphCount, 0)
        XCTAssertLessThan(NSMaxRange(first), (text as NSString).length)
        editor.textView.setContentOffset(CGPoint(x: 0, y: 3000), animated: false)
        await draw(editor)
        let second = try XCTUnwrap(editor.invisiblesOverlay.lastDrawnRange)
        XCTAssertGreaterThan(second.location, first.location)
        XCTAssertGreaterThan(editor.invisiblesOverlay.lastGlyphCount, 0)
        XCTAssertEqual(editor.textView.text, text)
    }

    func testLargeDocumentKeepsInvisiblesOnLikeMac() async throws {
        let text = "a " + String(repeating: "x", count: LargeDocument.lineThreshold + 1)
        let editor = editor(text)
        XCTAssertEqual(editor.writingLargeReason, .longLine)
        AppSettings.showInvisibles = true
        await draw(editor)
        XCTAssertFalse(editor.invisiblesOverlay.isHidden)
        XCTAssertGreaterThan(editor.invisiblesOverlay.lastGlyphCount, 0)
        XCTAssertEqual(editor.textView.text, text)
    }

    func testEmptyAndCRLFCounts() async {
        let empty = editor("")
        AppSettings.showInvisibles = true
        await draw(empty)
        XCTAssertEqual(empty.invisiblesOverlay.lastGlyphCount, 0)
        let lines = editor("a \tb\r\nc d\n")
        await draw(lines)
        XCTAssertEqual(lines.invisiblesOverlay.lastGlyphCount, 5)
    }

    func testSpaceAlignsWithCaretIncludingPadding() async throws {
        let editor = editor("a b")
        editor.textView.textContainer.lineFragmentPadding = 17
        editor.invisiblesOverlay.tracksGlyphPoints = true
        AppSettings.showInvisibles = true
        await draw(editor)
        let position = try XCTUnwrap(editor.textView.position(from: editor.textView.beginningOfDocument, offset: 1))
        let caret = editor.textView.caretRect(for: position)
        let point = try XCTUnwrap(editor.invisiblesOverlay.lastGlyphPoints.first)
        XCTAssertEqual(point.x + editor.textView.bounds.minX, caret.midX, accuracy: 1)
    }

    func testRefreshCoalescesAndCachesGlyphs() async {
        let editor = editor("a b")
        let overlay = editor.invisiblesOverlay
        AppSettings.showInvisibles = true
        await draw(editor)
        let requests = overlay.displayRequests
        let builds = overlay.glyphCacheBuilds
        for _ in 0..<10 { overlay.refresh() }
        await drainRefresh()
        XCTAssertEqual(overlay.displayRequests, requests)
        XCTAssertEqual(overlay.glyphCacheBuilds, builds)
        editor.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 1), with: "x")
        for _ in 0..<10 { overlay.refresh() }
        await drainRefresh()
        XCTAssertEqual(overlay.displayRequests, requests + 1)
        XCTAssertEqual(overlay.glyphCacheBuilds, builds)
        overlay.color = .red
        overlay.refresh()
        await drainRefresh()
        XCTAssertEqual(overlay.glyphCacheBuilds, builds + 1)
        editor.textView.font = UIFont.monospacedSystemFont(ofSize: 24, weight: .regular)
        overlay.refresh()
        await drainRefresh()
        XCTAssertEqual(overlay.glyphCacheBuilds, builds + 2)
    }

    func testLongUnwrappedLineAtHorizontalOffsetIsBounded() async throws {
        AppSettings.wrap = false
        let text = String(repeating: "x", count: 10_000) + " " + String(repeating: "x", count: 9_000)
        let editor = editor(text)
        let overlay = editor.invisiblesOverlay
        overlay.tracksDrawnRange = true
        AppSettings.showInvisibles = true
        let width = ("x" as NSString).size(withAttributes: [.font: try XCTUnwrap(editor.textView.font)]).width
        editor.textView.setContentOffset(CGPoint(x: width * 9_990, y: 0), animated: false)
        await draw(editor)
        let range = try XCTUnwrap(overlay.lastDrawnRange)
        XCTAssertLessThanOrEqual(overlay.lastProcessedUnitCount, InvisibleWindow.limit)
        XCTAssertGreaterThan(range.location, 0)
        XCTAssertEqual(overlay.lastGlyphCount, 1)
    }

    /// Every layout for the width measures the whole of a long line again:
    /// opening forced about seven, and each key one more. (UIKit still
    /// measures the line itself when the text ends in it.)
    func testTypingInALongUnwrappedLineDoesNotMeasureItAgain() async throws {
        AppSettings.showInvisibles = false
        AppSettings.wrap = false
        let editor = editor(String(repeating: "{\"key\":\"value\", ", count: 1_200))
        XCTAssertLessThanOrEqual(editor.unwrappedLayoutPasses, 3, "opening")
        editor.view.layoutIfNeeded()
        let line = editor.textView.contentSize.width

        let opened = editor.unwrappedLayoutPasses
        editor.textView.selectedRange = NSRange(location: 100, length: 0)
        for key in ["a", "b", "c", "d"] {
            editor.textView.insertText(key)
            editor.view.layoutIfNeeded()
            await drainRefresh()
        }
        for _ in 0..<4 {
            editor.textView.deleteBackward()
            editor.view.layoutIfNeeded()
            await drainRefresh()
        }
        XCTAssertLessThanOrEqual(editor.unwrappedLayoutPasses, opened + 1, "typing: at most one new step of the width")

        // A setting that changes no width doesn't either.
        let typed = editor.unwrappedLayoutPasses
        AppSettings.post()
        editor.view.layoutIfNeeded()
        XCTAssertEqual(editor.unwrappedLayoutPasses, typed, "a settings change")

        // The line still fits on one row and can be scrolled to its end.
        let layout = try XCTUnwrap(editor.textView.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        var rows = 0
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: []) { fragment in
            rows += fragment.textLineFragments.count
            return true
        }
        XCTAssertEqual(rows, 1)
        XCTAssertGreaterThanOrEqual(editor.textView.contentSize.width, layout.usageBoundsForTextContainer.maxX)
        XCTAssertGreaterThanOrEqual(line, layout.usageBoundsForTextContainer.maxX)
    }

    /// Over 20,000 characters every key measured the whole line again, for
    /// seconds: such a line wraps, whatever the setting, and says so.
    func testAVeryLongLineWrapsEvenWithWrapOff() async throws {
        AppSettings.showInvisibles = false
        AppSettings.wrap = false
        let long = String(repeating: "{\"key\":\"value\", ", count: 2_000)
        func toasts(_ e: EditorViewController) -> Int { e.view.subviews.filter { $0.accessibilityIdentifier == "editor.toast" }.count }
        func wrapped(_ e: EditorViewController) -> Bool {
            e.view.layoutIfNeeded()
            return e.textView.textContainer.widthTracksTextView && e.textView.contentSize.width <= e.textView.bounds.width + 1
        }
        let opened = editor(long)
        XCTAssertTrue(wrapped(opened))
        XCTAssertEqual(opened.unwrappedLayoutPasses, 0, "never laid out unwrapped")
        await drainRefresh()
        XCTAssertEqual(toasts(opened), 1)
        XCTAssertFalse(AppSettings.wrap, "the setting stays the user's")
        XCTAssertEqual(opened.textView.text, long)

        // Pasted into a short file; a new short text goes back to the setting.
        let pasted = editor("one\ntwo\n")
        XCTAssertFalse(wrapped(pasted))
        XCTAssertEqual(toasts(pasted), 0)
        pasted.textView.selectedRange = NSRange(location: 4, length: 0)
        pasted.textView.insertText(long)
        await drainRefresh()
        XCTAssertTrue(wrapped(pasted))
        XCTAssertEqual(toasts(pasted), 1)
        XCTAssertEqual(pasted.textView.text, "one\n" + long + "two\n")
        pasted.replaceAllText(with: "short " + String(repeating: "word ", count: 200))
        await drainRefresh()
        XCTAssertFalse(pasted.longLineWraps)
        XCTAssertFalse(wrapped(pasted))

        // Turning Wrap Lines off here says why nothing changes.
        AppSettings.wrap = true
        let toggled = editor(long)
        await drainRefresh()
        XCTAssertEqual(toasts(toggled), 0)
        toggled.toggleWrap()
        await drainRefresh()
        XCTAssertTrue(wrapped(toggled))
        XCTAssertEqual(toasts(toggled), 1)
    }

    /// A long line is asked for its visible characters directly; the answer
    /// is what `closestPosition(to:)` gives, to within the characters cut
    /// off at the edges. (Below the text that gives the document's end.)
    func testVisibleRangeOfALongLineMatchesTheCaretPositions() async throws {
        AppSettings.showInvisibles = false
        func slow(_ tv: UITextView) throws -> NSRange {
            let r = tv.bounds
            let bottom = try XCTUnwrap(tv.textLayoutManager).usageBoundsForTextContainer.maxY + tv.textContainerInset.top
            let a = try XCTUnwrap(tv.closestPosition(to: CGPoint(x: r.minX, y: r.minY)))
            let b = try XCTUnwrap(tv.closestPosition(to: CGPoint(x: r.maxX, y: min(r.maxY, bottom - 4))))
            let s = tv.offset(from: tv.beginningOfDocument, to: a)
            return NSRange(location: s, length: tv.offset(from: tv.beginningOfDocument, to: b) - s)
        }
        let line = String(repeating: "wide \u{1F469}\u{200D}\u{1F680} caf\u{E9} \"key\": 12, ", count: 400)
        let mixed = String(repeating: "word \u{5E9}\u{5DC}\u{5D5}\u{5DD} \u{5E2}\u{5D5}\u{5DC}\u{5DD} 12\t", count: 700)
        let hebrew = String(repeating: "\u{5E9}\u{5DC}\u{5D5}\u{5DD} \u{5E2}\u{5D5}\u{5DC}\u{5DD} ", count: 900)
        for (wrap, text) in [(false, line), (true, line), (false, "one\n" + line + "\ntwo\nthree"), (true, "one\n" + line + "\ntwo\nthree"),
                             (false, mixed), (true, mixed), (true, hebrew)] {
            AppSettings.wrap = wrap
            let editor = editor(text)
            let tv = editor.textView
            for offset in [CGPoint(x: 0, y: 0), wrap ? CGPoint(x: 0, y: 900) : CGPoint(x: 7_500, y: 0)] {
                tv.setContentOffset(offset, animated: false)
                tv.layoutIfNeeded()
                tv.textLayoutManager?.textViewportLayoutController.layoutViewport()
                let fast = try XCTUnwrap(SyntaxColorizer.visibleRange(tv))
                let caret = try slow(tv)
                // Next to right-to-left words the nearest caret can be a
                // word away.
                let slack = text == mixed ? 12 : 6
                XCTAssertLessThanOrEqual(abs(fast.location - caret.location), slack, "start, wrap \(wrap), \(offset), \(fast) \(caret)")
                XCTAssertLessThanOrEqual(abs(NSMaxRange(fast) - NSMaxRange(caret)), slack, "end, wrap \(wrap), \(offset), \(fast) \(caret)")
                XCTAssertGreaterThan(fast.length, 0)
                if caret.location > 0, let middle = tv.position(from: tv.beginningOfDocument, offset: caret.location + 20) {
                    let exact = tv.caretRect(for: middle)
                    if let quick = SyntaxColorizer.longLineCaret(at: middle, in: tv) {
                        XCTAssertEqual(quick.minX, exact.minX, accuracy: 4, "caret, wrap \(wrap)")
                        XCTAssertEqual(quick.midY, exact.midY, accuracy: 4, "caret, wrap \(wrap)")
                    } else if text == line { XCTFail("no quick caret in a long line") }
                }
            }
        }
    }
}
