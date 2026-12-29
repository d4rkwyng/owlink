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

    /// The explanation was cut to three narrow lines beside the buttons, with room to spare.
    func testTheWholeExplanationShowsWhereThereIsRoom() throws {
        let bar = OwlHintBar()
        bar.title.text = "Compare with None using “is”. Fix it?"
        let text = "“== None” calls the object’s own __eq__, which can say anything; “is None” asks whether it is None, "
            + "and that is what the style guide recommends for every comparison with None."
        bar.detail.text = text
        bar.fix.isHidden = false
        bar.nextButton.isHidden = true
        func lay(_ maxHeight: CGFloat) -> (shown: CGFloat, needed: CGFloat) {
            bar.frame = CGRect(origin: .zero, size: bar.fit(width: 360, maxHeight: maxHeight))
            bar.layoutIfNeeded()
            let needed = (text as NSString).boundingRect(with: CGSize(width: bar.detail.bounds.width, height: .greatestFiniteMagnitude),
                                                         options: .usesLineFragmentOrigin, attributes: [.font: bar.detail.font!], context: nil).height
            return (bar.detail.bounds.height, needed)
        }
        let roomy = lay(400)
        XCTAssertGreaterThanOrEqual(roomy.shown + 1, roomy.needed, "nothing is cut")
        XCTAssertGreaterThan(bar.detail.bounds.width, 230, "the text has the width the button leaves")
        let tight = lay(60)
        XCTAssertLessThan(tight.shown, tight.needed, "a small window still cuts it")
        XCTAssertGreaterThanOrEqual(tight.shown, bar.detail.font.lineHeight * 3 - 1, "to three lines, as before")
        XCTAssertGreaterThanOrEqual(lay(400).shown, roomy.shown, "and it comes back with the room")
    }

    private func label(_ id: String, in view: UIView) -> UILabel? {
        if let l = view as? UILabel, l.accessibilityIdentifier == id { return l }
        return view.subviews.lazy.compactMap { self.label(id, in: $0) }.first
    }
}
