import XCTest
import UIKit
import CedricCore

/// astra-211: Go to Line far down a large source file scanned every line
/// above it on the main thread before the screen was drawn.
@MainActor
final class FarJumpColoringTests: XCTestCase {
    func testAFarJumpDoesNotScanTheWholeFileAtOnce() async throws {
        let line = "let value = compute(\"name\", 42) // note\n"
        let text = "/* open\n" + String(repeating: line, count: 60_000) + "end */\n" + String(repeating: line, count: 300)
        let view = UITextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.text = text
        let index = LineIndex(text as NSString)
        let colorizer = SyntaxColorizer(textView: view, language: .swift)
        colorizer.lineIndex = { index }
        let window = UIWindow(frame: view.frame)
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        view.layoutIfNeeded()
        // The height is an estimate this far down: go on until the end is near.
        for _ in 0..<20 {
            view.setContentOffset(CGPoint(x: 0, y: max(0, view.contentSize.height - view.bounds.height)), animated: false)
            view.layoutIfNeeded()
        }
        let shown = try XCTUnwrap(SyntaxColorizer.visibleRange(view))
        let first = index.line(containing: shown.location)
        XCTAssertGreaterThan(first, 40_000, "scrolled far down")

        XCTAssertEqual(colorizer.colorViewport(), 0, "nothing to color yet")
        XCTAssertLessThan(colorizer.engine.scannedLineCount, 30_000)
        // It gets there on later turns by itself.
        let end = Date().addingTimeInterval(60)
        while colorizer.engine.validStateCount <= first, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(colorizer.colorViewport(), 0, "colored already")
        XCTAssertGreaterThan(colorizer.engine.validStateCount, first)
    }
}
