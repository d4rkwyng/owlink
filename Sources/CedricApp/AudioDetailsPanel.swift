import AppKit
import CedricCore

/// The details at the left of an audio file's player: its tags, codec and
/// sound format. Scrolls when the window is short.
@MainActor
final class AudioDetailsPanel: NSScrollView {
    static let width: CGFloat = 250
    /// The narrowest player tab with room for it beside the player.
    static let minimumTabWidth: CGFloat = 640

    private(set) var rows: [AudioDetails.Row] = []
    private let grid = NSGridView()
    private let edge = NSBox()

    private final class Flipped: NSView {
        override var isFlipped: Bool { true }
    }

    init() {
        super.init(frame: .zero)
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        drawsBackground = true
        identifier = NSUserInterfaceItemIdentifier("media.details")
        setAccessibilityLabel(String(localized: "Audio details"))
        let content = Flipped()
        content.translatesAutoresizingMaskIntoConstraints = false
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.rowAlignment = .firstBaseline
        content.addSubview(grid)
        documentView = content
        edge.boxType = .separator
        addSubview(edge)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: contentView.widthAnchor),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func tile() {
        super.tile()
        edge.frame = NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height)
    }

    func show(_ rows: [AudioDetails.Row], palette: EditorPalette) {
        self.rows = rows
        while grid.numberOfRows > 0 { grid.removeRow(at: 0) }
        for view in grid.subviews { view.removeFromSuperview() }
        for row in rows {
            let label = NSTextField(labelWithString: row.label)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.setContentHuggingPriority(.required, for: .horizontal)
            // A long title takes more lines; its whole text is in the tooltip.
            let value = NSTextField(wrappingLabelWithString: row.value)
            value.isSelectable = false
            value.maximumNumberOfLines = 4
            value.cell?.truncatesLastVisibleLine = true
            value.toolTip = row.value
            value.setAccessibilityLabel(String(localized: "\(row.label), \(row.value)"))
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            for field in [label, value] { field.font = .systemFont(ofSize: NSFont.systemFontSize) }
            grid.addRow(with: [label, value])
        }
        // As wide as the longest label, so the values have the rest.
        if grid.numberOfRows > 0 {
            grid.column(at: 0).width = (0..<grid.numberOfRows).compactMap { grid.cell(atColumnIndex: 0, rowIndex: $0).contentView?.intrinsicContentSize.width }.max()?.rounded(.up) ?? 0
        }
        apply(palette)
    }

    /// Where the values start (checks).
    var valuesMinX: CGFloat {
        guard grid.numberOfRows > 0, let value = grid.cell(atColumnIndex: 1, rowIndex: 0).contentView else { return 0 }
        return value.convert(value.bounds, to: self).minX
    }

    func apply(_ palette: EditorPalette) {
        backgroundColor = NSColor(hex: palette.background)
        for i in 0..<grid.numberOfRows {
            (grid.cell(atColumnIndex: 0, rowIndex: i).contentView as? NSTextField)?.textColor = NSColor(hex: palette.foreground).withAlphaComponent(0.7)
            (grid.cell(atColumnIndex: 1, rowIndex: i).contentView as? NSTextField)?.textColor = NSColor(hex: palette.foreground)
        }
    }
}

/// The player's place: all of it, or beside the details when there are some
/// and the tab is wide enough.
@MainActor
final class MediaBody: NSView {
    var playerView: NSView? { didSet { needsLayout = true } }
    let details = AudioDetailsPanel()
    /// Whether the file is a sound whose details are known.
    var hasDetails = false { didSet { needsLayout = true } }

    init() {
        super.init(frame: .zero)
        details.isHidden = true
        addSubview(details)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let shown = hasDetails && bounds.width >= AudioDetailsPanel.minimumTabWidth
        details.isHidden = !shown
        let left = shown ? AudioDetailsPanel.width : 0
        details.frame = NSRect(x: 0, y: 0, width: AudioDetailsPanel.width, height: bounds.height)
        playerView?.frame = NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height)
    }
}
