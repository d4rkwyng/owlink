import AppKit
import CedricCore

/// What was said in a recording, at the left of its player: each paragraph
/// under the time it starts at, which is a link to that place.
@MainActor
final class TranscriptPane: NSView, NSTextViewDelegate {
    private(set) var transcript: Transcript?
    let textView: NSTextView
    let saveButton = NSButton(title: String(localized: "Save…"), target: nil, action: nil)
    private let scroll = NSTextView.scrollableTextView()
    private let title = NSTextField(labelWithString: String(localized: "Transcript"))
    private let edge = NSBox()
    /// A time was clicked: seconds from the start.
    var onTime: ((Double) -> Void)?

    init() {
        textView = scroll.documentView as? NSTextView ?? NSTextView()
        super.init(frame: .zero)
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("viewer.transcript")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        saveButton.bezelStyle = .rounded
        saveButton.controlSize = .small
        saveButton.setContentHuggingPriority(.required, for: .horizontal)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 9, height: 4)
        textView.delegate = self
        textView.setAccessibilityLabel(String(localized: "Transcript"))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        edge.boxType = .separator
        let header = NSStackView(views: [title, saveButton])
        header.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 4, right: 12)
        for v in [header, scroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        addSubview(edge)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        edge.frame = NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height)
    }

    func show(_ transcript: Transcript?, palette: EditorPalette) {
        self.transcript = transcript
        apply(palette)
    }

    func apply(_ palette: EditorPalette) {
        layer?.backgroundColor = NSColor(hex: palette.background).cgColor
        let color = NSColor(hex: palette.foreground)
        title.textColor = color
        let selection = textView.selectedRange()
        let out = NSMutableAttributedString()
        let gap = NSMutableParagraphStyle()
        gap.paragraphSpacing = 12
        for line in transcript?.lines ?? [] {
            if let start = line.start, let time = MediaInfoText.duration(start) {
                out.append(NSAttributedString(string: time + "\n", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
                    .link: NSNumber(value: start), .toolTip: String(localized: "Go to \(time)")]))
            }
            out.append(NSAttributedString(string: line.text + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: color, .paragraphStyle: gap]))
        }
        textView.textStorage?.setAttributedString(out)
        if NSMaxRange(selection) <= out.length { textView.setSelectedRange(selection) }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let time = link as? NSNumber else { return false }
        onTime?(time.doubleValue)
        return true
    }
}
