import CedricCore
import CryptoKit
import UIKit

/// What was said in a recording, beside it on iPad and on a screen of its own
/// on iPhone: each paragraph under who says it and when, and Save….
final class TranscriptView: UIView, UITextViewDelegate {
    struct Actions {
        var save: () -> Void = {}
        /// Finds who speaks, or stops that.
        var speakers: () -> Void = {}
        /// Asks for a speaker's name.
        var rename: (Int) -> Void = { _ in }
    }

    private let actions: Actions
    /// "Speaker Names", or how far that is. Hidden once the speakers are known.
    let speakersButton = UIButton(type: .system)
    let noteLabel = UILabel()
    let textView = UITextView()
    let saveButton = UIButton(type: .system)
    private let edge = UIView()

    init(_ transcript: Transcript, note: String? = nil, actions: Actions) {
        self.actions = actions
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        accessibilityIdentifier = "viewer.transcript"
        let title = UILabel()
        title.text = String(localized: "Transcript")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        saveButton.setTitle(String(localized: "Save…"), for: .normal)
        saveButton.addAction(UIAction { _ in actions.save() }, for: .touchUpInside)
        saveButton.accessibilityIdentifier = "viewer.transcript.save"
        speakersButton.addAction(UIAction { _ in actions.speakers() }, for: .touchUpInside)
        speakersButton.accessibilityIdentifier = "viewer.transcript.speakers"
        for b in [speakersButton, saveButton] {
            b.titleLabel?.adjustsFontForContentSizeCategory = true
            b.titleLabel?.font = .preferredFont(forTextStyle: .body)
            b.setContentHuggingPriority(.required, for: .horizontal)
        }
        noteLabel.text = note
        noteLabel.isHidden = note == nil
        noteLabel.numberOfLines = 0
        noteLabel.font = .preferredFont(forTextStyle: .footnote)
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = .secondaryLabel
        textView.delegate = self
        textView.isEditable = false
        textView.backgroundColor = .clear
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: note == nil ? 4 : 14, left: 15, bottom: 20, right: 15)
        let row = UIStackView(arrangedSubviews: [title, speakersButton, saveButton])
        row.alignment = .center
        row.spacing = 16
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let header = UIStackView(arrangedSubviews: [row, noteLabel])
        header.axis = .vertical
        show(transcript)
        for v in [header, textView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        edge.backgroundColor = .separator
        addSubview(edge)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -20),
            textView.topAnchor.constraint(equalTo: header.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        edge.frame = CGRect(x: bounds.maxX - 0.5, y: 0, width: 0.5, height: bounds.height)
    }

    /// `finding`: how far finding the speakers is, while that runs.
    func show(_ transcript: Transcript, finding: String? = nil) {
        let text = Self.styled(transcript)
        if textView.attributedText != text { textView.attributedText = text }
        speakersButton.isHidden = transcript.speakers != nil
        speakersButton.setTitle(finding ?? String(localized: "Speaker Names"), for: .normal)
        speakersButton.accessibilityHint = finding == nil ? nil : String(localized: "Stops it")
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content, url.scheme == Self.link, let speaker = Int(url.lastPathComponent) else { return defaultAction }
        return UIAction { [actions] _ in actions.rename(speaker) }
    }

    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? { nil }

    static let link = "owlink-speaker"

    private static func styled(_ transcript: Transcript) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let gap = NSMutableParagraphStyle()
        gap.paragraphSpacing = 14
        for line in transcript.lines {
            let time = line.start.flatMap(MediaInfoText.duration)
            if let name = transcript.speaker(of: line), let speaker = line.speaker, let url = URL(string: "\(link):/\(speaker)") {
                let font = UIFont.preferredFont(forTextStyle: .footnote)
                let bold = font.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? font
                out.append(NSAttributedString(string: name, attributes: [.font: bold, .link: url]))
                out.append(NSAttributedString(string: time == nil ? "\n" : "  ", attributes: [.font: font]))
            }
            if let time {
                out.append(NSAttributedString(string: time + "\n", attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.secondaryLabel]))
            }
            out.append(NSAttributedString(string: line.text + "\n", attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label, .paragraphStyle: gap]))
        }
        return out
    }
}

/// The transcript on its own screen, where there is no room beside the recording.
final class TranscriptScreen: UIViewController {
    let transcriptView: TranscriptView

    init(_ transcript: Transcript, title: String, actions: TranscriptView.Actions) {
        transcriptView = TranscriptView(transcript, note: String(localized: "Transcribed from speech, may contain errors."), actions: actions)
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() { view = transcriptView }
}

/// Transcripts not saved to a file yet, so that one outlives the app: found
/// again when its recording is opened, and gone once it is saved or discarded.
enum TranscriptStore {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Transcripts", isDirectory: true)
    }

    /// By the recording's name, size and date: its path changes when the app is updated.
    private static func file(for recording: URL) -> URL? {
        guard let v = try? recording.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = v.fileSize else { return nil }
        let key = "\(recording.lastPathComponent)|\(size)|\(Int(v.contentModificationDate?.timeIntervalSince1970 ?? 0))"
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".json")
    }

    /// False when it couldn't be written.
    @discardableResult
    static func keep(_ transcript: Transcript, for recording: URL) -> Bool {
        guard let file = file(for: recording), let data = try? JSONEncoder().encode(transcript) else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    static func kept(for recording: URL) -> Transcript? {
        file(for: recording).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Transcript.self, from: $0) }
    }

    static func remove(for recording: URL) {
        if let file = file(for: recording) { try? FileManager.default.removeItem(at: file) }
    }
}
