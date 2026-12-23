import UIKit
import UniformTypeIdentifiers
import CedricCore

/// One open zip and the extraction running from it, shared by the list of
/// each folder in it. Extracting writes to a temporary folder; the system's
/// own picker then moves the result to where the user says (and it asks
/// before it replaces anything).
@MainActor
final class ZipSession: NSObject, UIDocumentPickerDelegate {
    let url: URL
    private(set) var contents: ZipContents?
    private(set) var extraction: ZipExtraction?
    /// The temporary folder being filled, or offered in the picker.
    private(set) var work: URL?
    private var leftOut: (title: String, detail: String)?
    private weak var host: UIViewController?
    /// Tests: gets the extracted files in place of the system's picker.
    static var pickerForTests: (([URL]) -> Void)?
    /// The last failure, for the tests' messages.
    private(set) var lastProblem: String?

    init(url: URL) { self.url = url }

    func load(_ done: @escaping @MainActor (Result<ZipContents, any Error>) -> Void) {
        let url = url
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try ZipContents(url: url) }
            DispatchQueue.main.async {
                self.contents = try? result.get()
                done(result)
            }
        }
    }

    func cancel() { extraction?.cancel() }

    /// `nodes` nil: everything.
    func extract(_ nodes: [ZipNode]?, from host: UIViewController) {
        guard extraction == nil, work == nil, let contents else { return }
        self.host = host
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Extracted-\(UUID().uuidString)", isDirectory: true)
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) } catch {
            show(ZipText.failure(error))
            return
        }
        self.work = work
        let total = max(1, nodes?.reduce(0) { $0 &+ $1.size } ?? contents.size)
        let alert = UIAlertController(title: String(localized: "Extracting…"), message: "0%", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Stop"), style: .cancel) { [weak self] _ in self?.cancel() })
        // A quick one is over before there is anything to show. UIKit drops
        // a dismissal sent while an alert is still coming up, so a result
        // that arrives then waits for it.
        var isUp = false
        var early: Result<ZipExtractor.Result, any Error>?
        let close = { [self] (result: Result<ZipExtractor.Result, any Error>) in
            if alert.presentingViewController == nil { finish(result) } else { alert.dismiss(animated: false) { self.finish(result) } }
        }
        let job = ZipExtraction.start(ZipExtractor(contents, zip: nil), nodes: nodes,
                                      named: (url.lastPathComponent as NSString).deletingPathExtension, into: work,
                                      progress: { alert.message = "\(min(100, $0 * 100 / total))%" },
                                      done: { [self] result in
            extraction = nil
            if alert.presentingViewController != nil, !isUp { early = result } else { close(result) }
        })
        extraction = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak host] in
            guard let self, self.extraction === job, let host, host.viewIfLoaded?.window != nil else { return }
            host.present(alert, animated: false) {
                isUp = true
                if let early { close(early) }
            }
        }
    }

    private func finish(_ result: Result<ZipExtractor.Result, any Error>) {
        switch result {
        case .success(let r):
            leftOut = ZipText.leftOut(r.skipped)
            if let p = Self.pickerForTests { p(r.created); return }
            guard let host, host.viewIfLoaded?.window != nil else { done(); return }
            let picker = UIDocumentPickerViewController(forExporting: r.created, asCopy: false)
            picker.delegate = self
            host.present(picker, animated: true)
        case .failure(let error):
            lastProblem = "\(error)"
            done()
            show(ZipText.failure(error))
        }
    }

    /// The temporary folder goes; what was picked has been moved out of it.
    func done() {
        if let work { try? FileManager.default.removeItem(at: work) }
        work = nil
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        done()
        show(leftOut)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done() }

    private func show(_ text: (title: String, detail: String)?) {
        guard let text, let host, host.viewIfLoaded?.window != nil else { return }
        let a = UIAlertController(title: text.title, message: text.detail, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        host.present(a, animated: true)
    }
}

/// The files and folders in a zip, or in one folder of it: a folder opens
/// its own list, a file offers Extract.
@MainActor
final class ZipListController: UITableViewController {
    let session: ZipSession
    /// Nil at the top.
    private let folder: ZipNode?
    private(set) var nodes: [ZipNode] = []
    /// Why there is nothing to list.
    private(set) var problem: String?

    init(session: ZipSession, folder: ZipNode? = nil) {
        self.session = session
        self.folder = folder
        super.init(style: .plain)
        title = folder?.name
        nodes = folder?.children ?? []
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "viewer.zip.list"
        guard folder == nil else {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Extract"), primaryAction: UIAction { [weak self] _ in
                guard let self, let folder = self.folder else { return }
                self.session.extract([folder], from: self)
            })
            return
        }
        session.load { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let c):
                self.nodes = c.roots
                if c.roots.isEmpty { self.problem = String(localized: "This zip is empty.") }
            case .failure(let error): self.problem = ZipText.cantOpen(error, name: self.session.url.lastPathComponent)
            }
            if let problem = self.problem {
                var empty = UIContentUnavailableConfiguration.empty()
                empty.image = UIImage(systemName: "doc.zipper")
                empty.text = problem
                self.tableView.backgroundView = UIContentUnavailableView(configuration: empty)
                self.tableView.separatorStyle = .none
            }
            self.tableView.reloadData()
        }
    }

    func extractAll() {
        guard !nodes.isEmpty else { return }
        session.extract(nil, from: self)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { nodes.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard folder == nil, let c = session.contents, !nodes.isEmpty else { return nil }
        return ZipText.summary(files: c.fileCount, size: c.size)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "zip") ?? UITableViewCell(style: .default, reuseIdentifier: "zip")
        let node = nodes[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = node.name
        content.textProperties.numberOfLines = 2
        let size = ImageInfoText.fileSize(Int64(node.size))
        content.secondaryText = node.problem.map { "\(size), \(ZipText.note($0))" } ?? size
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = UIImage(systemName: node.isDirectory ? "folder" : node.problem == .encrypted ? "lock.doc" : "doc")
        cell.contentConfiguration = content
        cell.accessoryType = node.isDirectory ? .disclosureIndicator : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let node = nodes[indexPath.row]
        if node.isDirectory {
            navigationController?.pushViewController(ZipListController(session: session, folder: node), animated: true)
            return
        }
        let sheet = UIAlertController(title: node.name, message: node.problem.map(ZipText.note), preferredStyle: .actionSheet)
        if node.problem == nil {
            sheet.addAction(UIAlertAction(title: String(localized: "Extract…"), style: .default) { [self] _ in session.extract([node], from: self) })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView.cellForRow(at: indexPath) ?? tableView
        present(sheet, animated: true)
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let node = nodes[indexPath.row]
        guard node.problem == nil else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [UIAction(title: String(localized: "Extract…"), image: UIImage(systemName: "arrow.down.doc")) { _ in
                guard let self else { return }
                self.session.extract([node], from: self)
            }])
        })
    }
}
