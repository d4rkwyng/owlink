import UIKit
import CedricCore

/// Not valid UTF-8: Owlink read the file as an 8-bit encoding it guessed
/// (TextCodec.guessEightBit). A slim notice says so and offers Reopen with
/// Encoding… and Keep, as the Mac's encoding bar (0.5.4): a save would
/// otherwise lock in a wrong guess without a word. It doesn't block typing,
/// and the status bar says "Latin-1 (guessed)" until one is chosen.
final class EncodingNoticeBar: UIView {
    let label = UILabel()
    let reopenButton = UIButton(type: .system)
    let keepButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground.withAlphaComponent(0.97)
        layer.cornerRadius = 10
        layer.borderWidth = 1
        layer.borderColor = UIColor.separator.cgColor
        accessibilityIdentifier = "editor.encodingNotice"
        let icon = UIImageView(image: UIImage(systemName: "questionmark.circle"))
        icon.tintColor = .secondaryLabel
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.isAccessibilityElement = false
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        for (b, title, id) in [(reopenButton, EditorViewController.reopenWithEncodingTitle, "editor.encodingNotice.reopen"),
                               (keepButton, String(localized: "Keep"), "editor.encodingNotice.keep")] {
            b.setTitle(title, for: .normal)
            b.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
            b.titleLabel?.adjustsFontForContentSizeCategory = true
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.accessibilityIdentifier = id
        }
        reopenButton.showsMenuAsPrimaryAction = true
        let buttons = UIStackView(arrangedSubviews: [reopenButton, keepButton])
        buttons.spacing = 12
        let row = UIStackView(arrangedSubviews: [icon, label, buttons])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A narrow phone: the buttons go under the text.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if let row = subviews.first as? UIStackView {
            let narrow = traitCollection.horizontalSizeClass == .compact || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            row.axis = narrow ? .vertical : .horizontal
            row.alignment = narrow ? .leading : .center
        }
    }
}

extension EditorViewController {
    static var reopenWithEncodingTitle: String { String(localized: "Reopen with Encoding…") }

    /// The notice's text for the file's guessed encoding.
    var encodingNoticeText: String {
        String(localized: "This file isn’t valid UTF-8, so Owlink opened it as \(document.encoding.shortName) (a guess).")
    }

    /// Shows, updates or hides the notice for the document now (after
    /// every load: open, a reload after a change elsewhere, a reopen).
    func refreshEncodingNotice() {
        guard isViewLoaded else { return }
        guard document.encodingGuessed, !encodingNoticeKept else {
            encodingNotice?.isHidden = true
            return
        }
        let bar = encodingNotice ?? makeEncodingNotice()
        bar.label.text = encodingNoticeText
        bar.accessibilityLabel = encodingNoticeText
        bar.reopenButton.menu = reopenWithEncodingMenu(inline: true)
        if bar.isHidden {
            bar.isHidden = false
            UIAccessibility.post(notification: .announcement, argument: encodingNoticeText)
        }
    }

    private func makeEncodingNotice() -> EncodingNoticeBar {
        let bar = EncodingNoticeBar()
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.keepButton.addAction(UIAction { [weak self] _ in self?.keepGuessedEncoding() }, for: .primaryActionTriggered)
        // Under a failed save's strip, which matters more.
        view.insertSubview(bar, belowSubview: saveErrorBanner)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: g.topAnchor, constant: 6),
            bar.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -10),
        ])
        encodingNotice = bar
        return bar
    }

    /// Keep: the guessed encoding is the user's now (no longer "guessed").
    func keepGuessedEncoding() {
        document.encodingGuessed = false
        document.pickedEncoding = document.encoding
        encodingNoticeKept = true
        refreshEncodingNotice()
        updateStatus()
    }

    /// Reopen with Encoding…: in the notice, and in More › Encoding and
    /// Line Endings (it reads the file's bytes again, unlike Save As
    /// Encoding, which writes them differently).
    func reopenWithEncodingMenu(inline: Bool = false) -> UIMenu {
        let items = TextEncoding.allCases.map { e in
            let a = UIAction(title: e.displayName, state: e == document.encoding ? .on : .off) { [weak self] _ in
                self?.confirmReopen(with: e)
            }
            a.accessibilityIdentifier = "editor.reopenEncoding.\(e.rawValue)"
            return a
        }
        let title = inline ? String(localized: "Reopen with Encoding") : Self.reopenWithEncodingTitle
        let menu = UIMenu(title: title, image: inline ? nil : UIImage(systemName: "arrow.triangle.2.circlepath"), children: items)
        if !editGate.isEditable { for case let a as UIAction in menu.children where a.state != .on { a.attributes = .disabled } }
        return menu
    }

    /// More › Encoding and Line Endings › Reopen with Encoding…: one item
    /// that asks for the encoding (the encodings listed again in the same
    /// menu would repeat Save As Encoding's titles).
    func reopenWithEncodingAction() -> UIAction {
        let a = UIAction(title: Self.reopenWithEncodingTitle, image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
            self?.chooseReopenEncoding()
        }
        a.accessibilityIdentifier = "editor.menu.reopenEncoding"
        if !editGate.isEditable { a.attributes = .disabled }
        return a
    }

    func chooseReopenEncoding() {
        let sheet = UIAlertController(title: String(localized: "Reopen with Encoding"),
                                      message: String(localized: "Reads the file again as the encoding you pick."), preferredStyle: .actionSheet)
        for e in TextEncoding.allCases {
            let title = e == document.encoding ? "✓ " + e.displayName : e.displayName
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in self?.confirmReopen(with: e) })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(sheet, animated: true)
    }

    /// Unsaved changes are replaced by the file read again: asked first
    /// (Undo brings them back either way).
    func confirmReopen(with e: TextEncoding) {
        guard document.hasUnsavedChanges else { readAndReopen(with: e); return }
        let a = UIAlertController(title: String(localized: "Reopen “\(document.displayName)” as \(e.displayName)?"),
                                  message: String(localized: "The text is read again from the file, so your unsaved changes are replaced. You can undo this with Undo."),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        a.addAction(UIAlertAction(title: String(localized: "Reopen"), style: .destructive) { [weak self] _ in self?.readAndReopen(with: e) })
        present(a, animated: true)
    }

    /// How long Reopen waits for a file another app is writing.
    static let reopenReadTimeout: TimeInterval = 10

    /// Reads the file off the main thread, then `reopen(with:data:)`: a coordinated read waits for other apps'
    /// writes, and the editor froze until they were done (astra-13). Text typed meanwhile is never replaced.
    func readAndReopen(with e: TextEncoding, timeout: TimeInterval = EditorViewController.reopenReadTimeout,
                       done: ((Bool) -> Void)? = nil) {
        reopenRead?.cancel()
        let started = generation
        let coordinator = NSFileCoordinator(filePresenter: document)
        nonisolated(unsafe) let doc = document
        nonisolated(unsafe) let done = done
        let read = BoundedRead<Data>(timeout: timeout, onGiveUp: { coordinator.cancel() },
                                     work: { doc.bytesForReopen(coordinator: coordinator) }) { [weak self] outcome in
            MainActor.assumeIsolated {
                guard let self, !self.closing else { done?(false); return }
                var ok = false
                switch outcome {
                case .value(let data):
                    if self.generation == started {
                        ok = self.reopen(with: e, data: data)
                    } else {
                        self.toast(String(localized: "The text changed while the file was being read, so it wasn’t reopened. Try again."))
                    }
                case .failed: ok = self.reopen(with: e, data: nil)
                case .timedOut: self.toast(String(localized: "The file is busy in another app. Try again when that app is done with it."))
                case .cancelled: break
                }
                done?(ok)
            }
        }
        reopenRead = read
        read.start()
    }

    /// `data`, the file as it is on disk now (`bytesForReopen`), as `e`, as one
    /// undoable change of text, encoding and guess (the encoding is then
    /// the user's pick, not a guess; Undo brings the guess back). Nothing
    /// changes when the file can't be read or isn't valid in `e`.
    @discardableResult
    func reopen(with e: TextEncoding, data: Data?) -> Bool {
        guard let data else {
            toast(String(localized: "\(document.displayName) can’t be read as \(e.displayName)."))
            return false
        }
        // A binary property list is never text here (as on open); nothing changes.
        if PlistFile.isBinaryPlist(data.prefix(PlistFile.magic.count)) {
            toast(String(localized: "\(document.displayName) is a binary property list; it can’t be reopened as text."))
            return false
        }
        // `base`: a BOM is what the file has, not what was picked. Reading a file again never adds one.
        guard let decoded = TextCodec.decode(data, as: e.base) else {
            toast(String(localized: "\(document.displayName) can’t be read as \(e.displayName)."))
            return false
        }
        let textChanges = decoded.text != textView.text
        if textChanges { guard explicitChangeAllowed() else { return false } }
        let actionName = String(localized: "Reopen with Encoding")
        let change = FormatChange(from: .init(encoding: document.encoding, lineEnding: document.lineEnding,
                                              mixedLineEndings: document.mixedLineEndings),
                                  to: .init(encoding: decoded.encoding, lineEnding: decoded.lineEnding,
                                            mixedLineEndings: decoded.mixedLineEndings))
        // Undo leaves it: it counts only while the document has that encoding.
        document.pickedEncoding = decoded.encoding
        // Already this text, format and (no) guess: nothing to undo.
        if !textChanges, change.to == change.from, !document.encodingGuessed, encodingNoticeKept {
            updateStatus()
            return true
        }
        if textChanges {
            // Through the storage: the system's replace makes straight quotes curly.
            replaceDocumentVersion(text: decoded.text, format: change, lineBreaks: decoded.mixedLineEndings ? decoded.lineBreaks : nil,
                                   actionName: actionName, encodingGuess: (guessed: false, kept: true))
            return true
        }
        let um = textView.undoManager
        um?.beginUndoGrouping()
        if change.to != change.from { applyFormat(change, actionName: actionName) }
        setEncodingGuess(guessed: false, kept: true, actionName: actionName)
        um?.setActionName(actionName)
        um?.endUndoGrouping()
        updateStatus()
        return true
    }

    /// The guess state and its notice, undoably (part of Reopen's one step).
    private func setEncodingGuess(guessed: Bool, kept: Bool, actionName: String) {
        let old = (document.encodingGuessed, encodingNoticeKept)
        document.encodingGuessed = guessed
        encodingNoticeKept = kept
        textView.undoManager?.registerUndo(withTarget: self) {
            $0.setEncodingGuess(guessed: old.0, kept: old.1, actionName: actionName)
        }
        refreshEncodingNotice()
    }
}
