import UIKit
import CedricCore

/// More › Check for Private Info…: the Mac panel's list. A tap shows a finding in the text, Hide puts a placeholder
/// in its place. The text is looked at on this device, off the main thread. No AI, nothing sent anywhere.
final class PrivateInfoViewController: UITableViewController {
    private weak var editor: EditorViewController?
    private(set) var report: PrivateInfo.Report?
    /// The check under way; nil when the list is up to date.
    private(set) var checking: Task<Void, Never>?
    private let hideAll = UIBarButtonItem(title: String(localized: "Hide All"))

    init(editor: EditorViewController) {
        self.editor = editor
        super.init(style: .insetGrouped)
        title = String(localized: "Private Info")
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { checking?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "tools.privateInfo"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Done"), style: .done, target: self, action: #selector(done))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "tools.done"
        hideAll.target = self
        hideAll.action = #selector(hideAllTapped)
        hideAll.accessibilityIdentifier = "tools.privateInfo.hideAll"
        navigationItem.leftBarButtonItem = hideAll
        check()
    }

    func check() {
        checking?.cancel()
        guard let editor else { return }
        let text = editor.textView.textStorage.string, language = editor.document.language.language
        checking = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                PrivateInfo.check(text, language: language, cancelled: { Task.isCancelled })
            }
            let r = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, let r, !Task.isCancelled else { return }
            self.checking = nil
            self.report = r
            self.update()
        }
        update()
    }

    private func update() {
        hideAll.isEnabled = checking == nil && report?.findings.contains(where: \.safeForAll) == true
        tableView.reloadData()
    }

    // MARK: Hiding

    @objc private func hideAllTapped() { hide(report?.findings.filter(\.safeForAll) ?? []) }

    /// One undo step. What changed since the check stays as it is, and the list is made again.
    func hide(_ findings: [OwlChecks.Finding]) {
        guard checking == nil, let editor, !findings.isEmpty, editor.explicitChangeAllowed() else { return }
        let ns = editor.textView.textStorage.string as NSString
        let edits = findings.compactMap { f -> (range: NSRange, replacement: String)? in
            guard let range = f.range, let replacement = f.replacement, OwlChecks.stillMatches(f, in: ns) else { return nil }
            return (range, replacement)
        }
        if let first = edits.first {
            let caret = NSRange(location: first.range.location + (first.replacement as NSString).length, length: 0)
            _ = editor.applyTextEdits(edits, selection: caret, actionName: String(localized: "Hide Private Info"))
        }
        check()
    }

    // MARK: The list

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { report?.findings.count ?? 0 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        checking != nil ? String(localized: "Checking…") : report?.summary
    }

    override func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        // A sentence, not a heading in capitals.
        (view as? UITableViewHeaderFooterView)?.textLabel?.text = self.tableView(tableView, titleForHeaderInSection: section)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "finding") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "finding")
        guard let findings = report?.findings, indexPath.row < findings.count else { return cell }
        let f = findings[indexPath.row]
        cell.textLabel?.text = f.message
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = String(localized: "Line \(f.line)")
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessibilityIdentifier = "tools.privateInfo.\(indexPath.row)"
        let hide = UIButton(configuration: .gray(), primaryAction: UIAction(title: String(localized: "Hide")) { [weak self] _ in self?.hide([f]) })
        hide.accessibilityLabel = String(localized: "Hide \(f.message)")
        hide.isEnabled = checking == nil
        hide.sizeToFit()
        cell.accessoryView = hide
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let editor, let findings = report?.findings, indexPath.row < findings.count else { return }
        let f = findings[indexPath.row]
        guard OwlChecks.stillMatches(f, in: editor.textView.textStorage.string as NSString), let range = f.range else { check(); return }
        dismiss(animated: true) {
            editor.revealLine(f.line)
            editor.textView.selectedRange = range
            editor.revealRange(range)
        }
    }

    @objc private func done() { dismiss(animated: true) }
}
