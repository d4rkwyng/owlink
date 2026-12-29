import CedricCore
import CryptoKit
import UIKit

/// What was said in a recording, beside it on iPad: each paragraph under the
/// time it starts at, and Save….
final class TranscriptView: UIView {
    let textView = UITextView()
    let saveButton = UIButton(type: .system)
    private let edge = UIView()

    init(_ transcript: Transcript, save: @escaping () -> Void) {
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
        saveButton.addAction(UIAction { _ in save() }, for: .touchUpInside)
        saveButton.accessibilityIdentifier = "viewer.transcript.save"
        textView.isEditable = false
        textView.backgroundColor = .clear
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 4, left: 15, bottom: 20, right: 15)
        textView.attributedText = Self.styled(transcript)
        let header = UIStackView(arrangedSubviews: [title, saveButton])
        header.alignment = .center
        for v in [header, textView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        edge.backgroundColor = .separator
        addSubview(edge)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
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

    private static func styled(_ transcript: Transcript) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let gap = NSMutableParagraphStyle()
        gap.paragraphSpacing = 14
        for line in transcript.lines {
            if let time = line.start.flatMap(MediaInfoText.duration) {
                out.append(NSAttributedString(string: time + "\n", attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.secondaryLabel]))
            }
            out.append(NSAttributedString(string: line.text + "\n", attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label, .paragraphStyle: gap]))
        }
        return out
    }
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
