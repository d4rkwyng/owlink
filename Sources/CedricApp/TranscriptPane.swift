import AppKit
import CedricCore

/// What was said in a recording, at the left of its player: each paragraph
/// under the time it starts at, which is a link to that place, and the name
/// of who says it, which is a link to change it.
@MainActor
final class TranscriptPane: NSView, NSTextViewDelegate {
    private(set) var transcript: Transcript?
    let textView: NSTextView
    let saveButton = NSButton(title: String(localized: "Save…"), target: nil, action: nil)
    /// Finds who speaks. Hidden once that is known.
    let speakersButton = NSButton(title: String(localized: "Speaker Names"), target: nil, action: nil)
    private let scroll = NSTextView.scrollableTextView()
    let title = NSTextField(labelWithString: String(localized: "Transcript"))
    private let edge = NSBox()
    /// A time was clicked: seconds from the start.
    var onTime: ((Double) -> Void)?
    /// A speaker's name was clicked.
    var onSpeaker: ((Int) -> Void)?

    init() {
        textView = scroll.documentView as? NSTextView ?? NSTextView()
        super.init(frame: .zero)
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("viewer.transcript")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        for b in [speakersButton, saveButton] {
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.setContentHuggingPriority(.required, for: .horizontal)
        }
        speakersButton.toolTip = String(localized: "Label each line with who says it")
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
        let header = NSStackView(views: [title, speakersButton, saveButton])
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
        let earlier = transcript?.isOfEarlierRecording == true
        speakersButton.isHidden = transcript?.speakers != nil || earlier
        title.stringValue = earlier ? String(localized: "Transcript of an earlier version") : String(localized: "Transcript")
        title.toolTip = earlier ? String(localized: "The recording changed on disk after it was transcribed.") : nil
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
            let name = transcript?.speaker(of: line), time = line.start.flatMap(MediaInfoText.duration)
            if let name, let speaker = line.speaker {
                out.append(NSAttributedString(string: name, attributes: [
                    .font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize),
                    .link: "speaker-\(speaker)", .toolTip: String(localized: "Rename \(name)")]))
                out.append(NSAttributedString(string: time == nil ? "\n" : "  "))
            }
            if let time, let start = line.start {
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
        if let name = link as? String, name.hasPrefix("speaker-"), let speaker = Int(name.dropFirst(8)) {
            onSpeaker?(speaker)
            return true
        }
        guard let time = link as? NSNumber else { return false }
        onTime?(time.doubleValue)
        return true
    }
}
