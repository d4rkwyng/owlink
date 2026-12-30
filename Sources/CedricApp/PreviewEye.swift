import AppKit

/// View › Show Preview (⌥⌘P) as an on/off eye. The tab sets its target,
/// tooltip and state (`updatePreviewEyes`).
final class PreviewEyeButton: NSButton {
    private var isOn: Bool?

    init(id: String, pointSize: CGFloat, size: NSControl.ControlSize) {
        super.init(frame: .zero)
        setButtonType(.pushOnPushOff)
        controlSize = size
        image = NSImage(systemSymbolName: "eye", accessibilityDescription: String(localized: "Preview"))?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular))
        imagePosition = .imageOnly
        setAccessibilityLabel(String(localized: "Preview"))
        identifier = NSUserInterfaceItemIdentifier(id)
        isHidden = true
        setOn(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The state, VoiceOver's value, and a stronger tint when on.
    func setOn(_ on: Bool) {
        // Run on every updateStatus (each keystroke): a no-op unless it changed.
        // A click flips the button's state itself before the tab acts.
        guard on != isOn || (state == .on) != on else { return }
        isOn = on
        state = on ? .on : .off
        setAccessibilityValue(on ? String(localized: "on") : String(localized: "off"))
        contentTintColor = on ? .labelColor : .secondaryLabelColor
    }
}

/// The eye at the right end of the window's title bar: one place for every
/// file with a preview, whether the preview is open or not, and never over
/// the text. Added to a window the first time its file has a preview.
@MainActor
final class PreviewEyeAccessory: NSTitlebarAccessoryViewController {
    let eye = PreviewEyeButton(id: "titlebar.preview", pointSize: 15, size: .regular)

    override init(nibName: NSNib.Name?, bundle: Bundle?) {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
        eye.isHidden = false
        eye.bezelStyle = .recessed
        eye.title = String(localized: "Preview")
        eye.imageHugsTitle = true
        eye.showsBorderOnlyWhileMouseInside = true
        eye.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 28))
        box.addSubview(eye)
        NSLayoutConstraint.activate([
            eye.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            eye.heightAnchor.constraint(equalToConstant: 22),
            eye.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            eye.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
        ])
        view = box
        place(word: true)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// "Preview" beside the eye. Only the eye where the window is too narrow
    /// for the word and the whole title (`fit`).
    var showsWord: Bool { eye.imagePosition == .imageLeading }

    private func place(word: Bool) {
        eye.imagePosition = word ? .imageLeading : .imageOnly
        view.setFrameSize(NSSize(width: max(eye.intrinsicContentSize.width + 12, 46), height: view.frame.height))
    }

    private var fitted: (title: String, width: CGFloat)?

    /// Run on every updateStatus (each keystroke): measures only when the
    /// title or the window's width changed.
    func fit(title: String, width: CGFloat) {
        guard fitted?.title != title || fitted?.width != width else { return }
        fitted = (title, width)
        let text = (title as NSString).size(withAttributes: [.font: NSFont.titleBarFont(ofSize: 0)]).width
        // The title is centered with its file icon; the word takes about 100
        // points on the right, so keep as much free on both sides.
        let word = text + 24 + 2 * 112 <= width
        if word != showsWord { place(word: word) }
    }
}
