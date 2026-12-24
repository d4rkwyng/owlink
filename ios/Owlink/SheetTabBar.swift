import UIKit

/// A workbook's sheet tabs, in a strip along the bottom that scrolls
/// sideways. Its cells are made as they scroll into view, so a workbook
/// with thousands of sheets costs no more than one with ten.
@MainActor
final class SheetTabBar: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let names: [String]
    private let onSelect: (Int) -> Void
    private let tabs: UICollectionView
    private var height: NSLayoutConstraint!

    /// The first sheet starts selected. `onSelect` is called for a tap.
    init(names: [String], onSelect: @escaping (Int) -> Void) {
        self.names = names
        self.onSelect = onSelect
        let size = NSCollectionLayoutSize(widthDimension: .estimated(90), heightDimension: .fractionalHeight(1))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 4
        section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.scrollDirection = .horizontal
        tabs = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section, configuration: configuration))
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        let line = UIView()
        line.backgroundColor = .separator
        tabs.backgroundColor = .clear
        tabs.showsHorizontalScrollIndicator = false
        tabs.alwaysBounceVertical = false
        tabs.dataSource = self
        tabs.delegate = self
        tabs.register(SheetTabCell.self, forCellWithReuseIdentifier: SheetTabCell.identifier)
        tabs.accessibilityIdentifier = "viewer.sheet.tabs"
        for v in [tabs, line] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        height = tabs.heightAnchor.constraint(equalToConstant: 44)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5),
            tabs.topAnchor.constraint(equalTo: topAnchor),
            tabs.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            tabs.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            height,
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _: UITraitCollection) in self.fitText() }
        fitText()
        select(0)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func select(_ index: Int) {
        guard tabs.indexPathsForSelectedItems?.first?.item != index else { return }
        tabs.selectItem(at: IndexPath(item: index, section: 0), animated: false, scrollPosition: .centeredHorizontally)
    }

    private func fitText() {
        height.constant = max(44, UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).lineHeight + 20)
        tabs.collectionViewLayout.invalidateLayout()
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { names.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: SheetTabCell.identifier, for: indexPath)
        (cell as? SheetTabCell)?.configure(names[indexPath.item], index: indexPath.item, count: names.count)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.scrollToItem(at: indexPath, at: .centeredHorizontally, animated: !UIAccessibility.isReduceMotionEnabled)
        onSelect(indexPath.item)
    }
}

private final class SheetTabCell: UICollectionViewCell {
    static let identifier = "sheet"
    private let label = UILabel()
    private let fill = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        fill.layer.cornerRadius = 8
        fill.layer.cornerCurve = .continuous
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        for v in [fill, label] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            fill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            fill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            fill.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            fill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
            contentView.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        isAccessibilityElement = true
        showSelection()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ name: String, index: Int, count: Int) {
        label.text = name
        accessibilityLabel = name
        accessibilityValue = String(localized: "Sheet \(index + 1) of \(count)")
        accessibilityIdentifier = "viewer.sheet.tab.\(index)"
    }

    override var isSelected: Bool { didSet { showSelection() } }

    private func showSelection() {
        fill.backgroundColor = isSelected ? .tintColor.withAlphaComponent(0.18) : .clear
        label.textColor = isSelected ? .label : .secondaryLabel
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}
