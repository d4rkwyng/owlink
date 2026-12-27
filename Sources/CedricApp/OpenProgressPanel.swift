import AppKit
import CedricCore

/// The notice a big file shows while it is read in the background
/// (`AppDelegate.open`'s `background`): what is opening, a progress bar
/// with how much is read, a line saying large-document mode will pause the
/// extras when that is likely, and Cancel (also Esc). It appears
/// only if the read takes more than `delay`, so a 20 MB file that is in
/// within a blink shows nothing. There is no tab behind it: Cancel only
/// stops the read and lets go of what was read; no file is written.
/// ⌘S on a big file whose bytes must be compared first shows it too
/// (`EditorWindowController.checkOffMain`); Cancel there saves nothing.
@MainActor final class OpenProgressPanel: NSObject {
    /// How long a read runs before the panel is shown.
    static let delay: TimeInterval = 0.35
    /// Checks only: the panel last made, and how many were ever shown.
    static var lastForChecks: OpenProgressPanel?
    static var shownCountForChecks = 0

    let progress: LoadProgress
    private let onCancel: () -> Void
    private let panel: NSPanel
    private let bar = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(title: String(localized: "Cancel"), target: nil, action: nil)
    private var shower: DispatchWorkItem?
    private var poll: Timer?
    private(set) var isShown = false
    private(set) var title = ""
    private(set) var detail: String?

    convenience init(name: String, bytes: Int, progress: LoadProgress, onCancel: @escaping () -> Void) {
        let notice = LoadProgress.notice(name: name, bytes: bytes)
        self.init(window: String(localized: "Opening a File"), title: notice.title, detail: notice.detail, progress: progress, onCancel: onCancel)
    }

    init(window: String, title heading: String, detail more: String?, progress: LoadProgress, onCancel: @escaping () -> Void) {
        self.progress = progress
        self.onCancel = onCancel
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 130),
                        styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        title = heading
        detail = more
        panel.title = window
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityIdentifier("openProgressPanel")

        let head = NSTextField(labelWithString: heading)
        head.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        head.lineBreakMode = .byTruncatingMiddle
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.controlSize = .regular
        bar.style = .bar
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("openProgressCancel")

        var rows: [NSView] = [head]
        if let d = more {
            let note = NSTextField(wrappingLabelWithString: d)
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            rows.append(note)
        }
        let foot = NSStackView(views: [status, NSView(), cancelButton])
        foot.orientation = .horizontal
        rows += [bar, foot]
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        for v in rows { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true }
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize.width < 460 ? NSSize(width: 460, height: stack.fittingSize.height) : stack.fittingSize)
        refresh()
        Self.lastForChecks = self
    }

    /// Shows the panel after `delay` (or at once with 0), unless `close()` came first.
    func show(after delay: TimeInterval = OpenProgressPanel.delay) {
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.present() } }
        shower = work
        if delay <= 0 { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
    }

    private func present() {
        guard !isShown else { return }
        isShown = true
        Self.shownCountForChecks += 1
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        // It comes up by itself, maybe while someone types: with keyboard navigation on, Cancel would have the focus
        // and the next Space would press it. Esc still cancels, and Tab goes to the button.
        panel.makeFirstResponder(nil)
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    /// The bar and the line under it, from the read so far.
    func refresh() {
        let phase = progress.phase
        if progress.isCancelled {
            status.stringValue = String(localized: "Canceling…")
            cancelButton.isEnabled = false
        } else {
            status.stringValue = LoadProgress.statusText(phase: phase, done: progress.bytesDone, total: progress.bytesTotal)
        }
        if let f = progress.fraction {
            bar.isIndeterminate = false
            bar.doubleValue = f
        } else if phase == .preparing {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }
    }

    var statusForChecks: String { status.stringValue }
    var barFractionForChecks: Double { bar.isIndeterminate ? -1 : bar.doubleValue }
    var canCancelForChecks: Bool { cancelButton.isEnabled }
    var isVisibleForChecks: Bool { panel.isVisible }

    @objc func cancel() {
        guard !progress.isCancelled else { return }
        progress.cancel()
        refresh()
        onCancel()
    }

    func close() {
        shower?.cancel()
        shower = nil
        poll?.invalidate()
        poll = nil
        bar.stopAnimation(nil)
        panel.orderOut(nil)
    }
}
