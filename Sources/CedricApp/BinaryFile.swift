import AppKit
import CedricCore

/// A file whose bytes look binary (TextCodec.looksBinary: NUL bytes or
/// many control characters in its first 8 KB). Shown as text it would be
/// Mac Roman noise, and saving it would rewrite its line endings and
/// encoding, so:
///
/// - `held`: opened, nothing decoded; the file is shown as hex (HexView.swift,
///   read-only, read a page at a time) and the bar offers Open as Text.
///   The text view is empty and read-only behind it.
/// - `readOnly`: Open Anyway: the decoded text, read-only; Save, Save As
///   and Save a Copy are off. The bar offers Allow Editing.
/// - `editable`: the user chose Allow Editing; the tab is a text tab from
///   here on (saving writes the text as shown, line endings and all).
enum BinaryFileState: Equatable {
    case held(String)
    case readOnly
    case editable
}

/// The slim bar above a binary file (LargeDocumentBar's pattern).
final class BinaryFileBar: NSView {
    let label = NSTextField(labelWithString: "")
    let button = NSButton(title: "", target: nil, action: nil)
    var onButton: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.controlSize = .small
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.target = self
        button.action = #selector(pressed)
        let icon = NSImageView(image: NSImage(systemSymbolName: "doc.badge.gearshape", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [icon, label, spacer, button])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ state: BinaryFileState) {
        switch state {
        case .held:
            label.stringValue = String(localized: "This looks like a binary file, not text. Shown as hex, read-only.")
            button.title = String(localized: "Open as Text")
            button.toolTip = String(localized: "Show the bytes as text, read-only. Text won’t make sense for most binary files.")
        case .readOnly:
            label.stringValue = String(localized: "Binary file, shown as text and read-only. Saving is off so it can’t be damaged.")
            button.title = String(localized: "Allow Editing")
            button.toolTip = String(localized: "Edit and save it as text. Saving rewrites line endings and characters Owlink can’t show.")
        case .editable:
            break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        // Since macOS 14 views don't clip to their bounds: fill only our part.
        dirtyRect.intersection(bounds).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    @objc private func pressed() { onButton?() }
}

extension EditorWindowController {
    /// Save, Save As and Save a Copy are off until Allow Editing.
    var binaryBlocksSave: Bool {
        guard let binary else { return false }
        return binary != .editable
    }

    /// Opened a file that looks binary: `text` (its decoding) waits for
    /// Open Anyway; the tab shows the bar over an empty, read-only view.
    func holdBinary(_ text: String) {
        binary = .held(text)
        setEditable(false)
        showBinaryBar()
        if let hexPane {
            _ = hexPane.reload()
        } else {
            showHex()
        }
    }

    /// Leaves binary-held / read-only mode when the file on disk is now plain text.
    func releaseBinary() {
        binary = nil
        doc.binaryEditingAllowed = false
        hideHex()
        binaryBar?.isHidden = true
        enforceFollowRule(editable: true)
    }

    /// The hex view in place of the editor. A file that can't be opened
    /// for it (gone, no permission) keeps the bar and the empty editor.
    private func showHex() {
        guard hexPane == nil, let url = doc.fileURL, let source = try? HexSource(url: url) else { return }
        let pane = HexPane(source: source, palette: palette)
        pane.setContentHuggingPriority(.init(1), for: .vertical)
        pane.setContentCompressionResistancePriority(.init(1), for: .vertical)
        // In the split, in the editor's place: the split also hosts the
        // folder sidebar, which hiding the split hid too (astra-216).
        let area = editorArea
        if let i = split.arrangedSubviews.firstIndex(of: area) {
            split.insertArrangedSubview(pane, at: i + 1)
        } else {
            split.addArrangedSubview(pane)
        }
        // NSSplitView shows a hidden arranged subview again on its next
        // layout, so the editor leaves the split while the hex view is there.
        split.removeArrangedSubview(area)
        area.removeFromSuperview()
        hexPane = pane
        pane.onFileChange = { [weak self] in self?.hexFindFileChanged() }
        // The status items follow the hex view as they follow the editor.
        pane.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(editorColumnMoved(_:)),
                                               name: NSView.frameDidChangeNotification, object: pane)
        FolderSidebar.keepWidth(in: split)
        DispatchQueue.main.async { [weak self, weak pane] in
            guard let self, let pane, let w = self.window, w.firstResponder === self.textView || w.firstResponder === w else { return }
            w.makeFirstResponder(pane.hex)
        }
    }

    private func hideHex() {
        guard let pane = hexPane else { return }
        // A find bar searching the hex bytes goes back to searching the text.
        let findWasHex = hexFind != nil
        if findWasHex { hexFind?.stop(); hexFind = nil }
        let at = split.arrangedSubviews.firstIndex(of: pane) ?? split.arrangedSubviews.count
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: pane)
        split.removeArrangedSubview(pane)
        pane.removeFromSuperview()
        hexPane = nil
        let area = editorArea
        if area.superview !== split {
            split.insertArrangedSubview(area, at: min(at, split.arrangedSubviews.count))
        }
        FolderSidebar.keepWidth(in: split)
        window?.makeFirstResponder(textView)
        if findWasHex, isFindBarOpen { findChanged() }
    }

    /// Open Anyway: the decoded text, read-only. If the open path skipped
    /// the decode (0.6.1: a binary file's first 8 KB were enough to tell),
    /// the bytes are read and decoded now, with detection, and applied to
    /// the document (encoding and line endings).
    ///
    /// That read failing (the file gone, unreadable, a volume away)
    /// shows the error and changes nothing: the tab stays held, with Open
    /// Anyway to try again. Shown read-only with the empty placeholder and
    /// marked saved instead, Allow Editing and ⌘S wrote an empty file over
    /// the original, whose stamp the failed read never changed.
    func openBinaryAnyway() {
        guard case .held(let text) = binary else { return }
        var shown = text
        if shown.isEmpty, let url = doc.fileURL {
            do {
                let (d, mod) = try EditorDocument.read(url, shareBytes: true)
                doc.apply(d)
                doc.noteDisk(mod)
                shown = d.text
            } catch {
                showError(error)
                return
            }
        }
        binary = .readOnly
        hideHex()
        setText(shown)
        doc.markSaved()
        setEditable(false)
        showBinaryBar()
        grammar.apply()
    }

    /// Allow Editing: a text tab from here on.
    func allowBinaryEditing() {
        guard binary == .readOnly else { return }
        enforceFollowRule(editable: true)
        binary = .editable
        doc.binaryEditingAllowed = true
        setEditable(true)
        binaryBar?.isHidden = true
        grammar.apply()
    }

    private func showBinaryBar() {
        guard let binary else { return }
        let bar: BinaryFileBar
        if let b = binaryBar {
            bar = b
        } else {
            bar = BinaryFileBar()
            bar.onButton = { [weak self] in
                guard let self else { return }
                if case .held = self.binary { self.openBinaryAnyway() } else { self.allowBinaryEditing() }
            }
            stack.insertArrangedSubview(bar, at: 0)
            binaryBar = bar
        }
        bar.show(binary)
        bar.isHidden = binary == .editable
    }
}

extension EditorWindowController {
    /// The tab's file was renamed or moved (doc.fileURL changed): a hex
    /// view reads the file at its new path (astra-375).
    func retargetHex() {
        guard let hexPane, let url = doc.fileURL else { return }
        hexPane.retarget(url)
    }
}
