import UIKit
import PDFKit

/// The read-only PDF viewer inside `FileViewerController`: continuous
/// vertical pages, auto-scale, an optional thumbnail strip and a find bar.
/// There is no full-screen mode and no bar hiding, so the navigation bar's
/// Done is always reachable. Nothing here writes: no annotations, no save.
@MainActor
final class PDFViewerController: UIViewController, PDFDocumentDelegate, UISearchBarDelegate {
    let pdfView = PDFView()
    let thumbnailView = PDFThumbnailView()
    let searchBar = UISearchBar()
    let countLabel = UILabel()
    let previousButton = UIButton(type: .system)
    let nextButton = UIButton(type: .system)
    private let message = UILabel()
    private let findBar = UIStackView()
    private let content = UIStackView()

    private let url: URL
    private(set) var document: PDFDocument?
    /// Why the file isn't shown (unreadable, no pages, locked and refused), for tests and VoiceOver.
    private(set) var problem: String?
    private(set) var isLoading = true
    /// Every match of the current search, in page order.
    private(set) var matches: [PDFSelection] = []
    private(set) var currentMatch: Int?
    private(set) var isSearching = false
    private var query = ""
    var onChange: (() -> Void)?

    var isThumbnailsVisible: Bool { !thumbnailView.isHidden }
    var isFindBarVisible: Bool { !findBar.isHidden }

    private final class Box: @unchecked Sendable {
        let doc: PDFDocument?
        init(_ doc: PDFDocument?) { self.doc = doc }
    }

    init(url: URL) {
        self.url = url
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.autoScales = true
        pdfView.backgroundColor = .secondarySystemBackground
        pdfView.isInMarkupMode = false
        pdfView.accessibilityIdentifier = "viewer.pdf.view"
        pdfView.accessibilityLabel = String(localized: "PDF pages")

        thumbnailView.pdfView = pdfView
        thumbnailView.layoutMode = .vertical
        thumbnailView.thumbnailSize = CGSize(width: 64, height: 88)
        thumbnailView.backgroundColor = .secondarySystemBackground
        thumbnailView.isHidden = true
        thumbnailView.accessibilityIdentifier = "viewer.pdf.thumbnails"
        thumbnailView.accessibilityLabel = String(localized: "Page thumbnails")
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.widthAnchor.constraint(equalToConstant: 96).isActive = true

        searchBar.searchBarStyle = .minimal
        searchBar.placeholder = String(localized: "Find in document")
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.returnKeyType = .search
        searchBar.delegate = self
        searchBar.searchTextField.accessibilityIdentifier = "viewer.pdf.search"
        searchBar.searchTextField.accessibilityLabel = String(localized: "Find in document")
        searchBar.setContentHuggingPriority(.defaultLow, for: .horizontal)

        countLabel.font = .preferredFont(forTextStyle: .footnote)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = .secondaryLabel
        countLabel.accessibilityIdentifier = "viewer.pdf.search.count"
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        configure(previousButton, symbol: "chevron.up", label: String(localized: "Previous match"), id: "viewer.pdf.search.previous", action: #selector(previousTapped))
        configure(nextButton, symbol: "chevron.down", label: String(localized: "Next match"), id: "viewer.pdf.search.next", action: #selector(nextTapped))

        findBar.axis = .horizontal
        findBar.alignment = .center
        findBar.spacing = 4
        findBar.isLayoutMarginsRelativeArrangement = true
        findBar.layoutMargins = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        for v in [searchBar, countLabel, previousButton, nextButton] { findBar.addArrangedSubview(v) }
        findBar.isHidden = true

        let body = UIStackView(arrangedSubviews: [thumbnailView, pdfView])
        body.axis = .horizontal
        content.axis = .vertical
        content.addArrangedSubview(findBar)
        content.addArrangedSubview(body)
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)

        message.numberOfLines = 0
        message.textAlignment = .center
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = .secondaryLabel
        message.accessibilityIdentifier = "viewer.pdf.message"
        message.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(message)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            message.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        setMessage(String(localized: "Opening the PDF…"))
        load()
    }

    private func configure(_ b: UIButton, symbol: String, label: String, id: String, action: Selector) {
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.accessibilityLabel = label
        b.accessibilityIdentifier = id
        b.addTarget(self, action: action, for: .touchUpInside)
        b.isEnabled = false
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    private func setMessage(_ text: String?) {
        message.text = text
        message.isHidden = text == nil
        pdfView.isHidden = text != nil && document == nil
        if text != nil, document == nil { thumbnailView.isHidden = true }
    }

    // MARK: Loading

    /// Reads off the main thread through file coordination (which also makes
    /// iCloud download a placeholder), on a GCD queue, never on the
    /// cooperative pool. The viewer's security scope is held by its owner.
    private func load() {
        let url = url
        DispatchQueue.global(qos: .userInitiated).async {
            var doc: PDFDocument?
            var coordError: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
                doc = PDFDocument(url: readURL)
            }
            if coordError != nil { doc = PDFDocument(url: url) }
            let box = Box(doc)
            DispatchQueue.main.async { [weak self] in self?.loaded(box.doc) }
        }
    }

    private func loaded(_ doc: PDFDocument?) {
        isLoading = false
        guard let doc else {
            problem = String(localized: "“\(url.lastPathComponent)” couldn’t be read. If it’s in iCloud, open it once in Files so it downloads, then try again.")
            setMessage(problem)
            onChange?()
            return
        }
        if doc.isLocked { promptForPassword(doc, wrong: false); return }
        show(doc)
    }

    private func show(_ doc: PDFDocument) {
        guard doc.pageCount > 0 else {
            problem = String(localized: "“\(url.lastPathComponent)” has no pages.")
            setMessage(problem)
            onChange?()
            return
        }
        problem = nil
        lockedDoc = nil
        document = doc
        doc.delegate = self
        pdfView.document = doc
        pdfView.autoScales = true
        setMessage(nil)
        onChange?()
    }

    /// A locked PDF asks for its password; Cancel leaves a clear message instead.
    private func promptForPassword(_ doc: PDFDocument, wrong: Bool) {
        lockedDoc = doc
        let locked = String(localized: "“\(url.lastPathComponent)” is password protected. Choose Unlock in the More menu to enter the password.")
        problem = locked
        setMessage(locked)
        onChange?()
        let alert = UIAlertController(title: String(localized: "Password required"),
                                      message: wrong ? String(localized: "That password didn’t unlock the PDF. Try again.")
                                                     : String(localized: "Enter the password to open “\(url.lastPathComponent)”. The file isn’t changed."),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = String(localized: "Password")
            field.accessibilityIdentifier = "viewer.pdf.password"
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Unlock"), style: .default) { [weak self, weak alert] _ in
            self?.attemptUnlock(alert?.textFields?.first?.text ?? "")
        })
        if viewIfLoaded?.window != nil { present(alert, animated: true) }
    }

    /// Tries `password` on the locked document: shows it, or asks again.
    func attemptUnlock(_ password: String) {
        guard let doc = lockedDoc else { return }
        if doc.unlock(withPassword: password) { self.password = password; show(doc) } else { promptForPassword(doc, wrong: true) }
    }

    /// Lets the owner re-ask for a password after a cancel (the message offers it).
    func unlockAgain() {
        guard let doc = lockedDoc, doc.isLocked else { return }
        promptForPassword(doc, wrong: false)
    }
    private var lockedDoc: PDFDocument?
    /// What unlocked this file, for Open as Text, which reads its own copy. In memory only, gone with the viewer.
    private(set) var password: String?
    var isLocked: Bool { lockedDoc?.isLocked ?? false }

    // MARK: Thumbnails and find

    func toggleThumbnails() {
        guard document != nil else { return }
        thumbnailView.isHidden.toggle()
        onChange?()
    }

    func toggleFindBar() {
        guard document != nil else { return }
        findBar.isHidden.toggle()
        if findBar.isHidden {
            searchBar.resignFirstResponder()
            clearSearch()
        } else {
            searchBar.becomeFirstResponder()
        }
        onChange?()
    }

    /// Starts a case-insensitive search (asynchronous; PDFKit reports each
    /// match, then the end). An empty query clears the highlights.
    func search(_ text: String) {
        guard let document else { return }
        document.cancelFindString()
        matches = []
        currentMatch = nil
        pdfView.highlightedSelections = nil
        pdfView.clearSelection()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.query = query
        guard !query.isEmpty else {
            isSearching = false
            updateCount()
            return
        }
        isSearching = true
        updateCount()
        document.beginFindString(query, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    private func clearSearch() {
        searchBar.text = nil
        search("")
    }

    func goToNextMatch() { step(1) }
    func goToPreviousMatch() { step(-1) }
    @objc private func nextTapped() { goToNextMatch() }
    @objc private func previousTapped() { goToPreviousMatch() }

    private func step(_ delta: Int) {
        guard !matches.isEmpty else { return }
        let next = ((currentMatch ?? (delta > 0 ? -1 : 0)) + delta + matches.count) % matches.count
        select(next)
    }

    private func select(_ index: Int) {
        currentMatch = index
        let match = matches[index]
        pdfView.setCurrentSelection(match, animate: true)
        pdfView.go(to: match)
        updateCount()
    }

    private func updateCount() {
        let text: String
        if isSearching, matches.isEmpty { text = String(localized: "Searching…") }
        else if matches.isEmpty { text = query.isEmpty ? "" : String(localized: "No matches") }
        else { text = String(localized: "\((currentMatch ?? 0) + 1) of \(matches.count)") }
        countLabel.text = text
        countLabel.accessibilityLabel = text
        let enabled = matches.count > 1
        previousButton.isEnabled = enabled
        nextButton.isEnabled = enabled
    }

    /// Stops a running find. Called when the viewer is left, so no match
    /// or end-of-find callback arrives for a viewer that is going away.
    func cancelSearch() {
        document?.cancelFindString()
        isSearching = false
    }

    private final class SelectionBox: @unchecked Sendable {
        let selection: PDFSelection
        init(_ selection: PDFSelection) { self.selection = selection }
    }

    /// PDFKit doesn't document which thread delivers its find callbacks.
    /// On main (what iOS does today) they run in place, keeping match order;
    /// from any other thread they hop to the main queue (serial, so order
    /// holds there too) instead of trapping in `assumeIsolated`.
    nonisolated private func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(body) }
        }
    }

    // PDFDocumentDelegate, while a find runs.
    nonisolated func didMatchString(_ instance: PDFSelection) {
        let box = SelectionBox(instance)
        onMain { [weak self] in
            guard let self, self.isSearching else { return }
            box.selection.color = .systemYellow
            self.matches.append(box.selection)
            self.pdfView.highlightedSelections = self.matches
            if self.currentMatch == nil { self.select(0) } else { self.updateCount() }
        }
    }

    nonisolated func documentDidEndDocumentFind(_ notification: Notification) {
        onMain { [weak self] in
            guard let self else { return }
            self.isSearching = false
            self.updateCount()
            self.onChange?()
        }
    }

    // UISearchBarDelegate
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { search(searchText) }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        if matches.isEmpty { search(searchBar.text ?? "") } else { goToNextMatch() }
    }
}
