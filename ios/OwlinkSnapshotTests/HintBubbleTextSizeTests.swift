import CedricAI
import UIKit
import XCTest

/// astra-328: an open hint kept its text size when the device's changed.
@MainActor
final class HintBubbleTextSizeTests: XCTestCase {
    func testAnOpenHintFollowsTheTextSize() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let host = UIViewController()
        window.rootViewController = host
        window.traitOverrides.preferredContentSizeCategory = .large
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let bar = OwlHintBar()
        host.view.addSubview(bar)
        window.layoutIfNeeded()
        let title = try XCTUnwrap(label("owl.hint.title", in: bar))
        title.text = "Trailing spaces on 3 lines"
        let before = title.font.pointSize, height = bar.fit(width: 300).height
        window.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
        window.layoutIfNeeded()
        host.view.updateTraitsIfNeeded()
        bar.updateTraitsIfNeeded()
        XCTAssertGreaterThan(title.font.pointSize, before)
        XCTAssertGreaterThan(bar.fit(width: 300).height, height, "the bubble grows with its text")
    }

    private func label(_ id: String, in view: UIView) -> UILabel? {
        if let l = view as? UILabel, l.accessibilityIdentifier == id { return l }
        return view.subviews.lazy.compactMap { self.label(id, in: $0) }.first
    }
}
