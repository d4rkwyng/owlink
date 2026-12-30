import UIKit
import CedricCore

/// The notice a big file shows while it opens (16 MB or more, the same
/// size as on the Mac): what is opening, a progress bar with how much is
/// read, a line about large-document mode when it is likely, and Cancel.
/// It appears only if the read takes longer than `delay`. There is no
/// editor behind it: Cancel stops the read and lets go of what was read;
/// nothing is written to the file.
@MainActor final class OpenProgressSheet: UIViewController {
    static let delay: TimeInterval = 0.35

    let progress: LoadProgress
    private let name: String
    private let bytes: Int
    private let bar = UIProgressView(progressViewStyle: .bar)
    private let status = UILabel()
    private let cancelButton = UIButton(type: .system)
    private var timer: Timer?
    private var shower: DispatchWorkItem?
    private weak var host: UIViewController?
    private(set) var isPresented = false
    /// UIKit has put the sheet on screen (`present` can wait seconds for a browser that is still coming up).
    private var isUp = false
    private var closeWhenUp: (() -> Void)?
    /// How long `close` waits for a sheet UIKit hasn't put up yet, before it goes on without it.
    var patience: TimeInterval = 15

    /// A sheet for `url` if it is big enough to need one, else nil.
    static func make(for url: URL) -> OpenProgressSheet? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size >= LoadProgress.showBytes else { return nil }
        return OpenProgressSheet(name: url.lastPathComponent, bytes: size)
    }

    init(name: String, bytes: Int) {
        self.name = name
        self.bytes = bytes
        progress = LoadProgress()
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "openProgress"
        let notice = LoadProgress.notice(name: name, bytes: bytes)
        let head = UILabel()
        head.text = notice.title
        head.font = .preferredFont(forTextStyle: .headline)
        head.numberOfLines = 2
        head.lineBreakMode = .byTruncatingMiddle
        var rows: [UIView] = [head]
        if let d = notice.detail {
            let note = UILabel()
            note.text = d
            note.font = .preferredFont(forTextStyle: .footnote)
            note.textColor = .secondaryLabel
            note.numberOfLines = 0
            rows.append(note)
        }
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = .secondaryLabel
        status.accessibilityIdentifier = "openProgress.status"
        cancelButton.setTitle(String(localized: "Cancel"), for: .normal)
        cancelButton.accessibilityIdentifier = "openProgress.cancel"
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        rows += [bar, status, cancelButton]
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        preferredContentSize = CGSize(width: 420, height: 220)
        refresh()
    }

    /// Shows the sheet over `host` after `delay`, unless `close` came first.
    func show(over host: UIViewController, after delay: TimeInterval = OpenProgressSheet.delay) {
        self.host = host
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let host = self.host, host.presentedViewController == nil else { return }
                self.isPresented = true
                // Not animated: the open may finish mid-transition, and dismissing then is racy.
                host.present(self, animated: false) { [weak self] in
                    guard let self else { return }
                    self.isUp = true
                    if let close = self.takeCloseWhenUp() {
                        close()
                    } else if !self.isPresented, self.presentingViewController != nil {
                        self.dismiss(animated: false) // Up after all, once `close` had stopped waiting.
                    }
                }
                let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
                RunLoop.main.add(t, forMode: .common)
                self.timer = t
            }
        }
        shower = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func refresh() {
        guard isViewLoaded else { return }
        if progress.isCancelled {
            status.text = String(localized: "Canceling…")
            cancelButton.isEnabled = false
        } else {
            status.text = LoadProgress.statusText(phase: progress.phase, done: progress.bytesDone, total: progress.bytesTotal)
        }
        if let f = progress.fraction { bar.setProgress(Float(f), animated: false) }
    }

    @objc private func cancelTapped() {
        progress.cancel()
        refresh()
    }

    /// Takes the sheet down (if it was ever shown), then runs `then`.
    func close(then: @escaping () -> Void) {
        shower?.cancel()
        shower = nil
        timer?.invalidate()
        timer = nil
        // Asked for and not up yet, as when the file was read before the browser was ready at launch: going on now,
        // the editor was refused under a sheet that then came up and never left.
        if isPresented, !isUp, presentingViewController == nil {
            closeWhenUp = { [weak self] in if let self { self.takeDown(then) } else { then() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { [self] in takeCloseWhenUp()?() }
            return
        }
        takeDown(then)
    }

    private func takeCloseWhenUp() -> (() -> Void)? {
        defer { closeWhenUp = nil }
        return closeWhenUp
    }

    private func takeDown(_ then: @escaping () -> Void) {
        let shown = isPresented
        isPresented = false
        if shown, presentingViewController != nil {
            dismiss(animated: false, completion: then)
        } else {
            then()
        }
    }
}
