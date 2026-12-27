import AppKit
import CedricCore

/// The read-only hex view of a binary file (offset | hex bytes | ASCII),
/// shown in place of the editor while the file is held as binary
/// (BinaryFile.swift). It draws only the rows on screen, reading them
/// through `HexSource` (pread, 64 KB pages), so a 500 MB file opens and
/// scrolls like a small one. It has its own scroller: an NSScrollView
/// document 31 million rows tall (a 500 MB file) is past what the layer
/// tree handles, so the scroller maps its position to a top row instead
/// (`HexViewport`).
@MainActor
final class HexPane: NSView {
    let hex: HexView
    private let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 100))
    private let footer = NSTextField(labelWithString: "")
    private static let footerHeight: CGFloat = 22

    init(source: HexSource, palette: EditorPalette) {
        hex = HexView(source: source, palette: palette)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scroller.scrollerStyle = .legacy
        scroller.target = self
        scroller.action = #selector(scrolled(_:))
        footer.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footer.textColor = NSColor(hex: palette.gutterForeground)
        footer.lineBreakMode = .byTruncatingTail
        footer.setAccessibilityIdentifier("hex-footer")
        for v in [hex, scroller, footer] as [NSView] { addSubview(v) }
        hex.onChange = { [weak self] in self?.sync() }
        setAccessibilityElement(false)
        sync()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let w = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let body = NSRect(x: 0, y: Self.footerHeight, width: bounds.width - w, height: max(0, bounds.height - Self.footerHeight))
        hex.frame = body
        scroller.frame = NSRect(x: body.maxX, y: Self.footerHeight, width: w, height: body.height)
        footer.frame = NSRect(x: 10, y: 2, width: max(0, bounds.width - 20), height: Self.footerHeight - 4)
        sync()
    }

    override var isFlipped: Bool { false }

    @objc private func scrolled(_ sender: NSScroller) {
        switch sender.hitPart {
        case .decrementPage: hex.scrollRows(-Int64(hex.viewport.visibleRows))
        case .incrementPage: hex.scrollRows(Int64(hex.viewport.visibleRows))
        default: hex.scrollTo(scrollerValue: sender.doubleValue)
        }
    }

    /// The scroller and the footer follow the view's state.
    func sync() {
        let v = hex.viewport
        scroller.isEnabled = v.maxTopRow > 0
        scroller.knobProportion = CGFloat(v.knobProportion)
        scroller.doubleValue = v.scrollerValue
        footer.stringValue = hex.footerText
    }

    /// The file was renamed or moved to `url` (astra-375): the source reads
    /// the new path, the view keeps its place and selection, clamped to the
    /// length now there.
    func retarget(_ url: URL) {
        guard let n = hex.source.retarget(url) else { return }
        hex.setLength(n)
        hex.fileRenamed()
        hex.needsDisplay = true
        sync()
        onFileChange?()
    }

    /// The view shows other bytes, or may (a reload, a rename): an open find bar searches again.
    var onFileChange: (() -> Void)?

    /// The file changed on disk: the new bytes, the same place.
    @discardableResult
    func reload() -> DiskStamp? {
        guard let stamp = hex.reload() else { return nil }
        onFileChange?()
        return stamp
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        footer.textColor = NSColor(hex: Settings.shared.palette(for: effectiveAppearance).gutterForeground)
    }

    /// A theme or light/dark change (EditorWindowController.applyAppearance).
    func applyPalette(_ p: EditorPalette) {
        footer.textColor = NSColor(hex: p.gutterForeground)
        hex.applyPalette(p)
    }

    func promptGoToOffset(in window: NSWindow) {
        let a = NSAlert()
        a.messageText = String(localized: "Go to Offset")
        a.informativeText = String(localized: "A decimal offset (4096) or hex with 0x (0x1000), from 0 to \(max(0, hex.source.length - 1)).")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = String(localized: "0x1F40 or 8000")
        field.setAccessibilityLabel(String(localized: "Byte offset"))
        a.accessoryView = field
        a.addButton(withTitle: String(localized: "Go"))
        a.addButton(withTitle: String(localized: "Cancel"))
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window) { [weak self] resp in
            guard let self, resp == .alertFirstButtonReturn else { return }
            if let offset = HexSource.parseOffset(field.stringValue, length: self.hex.source.length) {
                self.hex.goTo(offset)
                window.makeFirstResponder(self.hex)
            } else {
                self.hex.notice = String(localized: "“\(field.stringValue)” isn’t an offset in this file.")
                NSSound.beep()
            }
        }
    }
}

@MainActor
final class HexView: NSView, NSUserInterfaceValidations {
    let source: HexSource
    private(set) var viewport: HexViewport
    var onChange: (() -> Void)?
    /// A line for the footer in place of the position (a refused copy, a bad offset).
    var notice: String? { didSet { onChange?() } }

    private var cachedColors: (key: String, colors: HexColors)?
    /// The colors for the theme and light/dark this view is in now, read at
    /// draw time: a window's appearance can lag the app-wide notification
    /// that rebuilds a tab, so a palette taken then could be the old one.
    private var colors: HexColors {
        let p = Settings.shared.palette(for: effectiveAppearance)
        let key = "\(p.name)/\(p.isDark)"
        if let c = cachedColors, c.key == key { return c.colors }
        let c = HexColors(p)
        cachedColors = (key, c)
        return c
    }
    private let font: NSFont
    private let charWidth: CGFloat
    let lineHeight: CGFloat
    private let offsetDigits: Int
    private var scrollRemainder: CGFloat = 0
    private var dragging = false

    private static let pad: CGFloat = 10

    init(source: HexSource, palette: EditorPalette) {
        self.source = source
        let size = max(10, Settings.shared.font.pointSize)
        font = .monospacedSystemFont(ofSize: size, weight: .regular)
        charWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        lineHeight = ceil(font.ascender - font.descender + font.leading) + 3
        offsetDigits = HexSource.offsetDigits(forLength: source.length)
        viewport = HexViewport(length: source.length, visibleRows: 20)
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Hex view of \(source.url.lastPathComponent), read-only"))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let rows = max(1, Int(newSize.height / lineHeight))
        if rows != viewport.visibleRows {
            viewport.visibleRows = rows
            viewport.scroll(byRows: 0)
            needsDisplay = true
        }
    }

    // MARK: Columns

    private var hexX: CGFloat { Self.pad + CGFloat(offsetDigits + 2) * charWidth }
    /// The x of byte `i` (0...15) in a row: pairs of digits, an extra gap after the eighth.
    private func hexX(of i: Int) -> CGFloat { hexX + CGFloat(i * 3 + (i >= 8 ? 1 : 0)) * charWidth }
    private var asciiX: CGFloat { hexX + CGFloat(16 * 3 + 1 + 2) * charWidth }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        SidebarOpenTrace.drew(self)
        colors.background.setFill()
        dirtyRect.intersection(bounds).fill()
        guard source.length > 0 else { return }
        let firstRow = max(0, Int(dirtyRect.minY / lineHeight))
        let lastRow = min(viewport.visibleRows - 1, Int(dirtyRect.maxY / lineHeight))
        guard firstRow <= lastRow else { return }
        let text: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colors.foreground]
        let dim: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colors.number]
        let sel = viewport.selection
        for r in firstRow...lastRow {
            let row = viewport.topRow + Int64(r)
            guard row < viewport.rowCount else { break }
            let start = row * 16
            let bytes = source.bytes(offset: start, count: 16)
            let y = CGFloat(r) * lineHeight
            if let sel {
                colors.selection.setFill()
                let lo = max(sel.lowerBound, start), hi = min(sel.upperBound, start + Int64(bytes.count))
                if lo < hi {
                    let a = Int(lo - start), b = Int(hi - start) - 1
                    NSRect(x: hexX(of: a), y: y, width: hexX(of: b) + 2 * charWidth - hexX(of: a), height: lineHeight).fill()
                    NSRect(x: asciiX + CGFloat(a) * charWidth, y: y, width: CGFloat(b - a + 1) * charWidth, height: lineHeight).fill()
                }
            }
            (HexSource.offsetString(start, digits: offsetDigits) as NSString).draw(at: NSPoint(x: Self.pad, y: y + 1), withAttributes: dim)
            for (i, b) in bytes.enumerated() {
                (HexSource.hexString([b]) as NSString).draw(at: NSPoint(x: hexX(of: i), y: y + 1), withAttributes: b == 0 ? dim : text)
            }
            (String(bytes.map { HexSource.asciiCharacter($0) }) as NSString).draw(at: NSPoint(x: asciiX, y: y + 1), withAttributes: text)
        }
        // The divider before the ASCII column.
        colors.number.withAlphaComponent(0.3).setFill()
        NSRect(x: asciiX - charWidth, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
    }

    // MARK: State

    var footerText: String {
        if let notice { return notice }
        let size = ByteCountFormatter.string(fromByteCount: source.length, countStyle: .file)
        guard let s = viewport.selection, let head = viewport.head else {
            return String(localized: "Binary file, \(size). Read-only.")
        }
        let off = "0x" + HexSource.offsetString(head, digits: 1)
        if s.count > 1 {
            return String(localized: "Offset \(off) (\(head)) · \(s.count) bytes selected · \(size)")
        }
        return String(localized: "Offset \(off) (\(head)) · \(size)")
    }

    /// What VoiceOver reads: the byte at the current offset (or how many are selected), then the footer's line (astra-134).
    var spokenPosition: String {
        guard notice == nil, let head = viewport.head, viewport.selection?.count == 1,
              let b = source.bytes(offset: head, count: 1).first else { return footerText }
        let hex = HexSource.hexString([b])
        let byte = b > 0x20 && b < 0x7F ? String(localized: "Byte \(hex), “\(String(HexSource.asciiCharacter(b)))”")
            : b == 0x20 ? String(localized: "Byte \(hex), space") : String(localized: "Byte \(hex)")
        return byte + ". " + footerText
    }

    override func accessibilityValue() -> Any? { spokenPosition }

    /// A move with the keyboard or Go to Offset: VoiceOver reads the byte there.
    private func speakPosition() {
        NSAccessibility.post(element: self, notification: .valueChanged)
        guard NSWorkspace.shared.isVoiceOverEnabled, let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: spokenPosition, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func changed() {
        notice = nil
        needsDisplay = true
        onChange?()
    }

    func applyPalette(_ p: EditorPalette) {
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func scrollRows(_ n: Int64) { viewport.scroll(byRows: n); changed() }
    func scrollTo(scrollerValue v: Double) { viewport.scroll(toScrollerValue: v); changed() }
    func goTo(_ offset: Int64) { viewport.goTo(offset); changed(); speakPosition() }

    /// The file's length changed (reopened, or renamed onto other bytes).
    func setLength(_ n: Int64) { viewport.setLength(n) }

    /// Selects `range` (a find match) and shows it.
    func select(_ range: Range<Int64>) { viewport.select(range); changed() }

    /// The file was renamed or moved: the accessibility label names it.
    func fileRenamed() {
        setAccessibilityLabel(String(localized: "Hex view of \(source.url.lastPathComponent), read-only"))
    }

    /// The file changed on disk: the new length and bytes, the same place.
    @discardableResult
    func reload() -> DiskStamp? {
        let stamp: DiskStamp
        do { stamp = try DiskReloadPolicy.refreshHeld(source).stamp } catch { notice = error.localizedDescription; return nil }
        viewport.setLength(source.length)
        changed()
        return stamp
    }

    // MARK: Input

    private func offset(at point: NSPoint) -> Int64? {
        let row = viewport.topRow + Int64(max(0, point.y) / lineHeight)
        guard row < viewport.rowCount else { return nil }
        let col: Int
        if point.x >= asciiX - charWidth / 2 {
            col = Int((point.x - asciiX) / charWidth)
        } else {
            // The nearest byte cell of the hex column.
            var best = 0
            for i in 0..<16 where point.x >= hexX(of: i) - charWidth / 2 { best = i }
            col = best
        }
        return min(row * 16 + Int64(min(15, max(0, col))), source.length - 1)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let o = offset(at: convert(event.locationInWindow, from: nil)) else { return }
        viewport.select(o, extending: event.modifierFlags.contains(.shift))
        dragging = true
        changed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        // Dragging past an edge scrolls a row per event.
        if p.y < 0 { viewport.scroll(byRows: -1) } else if p.y > bounds.height { viewport.scroll(byRows: 1) }
        let clamped = NSPoint(x: p.x, y: min(max(0, p.y), bounds.height - 1))
        if let o = offset(at: clamped) { viewport.select(o, extending: true) }
        changed()
    }

    override func mouseUp(with event: NSEvent) { dragging = false }

    override func scrollWheel(with event: NSEvent) {
        let unit = event.hasPreciseScrollingDeltas ? lineHeight : 1
        scrollRemainder += event.scrollingDeltaY / unit
        let rows = Int64(scrollRemainder)
        guard rows != 0 else { return }
        scrollRemainder -= CGFloat(rows)
        // Positive deltaY is the content moving down: toward the top.
        scrollRows(event.hasPreciseScrollingDeltas ? -rows : -rows * 3)
    }

    override func keyDown(with event: NSEvent) {
        let extend = event.modifierFlags.contains(.shift)
        let cmd = event.modifierFlags.contains(.command)
        let page = Int64(viewport.visibleRows) * 16
        switch event.specialKey {
        case .leftArrow?: viewport.move(by: -1, extending: extend)
        case .rightArrow?: viewport.move(by: 1, extending: extend)
        case .upArrow?: cmd ? viewport.select(0, extending: extend) : viewport.move(by: -16, extending: extend)
        case .downArrow?: cmd ? viewport.select(source.length - 1, extending: extend) : viewport.move(by: 16, extending: extend)
        case .pageUp?: viewport.move(by: -page, extending: extend)
        case .pageDown?: viewport.move(by: page, extending: extend)
        case .home?: viewport.select(0, extending: extend)
        case .end?: viewport.select(source.length - 1, extending: extend)
        default:
            super.keyDown(with: event)
            return
        }
        changed()
        speakPosition()
    }

    // MARK: Copy

    @objc func copy(_ sender: Any?) { copySelection(ascii: false) }
    @objc func copyAsASCII(_ sender: Any?) { copySelection(ascii: true) }
    override func selectAll(_ sender: Any?) { viewport.selectAll(); changed() }

    private func copySelection(ascii: Bool) {
        guard let range = viewport.selection else { NSSound.beep(); return }
        let s: String
        switch source.copyString(of: range, ascii: ascii) {
        case .success(let copied): s = copied
        case .failure(let why):
            notice = why == .tooLarge ? String(localized: "That selection is too large to copy (16 MB at most).")
                : String(localized: "The file is shorter now, so nothing was copied.")
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(copyAsASCII(_:)): return viewport.selection != nil
        case #selector(selectAll(_:)): return source.length > 0
        default: return false
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: String(localized: "Copy as Hex"), action: #selector(copy(_:)), keyEquivalent: "")
        m.addItem(withTitle: String(localized: "Copy as ASCII"), action: #selector(copyAsASCII(_:)), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: String(localized: "Select All"), action: #selector(selectAll(_:)), keyEquivalent: "")
        for i in m.items { i.target = self }
        return m
    }
}

struct HexColors {
    let background, foreground, number, selection: NSColor

    init(_ p: EditorPalette) {
        background = NSColor(hex: p.background)
        foreground = NSColor(hex: p.foreground)
        number = NSColor(hex: p.gutterForeground)
        selection = NSColor(hex: p.selection)
    }
}
