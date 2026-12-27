import AppKit
import CedricCore

/// File › Compare › Compare With…: two tabs side by side, line by line (LineDiff),
/// read-only. Opens as its own tab next to the left document. The text is
/// a snapshot taken when the comparison was made.
@MainActor
final class CompareWindowController: NSWindowController, NSWindowDelegate {
    let diffView: DiffView
    var onClose: ((CompareWindowController) -> Void)?
    private let header: DiffHeader
    private var appearanceObserver: NSObjectProtocol?

    convenience init(leftName: String, leftText: String, rightName: String, rightText: String, palette: EditorPalette) {
        let c = LineDiff.compareTexts(leftText, rightText)
        self.init(leftName: leftName, rightName: rightName,
                  prepared: FileCompare.Prepared(left: c.left, right: c.right, rows: LineDiff.rows(c.ops), approximate: c.approximate), palette: palette)
    }

    /// The comparison already made (FileCompare), so nothing is diffed here.
    init(leftName: String, rightName: String, prepared: FileCompare.Prepared, palette: EditorPalette) {
        let a = prepared.left, b = prepared.right, rows = prepared.rows
        diffView = DiffView(left: a, right: b, rows: rows, palette: palette)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "CedricEditor"
        window.isRestorable = false
        window.title = String(localized: "\(leftName) ↔ \(rightName)")
        let counts = Dictionary(grouping: rows, by: \.kind).mapValues(\.count)
        let summary = String(localized: "\(counts[.added] ?? 0) added, \(counts[.removed] ?? 0) removed, \(counts[.changed] ?? 0) changed")
        // Past the diff's edit-distance limit the middle is one changed
        // block, so say the result is approximate (astra-387).
        window.subtitle = prepared.approximate ? String(localized: "\(summary) (approximate: too many differences to match exactly)") : summary
        header = DiffHeader(left: leftName, right: rightName, palette: palette)
        super.init(window: window)
        window.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = diffView
        scroll.hasVerticalScroller = true
        // Long lines wider than half the pane can be scrolled to (astra-390).
        scroll.hasHorizontalScroller = true
        scroll.horizontalScrollElasticity = .automatic
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        diffView.autoresizingMask = [.width]
        diffView.setAccessibilityLabel(String(localized: "Comparison of \(leftName) and \(rightName)"))
        let stack = NSStackView(views: [header, scroll])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        window.contentView = stack
        apply(palette)
        // Follows the theme, and macOS from light to dark (astra-91). The
        // window's own appearance is set, so ask the app's.
        appearanceObserver = NotificationCenter.default.addObserver(forName: .cedricAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply(Settings.shared.palette(for: nil)) }
        }
        diffView.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: diffView.contentHeight)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func apply(_ palette: EditorPalette) {
        window?.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        header.apply(palette)
        diffView.colors = DiffColors(palette)
        diffView.enclosingScrollView?.backgroundColor = NSColor(hex: palette.background)
    }

    func windowWillClose(_ notification: Notification) {
        if let appearanceObserver { NotificationCenter.default.removeObserver(appearanceObserver) }
        appearanceObserver = nil
        onClose?(self)
    }

    /// Scrolls to the next or previous difference.
    @objc func nextDifference(_ sender: Any?) { diffView.jumpToDifference(forward: true) }
    @objc func previousDifference(_ sender: Any?) { diffView.jumpToDifference(forward: false) }
}

/// Colours for the diff, mixed from the theme's background so every theme
/// gets a matching set.
struct DiffColors {
    let background, foreground, number, filler, added, removed, changed, addedStrong, removedStrong: NSColor

    init(_ p: EditorPalette) {
        func mix(_ hex: UInt32, _ amount: CGFloat) -> NSColor {
            NSColor(hex: p.background).blended(withFraction: amount, of: NSColor(hex: hex)) ?? NSColor(hex: hex)
        }
        let a: CGFloat = p.isDark ? 0.22 : 0.16
        background = NSColor(hex: p.background)
        foreground = NSColor(hex: p.foreground)
        number = NSColor(hex: p.gutterForeground)
        filler = NSColor(hex: p.gutterBackground)
        added = mix(0x2EA043, a)
        removed = mix(0xF85149, a)
        changed = mix(0xD29922, a)
        addedStrong = mix(0x2EA043, a * 2.2)
        removedStrong = mix(0xF85149, a * 2.2)
    }
}

final class DiffHeader: NSView {
    private let names: [NSTextField]

    func apply(_ palette: EditorPalette) {
        layer?.backgroundColor = NSColor(hex: palette.statusBar).cgColor
        for f in names { f.textColor = NSColor(hex: palette.foreground) }
    }

    init(left: String, right: String, palette: EditorPalette) {
        let l = NSTextField(labelWithString: left), r = NSTextField(labelWithString: right)
        names = [l, r]
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 24))
        clipsToBounds = true
        wantsLayer = true
        for f in [l, r] {
            f.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            f.lineBreakMode = .byTruncatingMiddle
            f.translatesAutoresizingMaskIntoConstraints = false
            addSubview(f)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            l.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            l.trailingAnchor.constraint(lessThanOrEqualTo: centerXAnchor, constant: -10),
            r.leadingAnchor.constraint(equalTo: centerXAnchor, constant: 10),
            r.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            l.centerYAnchor.constraint(equalTo: centerYAnchor), r.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        apply(palette)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

/// Draws only the rows in view, so big files cost nothing up front.
final class DiffView: NSView {
    let left: [String], right: [String]
    let rows: [LineDiff.Row]
    var colors: DiffColors { didSet { needsDisplay = true } }
    let font = Settings.shared.font
    let lineHeight: CGFloat
    let numberWidth: CGFloat
    private var lastJump: (block: Int, top: Int)?
    /// The widest line on either side, tabs expanded, plus its margins:
    /// one side's text width.
    private let widestSide: CGFloat
    private var topRow: Int { Int(visibleRect.minY / lineHeight) }

    init(left: [String], right: [String], rows: [LineDiff.Row], palette: EditorPalette) {
        self.left = left
        self.right = right
        self.rows = rows
        colors = DiffColors(palette)
        lineHeight = ceil(font.ascender - font.descender + font.leading) + 3
        let digits = String(max(left.count, right.count, 1)).count
        numberWidth = CGFloat(max(3, digits)) * ("0" as NSString).size(withAttributes: [.font: font]).width + 16
        var widest: CGFloat = 0
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        for line in left + right {
            widest = max(widest, (CompareReading.shown(line) as NSString).size(withAttributes: attrs).width)
        }
        widestSide = ceil(widest) + 8
        super.init(frame: .zero)
        clipsToBounds = true
    }

    /// The document is as wide as the visible area, plus however far the
    /// longest line runs past the right edge of its half, so fully scrolled
    /// the longest line ends at its side's right edge.
    func documentWidth(forVisible width: CGFloat) -> CGFloat {
        width + max(0, numberWidth + widestSide - floor(width / 2))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    var contentHeight: CGFloat { CGFloat(rows.count) * lineHeight + 8 }

    override func setFrameSize(_ newSize: NSSize) {
        let visible = (superview as? NSClipView)?.bounds.width ?? newSize.width
        super.setFrameSize(NSSize(width: documentWidth(forVisible: visible), height: max(contentHeight, superview?.bounds.height ?? 0)))
    }

    func jumpToDifference(forward: Bool) {
        guard let i = LineDiff.adjacentBlock(in: rows, top: topRow, lastJump: lastJump, forward: forward) else {
            NSSound.beep()
            return
        }
        // Keep the horizontal position.
        scroll(NSPoint(x: visibleRect.minX, y: max(0, CGFloat(i) * lineHeight - 3 * lineHeight)))
        lastJump = (i, topRow)
    }

    override func draw(_ dirtyRect: NSRect) {
        colors.background.setFill()
        // Since macOS 14 views don't clip to their bounds and dirtyRect
        // can be the whole window: fill only our own part.
        dirtyRect.intersection(bounds).fill()
        // The two sides split the visible width and stay put while the
        // text scrolls sideways under them (astra-390); line numbers and
        // the divider are pinned to the visible area.
        let visible = visibleRect
        let half = floor(visible.width / 2)
        let dx = visible.minX
        let first = max(0, Int(dirtyRect.minY / lineHeight))
        let last = min(rows.count - 1, Int(dirtyRect.maxY / lineHeight))
        guard first <= last else { return }
        let textAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colors.foreground]
        let para = NSMutableParagraphStyle()
        para.alignment = .right
        let numAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colors.number, .paragraphStyle: para]
        for i in first...last {
            let row = rows[i]
            let y = CGFloat(i) * lineHeight
            for side in 0..<2 {
                let x0 = dx + (side == 0 ? 0 : half)
                let line = side == 0 ? row.left : row.right
                let cell = NSRect(x: x0, y: y, width: half, height: lineHeight)
                let fill: NSColor? = {
                    guard let _ = line else { return colors.filler }
                    switch row.kind {
                    case .same: return nil
                    case .changed: return colors.changed
                    case .removed: return colors.removed
                    case .added: return colors.added
                    }
                }()
                if let fill { fill.setFill(); cell.fill() }
                guard let n = line else { continue }
                let text = side == 0 ? left[n] : right[n]
                ("\(n + 1)" as NSString).draw(in: NSRect(x: x0, y: y + 1, width: numberWidth - 8, height: lineHeight), withAttributes: numAttrs)
                let textX = x0 + numberWidth - dx
                // The text area of this side, pinned with its line numbers.
                let clip = NSRect(x: x0 + numberWidth, y: y, width: half - numberWidth - 4, height: lineHeight)
                NSGraphicsContext.saveGraphicsState()
                clip.clip()
                let shown = CompareReading.shown(text)
                if row.kind == .changed, let l = row.left, let r = row.right {
                    // The part of a changed line that differs, stronger.
                    let span = CompareReading.differingSpan(text, side == 0 ? right[r] : left[l])
                    if span.length > 0 {
                        let ns = shown as NSString
                        let x1 = textX + ns.substring(to: span.location).size(withAttributes: textAttrs).width
                        let w = ns.substring(with: span).size(withAttributes: textAttrs).width
                        (side == 0 ? colors.removedStrong : colors.addedStrong).setFill()
                        NSRect(x: x1, y: y, width: max(2, w), height: lineHeight).fill()
                    }
                }
                (shown as NSString).draw(at: NSPoint(x: textX, y: y + 1), withAttributes: textAttrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        // The divider between the two sides.
        colors.number.withAlphaComponent(0.4).setFill()
        NSRect(x: dx + half - 0.5, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
    }

    // MARK: VoiceOver (astra-90)

    /// The rows as text, made when something first asks for them.
    private lazy var reading = CompareReading(left: left, right: right, rows: rows)

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { reading.text }
    override func accessibilityNumberOfCharacters() -> Int { reading.length }
    override func accessibilityString(for range: NSRange) -> String? { reading.string(in: range) }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        reading.string(in: range).map { NSAttributedString(string: $0) }
    }
    override func accessibilityLine(for index: Int) -> Int { reading.row(at: index) }
    override func accessibilityRange(forLine line: Int) -> NSRange { reading.range(ofRow: line) }
    override func accessibilityVisibleCharacterRange() -> NSRange {
        guard !rows.isEmpty else { return NSRange(location: 0, length: 0) }
        let last = rows.count - 1
        let first = reading.range(ofRow: min(last, max(0, topRow)))
        let end = reading.range(ofRow: min(last, max(0, Int(visibleRect.maxY / lineHeight))))
        return NSUnionRange(first, end)
    }
    override func accessibilityFrame(for range: NSRange) -> NSRect {
        let first = reading.row(at: range.location), last = reading.row(at: range.location + max(0, range.length - 1))
        let r = NSRect(x: visibleRect.minX, y: CGFloat(first) * lineHeight, width: visibleRect.width, height: CGFloat(last - first + 1) * lineHeight)
        return window?.convertToScreen(convert(r, to: nil)) ?? .zero
    }
}
