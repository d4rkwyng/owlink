import CedricCore
import UIKit

/// The details at the left of an audio file on iPad: its tags, codec and
/// sound format, as on the Mac.
final class AudioDetailsView: UIScrollView {
    static let width: CGFloat = 290
    /// The narrowest viewer with room for it beside Quick Look.
    static let minimumViewerWidth: CGFloat = 700

    let rows: [AudioDetails.Row]
    private let edge = UIView()

    init(rows: [AudioDetails.Row]) {
        self.rows = rows
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        alwaysBounceVertical = false
        accessibilityIdentifier = "viewer.audioDetails"
        let stack = UIStackView(arrangedSubviews: rows.map(Self.line))
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        edge.backgroundColor = .separator
        addSubview(edge)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: frameLayoutGuide.trailingAnchor, constant: -20),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        edge.frame = CGRect(x: bounds.maxX - 0.5, y: bounds.minY, width: 0.5, height: bounds.height)
    }

    /// The label over its value: long titles and large text sizes both fit.
    private static func line(_ row: AudioDetails.Row) -> UIView {
        let label = UILabel(), value = UILabel()
        label.text = row.label
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        value.text = row.value
        value.font = .preferredFont(forTextStyle: .body)
        for l in [label, value] {
            l.numberOfLines = 0
            l.adjustsFontForContentSizeCategory = true
        }
        let pair = UIStackView(arrangedSubviews: [label, value])
        pair.axis = .vertical
        pair.spacing = 2
        pair.isAccessibilityElement = true
        pair.accessibilityLabel = row.label
        pair.accessibilityValue = row.value
        return pair
    }
}
