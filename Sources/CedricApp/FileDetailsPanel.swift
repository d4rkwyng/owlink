import AppKit
import CedricCore

/// The details at the left of a sound, movie, image or 3D model: codec, size,
/// tags, camera and so on. Scrolls when the window is short.
@MainActor
final class FileDetailsPanel: NSScrollView {
    static let width: CGFloat = 250
    private(set) var rows: [FileDetailRow] = []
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
        identifier = NSUserInterfaceItemIdentifier("viewer.details")
        setAccessibilityLabel(String(localized: "File details"))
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

    func show(_ rows: [FileDetailRow], palette: EditorPalette) {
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
            value.setAccessibilityLabel("\(row.label), \(row.value)")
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

<<<<<<< HEAD
    /// The height that shows every row.
    var fittingHeight: CGFloat { grid.fittingSize.height + 32 }
=======
    /// Where the values start (checks).
    var valuesMinX: CGFloat {
        guard grid.numberOfRows > 0, let value = grid.cell(atColumnIndex: 1, rowIndex: 0).contentView else { return 0 }
        return value.convert(value.bounds, to: self).minX
    }
>>>>>>> feat/ogg-audio

    func apply(_ palette: EditorPalette) {
        backgroundColor = NSColor(hex: palette.background)
        for i in 0..<grid.numberOfRows {
            (grid.cell(atColumnIndex: 0, rowIndex: i).contentView as? NSTextField)?.textColor = NSColor(hex: palette.foreground).withAlphaComponent(0.7)
            (grid.cell(atColumnIndex: 1, rowIndex: i).contentView as? NSTextField)?.textColor = NSColor(hex: palette.foreground)
        }
    }
}

/// A viewer's content, with the file's details at its left when there are
/// some, View › Show File Details is on, and the tab is wide enough.
@MainActor
final class DetailsBody: NSView {
    let content: NSView
    let panel = FileDetailsPanel()
    /// A recording's transcript, under the details. Shown at any width, and
    /// with the details hidden too: it may be the only copy.
    let transcript = TranscriptPane()
    /// The narrowest tab with room for both: less for a sound, which has no picture.
    private var minimumWidth: CGFloat = 800
    private var observer: NSObjectProtocol?

    init(content: NSView) {
        self.content = content
        super.init(frame: content.frame)
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = []
        panel.isHidden = true
        addSubview(content)
        addSubview(panel)
        transcript.isHidden = true
        addSubview(transcript)
        observer = NotificationCenter.default.addObserver(forName: .cedricFileDetailsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The tab is closing.
    func stop() {
        observer.map { NotificationCenter.default.removeObserver($0) }
        observer = nil
    }

    var hasRows: Bool { !panel.rows.isEmpty }

    /// No rows: no panel. Placed at once, so that what is then fitted to the
    /// content has its final size.
    func show(_ rows: [FileDetailRow], palette: EditorPalette, minimumWidth: CGFloat = 800) {
        self.minimumWidth = minimumWidth
        panel.show(rows, palette: palette)
        place()
    }

    func show(_ transcript: Transcript?, palette: EditorPalette) {
        self.transcript.show(transcript, palette: palette)
        place()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        let shown = hasRows && Settings.shared.showFileDetails && bounds.width >= minimumWidth
        if panel.isHidden == shown { panel.isHidden = !shown }
        let hasTranscript = transcript.transcript != nil
        if transcript.isHidden == hasTranscript { transcript.isHidden = !hasTranscript }
        // Text needs more room than the details: up to 420, but the player keeps most of a wide tab.
        let width = hasTranscript ? min(max(FileDetailsPanel.width, (bounds.width * 0.4).rounded()), 420) : FileDetailsPanel.width
        let left = shown || hasTranscript ? width : 0
        // As tall as they are, up to half the tab; the transcript has the rest.
        let above = !shown ? 0 : hasTranscript ? min(panel.fittingHeight, (bounds.height / 2).rounded()) : bounds.height
        let beside = NSRect(x: 0, y: bounds.height - above, width: width, height: above)
        let under = NSRect(x: 0, y: 0, width: width, height: bounds.height - above)
        if hasTranscript, transcript.frame != under { transcript.frame = under }
        let rest = NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height)
        if panel.frame != beside { panel.frame = beside }
        if content.frame != rest { content.frame = rest }
    }

    /// View › Show File Details, for the tabs that have them.
    func validate(_ item: NSMenuItem) -> Bool {
        setShowHide(item, shown: Settings.shared.showFileDetails,
                    show: String(localized: "Show File Details"), hide: String(localized: "Hide File Details"))
        return hasRows
    }
}
