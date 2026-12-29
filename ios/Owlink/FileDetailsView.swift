import CedricCore
import UIKit

/// The details at the left of a sound, movie, image or 3D model on iPad:
/// codec, size, tags, camera and so on, as on the Mac.
final class FileDetailsView: UIScrollView {
    static let width: CGFloat = 290
    /// The narrowest viewer with room for it beside the file.
    static let minimumViewerWidth: CGFloat = 700

    let rows: [FileDetailRow]
    private let edge = UIView()
    private let stack: UIStackView

    init(rows: [FileDetailRow]) {
        self.rows = rows
        stack = UIStackView(arrangedSubviews: rows.map(Self.line))
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        alwaysBounceVertical = false
        accessibilityIdentifier = "viewer.fileDetails"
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

    /// The height that shows every row.
    func fittingHeight(width: CGFloat) -> CGFloat {
        stack.systemLayoutSizeFitting(CGSize(width: width - 40, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height + 40
    }

    /// The label over its value: long titles and large text sizes both fit.
    private static func line(_ row: FileDetailRow) -> UIView {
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
