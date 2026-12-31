import AVFoundation
import UIKit
import QuickLook
import PDFKit
import CedricAI
import CedricCore

/// A security-scoped URL's access, started once and stopped once: when the
/// viewer that needs it goes away (or at `stop()`), whichever comes first.
final class SecurityScope {
    private let url: URL
    private var started: Bool

    init(_ url: URL) {
        self.url = url
        started = url.startAccessingSecurityScopedResource()
    }

    func stop() {
        guard started else { return }
        started = false
        url.stopAccessingSecurityScopedResource()
    }

    deinit { if started { url.stopAccessingSecurityScopedResource() } }
}

/// Routes a picked file the way the Mac does (`ViewerPlan`, built on
/// `DocumentKind` and `OfficeFormat`): a PDF, an image, an Office or iWork
/// document or a certificate to the read-only viewer, an `.xlsx` to the
/// sheet grid; anything else is `false` and goes to the editor, whose
/// binary-file check then applies to genuinely unknown binaries only.
@MainActor
enum FileViewer {
    /// Tests: each plan, as it was decided.
    static var planForTests: ((URL, ViewerPlan) -> Void)?

    /// Reads the file's first bytes (never writes), then presents the
    /// viewer over `presenter` and calls `done(true)`, or calls `done(false)`
    /// for the editor. The file's security scope is held for the viewer's
    /// life, and released here when the editor takes over.
    /// `openText` runs when the user picks Open as Text for a file that is
    /// text itself (a text STL), with the viewer gone: the editor opens it.
    static func present(_ url: URL, over presenter: UIViewController, window: String = "main", reopening: Bool = false, openText: @escaping () -> Void = {},
                        done: @escaping (Bool) -> Void) {
        let scope = SecurityScope(url)
        DispatchQueue.global(qos: .userInitiated).async {
            let plan = ViewerPlan.plan(url: url)
            DispatchQueue.main.async {
                planForTests?(url, plan)
                guard plan.primary != .editor else {
                    scope.stop()
                    done(false)
                    return
                }
                let viewer = FileViewerController(url: url, plan: plan, scope: scope)
                viewer.onOpenText = openText
                viewer.windowID = window
                let nav = UINavigationController(rootViewController: viewer)
                nav.modalPresentationStyle = .fullScreen
                viewer.keepForNextLaunch(reopening: reopening)
                presenter.present(nav, animated: true)
                done(true)
            }
        }
    }
}

/// A read-only viewer for what the editor can't edit: Owlink's PDFKit viewer
/// for PDFs, Quick Look for images, audio, video and Office / iWork documents, and for an `.xlsx` one sheet at a time
/// as the CSV grid, converted by `XLSXWorkbook` and marked as such, with a tab for each sheet. Nothing
/// here writes to the file: Quick Look's editing is off, the grid and the
/// text are in memory, and "Open as Text" shows text in a read-only view.
@MainActor
final class FileViewerController: UIViewController, QLPreviewControllerDataSource, QLPreviewControllerDelegate, UIDocumentPickerDelegate {
    let url: URL
    let plan: ViewerPlan
    private let scope: SecurityScope
    private(set) var quickLook: QLPreviewController?
    /// The Quick Look "Open in Quick Look" put over the sheet grid.
    private(set) var presentedQuickLook: QLPreviewController?
    private(set) var grid: CSVPreviewController?
    /// The workbook in the grid, once it is open, and which sheet is shown.
    private(set) var workbook: XLSXWorkbook?
    /// The file as it was when its sheets were read.
    private var workbookStamp: DiskStamp?
    private(set) var sheetIndex = 0
    private var sheetRead: DispatchWorkItem?
    /// Counts the reads: what an earlier one brings back is dropped, or the old workbook's cells came up under the new
    /// one (hunt30-27).
    private var sheetReads = 0
    /// The first read of the workbook shown: one before it read an older version.
    private var workbookReadsFrom = 0
    static let sheetQueue = DispatchQueue(label: "owlink.sheet-read", qos: .userInitiated)
    /// The sheets' tabs, for a workbook with more than one.
    private(set) var sheetTabs: SheetTabBar?
    private var gridBottom: NSLayoutConstraint?
    /// Owlink's own PDFKit viewer, for a PDF (never Quick Look's full screen).
    private(set) var pdfViewer: PDFViewerController?
    /// A zip's contents, with Extract.
    private(set) var zip: ZipListController?
    /// The 3D viewer, for an STL or 3MF.
    private(set) var modelViewer: ModelViewController?
    var onOpenText: () -> Void = {}
    let banner = UILabel()
    /// Why the sheet or the text couldn't be read (tests, VoiceOver).
    private(set) var failure: String?
    /// Set when the file went past `OfficeLimits` (or has a DTD): the
    /// viewer said "too large to preview" and offered Quick Look.
    private(set) var tooLarge: OfficeLimitError?
    private(set) var isExtracting = false

    init(url: URL, plan: ViewerPlan, scope: SecurityScope) {
        self.url = url
        self.plan = plan
        self.scope = scope
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// "Excel spreadsheet", "PDF document", "Image"…
    var kindName: String {
        switch plan.kind {
        case .pdf: return String(localized: "PDF document")
        case .image: return String(localized: "Image")
        case .certificate: return String(localized: "Certificate")
        case .archive: return String(localized: "Zip")
        case .media: return String(localized: "Audio or video")
        case .model: return String(localized: "3D model")
        case .text: return String(localized: "Document")
        case .office:
            switch plan.office {
            case .word: return String(localized: "Word document")
            case .spreadsheet: return String(localized: "Excel spreadsheet")
            case .presentation: return String(localized: "PowerPoint presentation")
            case .pages: return String(localized: "Pages document")
            case .numbers: return String(localized: "Numbers spreadsheet")
            case .keynote: return String(localized: "Keynote presentation")
            case .rtfd: return String(localized: "RTFD document")
            case nil: return String(localized: "Document")
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = url.lastPathComponent
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "viewer.root"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.done() })
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "viewer.done"
        navigationItem.largeTitleDisplayMode = .never
        updateMenu()
        switch plan.primary {
        case .sheetGrid: showSheet()
        case .archive: showZip()
        case .model: showModel()
        default:
            if plan.isPDF { showPDF() } else { showQuickLook() }
        }
        if plan.canTranscribe, let kept = TranscriptStore.kept(for: url) { showTranscript(kept) }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        applyTheme()
    }

    /// Stops the file access once the viewer is gone; then runs `then`.
    func close(_ then: (() -> Void)? = nil) {
        leave()
        recognition.cancel()
        speakerSearch.cancel()
        pdfViewer?.cancelSearch()
        zip?.session.cancel()
        modelViewer?.cancel()
        // iOS 26: Quick Look can still be presenting when the viewer is
        // closed (its presentation runs past the first moments on screen).
        // Dismissing the viewer then tears Quick Look down mid-transition,
        // and Quick Look aborts ("Trying to dismiss the presentation
        // controller while transitioning already", then an assertion in
        // _morphPreviewFromCurrentState). Let Quick Look go first, then
        // close the viewer.
        if let ql = presentedQuickLook, ql.presentingViewController != nil {
            ql.dismiss(animated: false) { [weak self, scope] in
                guard let self else { scope.stop(); then?(); return }
                self.dismiss(animated: true) { [scope] in scope.stop(); then?() }
            }
            return
        }
        dismiss(animated: true) { [scope] in scope.stop(); then?() }
    }

    /// Leaving the viewer (popped, or its sheet dismissed) stops a running
    /// scan recognition (it would otherwise run on for up to 200 pages) and
    /// a running PDF find.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            leave()
            recognition.cancel()
            speakerSearch.cancel()
            pdfViewer?.cancelSearch()
        }
    }

    // MARK: Reopening at launch

    /// How long a file reopened at launch must have been up before the next launch reopens it again.
    static var reopenedLongEnough: TimeInterval = 3
    private var left = false
    /// The window it is in (its session's identifier).
    fileprivate(set) var windowID = "main"

    /// Reopened at the next launch until the viewer is left, as a document in the editor is (astra-226). One that
    /// launch itself reopened is off the record until it has been up for a moment: a file that brings the app down
    /// as it is shown is then not opened at every launch.
    func keepForNextLaunch(reopening: Bool) {
        guard reopening else { WindowDocuments.remember(url, in: windowID); return }
        WindowDocuments.forget(url, in: windowID)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reopenedLongEnough) { [weak self] in
            guard let self, !self.left else { return }
            WindowDocuments.remember(self.url, in: self.windowID)
        }
    }

    private func leave() {
        guard !left else { return }
        left = true
        WindowDocuments.forget(url, in: windowID)
    }

    // MARK: Menu

    /// The same menu for every viewer: Open as Text where there is text,
    /// Open in Quick Look (its own full-screen viewer) and Share. A PDF shown
    /// in the PDFKit viewer has no Open in Quick Look (it only comes back if
    /// the PDF couldn't be shown), and a locked one offers Unlock.
    private func updateMenu() {
        var items: [UIMenuElement] = []
        if plan.canOpenAsText {
            items.append(UIAction(title: String(localized: "Open as Text"), image: UIImage(systemName: "text.alignleft"),
                                  attributes: isExtracting ? .disabled : []) { [weak self] _ in self?.openAsText() })
        }
        if plan.canTranscribe {
            if transcript != nil {
                if !hasRoomForDetails {
                    items.append(UIAction(title: String(localized: "Show Transcript"), image: UIImage(systemName: "text.bubble")) { [weak self] _ in self?.pushTranscript() })
                }
                items.append(UIAction(title: String(localized: "Save Transcript…"), image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.saveTranscript() })
            }
            items.append(UIAction(title: transcript == nil ? String(localized: "Transcribe to Text") : String(localized: "Transcribe Again"),
                                  image: UIImage(systemName: "waveform"), attributes: isExtracting || speakerSearch.isRunning ? .disabled : []) { [weak self] _ in
                self?.askAboutTranscript(String(localized: "Transcribing again replaces it."), without: String(localized: "Replace")) { self?.transcribe() }
            })
        }
        if let pdf = pdfViewer, pdf.isLocked {
            items.append(UIAction(title: String(localized: "Unlock…"), image: UIImage(systemName: "lock.open")) { [weak self] _ in
                self?.pdfViewer?.unlockAgain()
            })
        }
        // Quick Look on iOS shows neither STL nor 3MF, and a zip has its own list.
        if plan.primary != .model, plan.primary != .archive, pdfViewer == nil || (pdfViewer?.problem != nil && pdfViewer?.isLocked == false) {
            items.append(UIAction(title: String(localized: "Open in Quick Look"), image: UIImage(systemName: "eye")) { [weak self] _ in
                self?.presentQuickLook()
            })
        }
        // In the menu wherever it can have an effect: an iPad's window can be narrow for now.
        if fileDetails != nil, UIDevice.current.userInterfaceIdiom == .pad {
            items.append(UIAction(title: Self.showsFileDetails ? String(localized: "Hide File Details") : String(localized: "Show File Details"),
                                  image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.toggleFileDetails() })
        }
        items.append(UIAction(title: String(localized: "Share"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.share()
        })
        if plan.primary == .archive {
            items.insert(UIAction(title: String(localized: "Extract All…"), image: UIImage(systemName: "arrow.down.doc")) { [weak self] _ in
                self?.zip?.extractAll()
            }, at: 0)
        }
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: items))
        more.accessibilityLabel = String(localized: "More")
        more.accessibilityIdentifier = "viewer.more"
        var right = [more]
        if let pdf = pdfViewer, pdf.document != nil {
            let search = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak self] _ in self?.pdfViewer?.toggleFindBar() })
            search.accessibilityLabel = String(localized: "Find in document")
            search.accessibilityIdentifier = "viewer.pdf.search.toggle"
            search.isSelected = pdf.isFindBarVisible
            let thumbs = UIBarButtonItem(image: UIImage(systemName: "rectangle.grid.1x2"), primaryAction: UIAction { [weak self] _ in self?.pdfViewer?.toggleThumbnails() })
            thumbs.accessibilityLabel = pdf.isThumbnailsVisible ? String(localized: "Hide page thumbnails") : String(localized: "Show page thumbnails")
            thumbs.accessibilityIdentifier = "viewer.pdf.thumbnails.toggle"
            thumbs.isSelected = pdf.isThumbnailsVisible
            right += [thumbs, search]
        }
        navigationItem.rightBarButtonItems = right
    }

    // MARK: 3D model

    private func showModel() {
        let model = ModelViewController(url: url)
        addChild(model)
        model.view.frame = view.bounds
        model.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(model.view)
        model.didMove(toParent: self)
        modelViewer = model
        model.onDetails = { [weak self] rows in self?.showFileDetails(rows) }
    }

    // MARK: PDF

    private func showPDF() {
        let pdf = PDFViewerController(url: url)
        pdf.onChange = { [weak self] in self?.updateMenu() }
        addChild(pdf)
        pdf.view.frame = view.bounds
        pdf.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pdf.view)
        pdf.didMove(toParent: self)
        pdfViewer = pdf
        updateMenu()
    }

    // MARK: Zip

    private func showZip() {
        let list = ZipListController(session: ZipSession(url: url))
        addChild(list)
        list.view.frame = view.bounds
        list.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(list.view)
        list.didMove(toParent: self)
        zip = list
    }

    /// The share sheet, with the file itself (never a changed copy).
    /// Share sends the file as it is now. If that is no longer the workbook on screen, it is shown first, and Share is
    /// for the user to press again (astra-178).
    func share() {
        guard let known = workbookStamp else { presentShare(); return }
        let url = url
        Task { [weak self] in
            let now = await Task.detached(priority: .userInitiated) { DiskStamp.of(url) }.value
            guard let self else { return }
            if DiskStamp.changed(known: known, current: now) { self.showChangedWorkbook() } else { self.presentShare() }
        }
    }

    func showChangedWorkbook() {
        workbookReadsFrom = sheetReads + 1
        workbook = nil
        workbookStamp = nil
        sheetTabs?.removeFromSuperview()
        sheetTabs = nil
        gridBottom?.isActive = true
        sheetIndex = 0
        failure = nil
        tooLarge = nil
        grid?.clear()
        grid?.view.isHidden = false
        readSheet()
        let a = UIAlertController(title: String(localized: "This file has changed"),
                                  message: String(localized: "Another app changed “\(url.lastPathComponent)” after you opened it. This is the new version. To send it, tap Share again."),
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController { top = next }
        top.present(a, animated: true)
    }

    private(set) var sharesForTests = 0
    private func presentShare() {
        sharesForTests += 1
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController { top = next }
        top.present(sheet, animated: true)
    }

    // MARK: Quick Look

    private func showQuickLook() {
        let ql = QLPreviewController()
        ql.dataSource = self
        ql.delegate = self
        addChild(ql)
        ql.view.frame = view.bounds
        ql.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(ql.view)
        ql.didMove(toParent: self)
        quickLook = ql
        if plan.kind == .media || plan.kind == .image { readFileDetails() }
    }

    // MARK: File details

    /// Codec, size, tags, camera: at the left of a sound, movie, image or 3D
    /// model where there is room (iPad).
    private(set) var fileDetails: FileDetailsView?
    /// Whether the details are wanted; the ••• menu changes it for every viewer.
    static var showsFileDetails: Bool {
        get { UserDefaults.standard.object(forKey: "showFileDetails") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showFileDetails") }
    }

    private func readFileDetails() {
        let url = url, kind = plan.kind
        Task { [weak self] in
            let rows = await Self.fileDetailRows(url, kind)
            self?.showFileDetails(rows)
        }
    }

    private func showFileDetails(_ rows: [FileDetailRow]) {
        guard !rows.isEmpty, fileDetails == nil else { return }
        let details = FileDetailsView(rows: rows)
        view.addSubview(details)
        fileDetails = details
        placeFileDetails()
        updateMenu()
    }

    nonisolated private static func fileDetailRows(_ url: URL, _ kind: DocumentKind) async -> [FileDetailRow] {
        if kind == .image { return ImageDetails.read(url) ?? [] }
        let handle = try? FileHandle(forReadingFrom: url)
        let prefix = (try? handle?.read(upToCount: DocumentKind.prefixLength)) ?? Data()
        try? handle?.close()
        let named = MediaFormat.forExtension(url.lastPathComponent)
        guard let format = MediaFormat.detect(prefix) ?? named else { return [] }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        if !format.isSoundOnly {
            let asset = AVURLAsset(url: url, options: format == named ? nil : [AVURLAssetOverrideMIMETypeKey: format.mimeType])
            let seconds = (try? await asset.load(.duration))?.seconds
            if let picture = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, turn, rate, data, formats) = try? await picture.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions) {
                let shown = size.applying(turn)
                var d = VideoDetails(width: Int(abs(shown.width)), height: Int(abs(shown.height)))
                d.setPicture(formats.first, frameRate: Double(rate), bitRate: Double(data))
                if let sound = try? await asset.loadTracks(withMediaType: .audio).first {
                    d.setSound((try? await sound.load(.formatDescriptions))?.first)
                }
                return d.rows(format: format, seconds: seconds, fileBytes: bytes)
            }
        }
        guard let details = AudioDetails.read(url, format: format) else { return [] }
        return details.rows(format: format, seconds: details.seconds, fileBytes: bytes)
    }

    private var hasRoomForDetails: Bool {
        traitCollection.horizontalSizeClass == .regular && view.bounds.width >= FileDetailsView.minimumViewerWidth
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeFileDetails()
    }

    private func placeFileDetails() {
        guard fileDetails != nil || transcriptView != nil, let content = quickLook?.view ?? modelViewer?.view else { return }
        let safe = view.safeAreaInsets, bounds = view.bounds
        let shown = fileDetails != nil && hasRoomForDetails && Self.showsFileDetails
        let hasTranscript = transcriptView != nil && hasRoomForDetails
        fileDetails?.isHidden = !shown
        transcriptView?.isHidden = !hasTranscript
        // Text needs more room than the details, which are then at most half the height.
        let width = hasTranscript ? min(max(FileDetailsView.width, (bounds.width * 0.4).rounded()), 420) : FileDetailsView.width
        let left = shown || hasTranscript ? safe.left + width : 0
        let height = bounds.height - safe.top
        let above = !shown ? 0 : hasTranscript ? min(fileDetails?.fittingHeight(width: width) ?? 0, max(height / 2, height - 240).rounded()) : height
        fileDetails?.frame = CGRect(x: safe.left, y: safe.top, width: width, height: above)
        transcriptView?.frame = CGRect(x: safe.left, y: safe.top + above, width: width, height: height - above)
        let rest = CGRect(x: left, y: 0, width: bounds.width - left, height: bounds.height)
        if content.frame != rest { content.frame = rest }
    }

    func toggleFileDetails() {
        Self.showsFileDetails.toggle()
        placeFileDetails()
        updateMenu()
    }

    /// The sheet's "Open in Quick Look": over the grid, with its own Done.
    func presentQuickLook() {
        // One at a time.
        guard presentedQuickLook?.presentingViewController == nil else { return }
        let ql = QLPreviewController()
        ql.dataSource = self
        ql.delegate = self
        presentedQuickLook = ql
        // From the front-most controller of the stack (the navigation
        // controller, or an alert that is up), not from this child of it:
        // UIKit presents from an ancestor anyway, and a presentation over
        // something already presented from here is refused.
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController { top = next }
        top.present(ql, animated: true)
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }

    /// Never offer markup or editing: the file stays as it is.
    func previewController(_ controller: QLPreviewController, editingModeFor previewItem: any QLPreviewItem) -> QLPreviewItemEditingMode { .disabled }

    // MARK: Sheet

    private func showSheet() {
        banner.font = .preferredFont(forTextStyle: .footnote)
        banner.adjustsFontForContentSizeCategory = true
        banner.numberOfLines = 0
        banner.textColor = .secondaryLabel
        banner.accessibilityIdentifier = "viewer.sheet.note"
        banner.translatesAutoresizingMaskIntoConstraints = false
        // The banner is as tall as its text and no taller: without these the
        // grid below it (no height of its own) and the banner shared the
        // spare height, and the banner won.
        banner.setContentHuggingPriority(.required, for: .vertical)
        banner.setContentCompressionResistancePriority(.required, for: .vertical)
        view.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            banner.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            banner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
        ])
        let grid = CSVPreviewController()
        addChild(grid)
        grid.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(grid.view)
        let bottom = grid.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        gridBottom = bottom
        NSLayoutConstraint.activate([
            grid.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grid.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grid.view.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 6),
            bottom,
        ])
        grid.didMove(toParent: self)
        self.grid = grid
        applyTheme()
        readSheet()
    }

    /// Another sheet of the workbook, from its tab.
    func selectSheet(_ index: Int) {
        guard let workbook, workbook.sheets.indices.contains(index), index != sheetIndex else { return }
        sheetIndex = index
        sheetTabs?.select(index)
        failure = nil
        tooLarge = nil
        // Never the last sheet's cells under this one's tab.
        grid?.clear()
        grid?.view.isHidden = false
        readSheet()
    }

    /// Reads the selected sheet off the main thread and shows it. A read
    /// for a sheet no longer selected is skipped, or its result dropped.
    private func readSheet() {
        sheetRead?.cancel()
        sheetReads += 1
        let read = sheetReads
        banner.text = String(localized: "Reading the sheet…")
        let url = url, index = sheetIndex, open = workbook
        let item = DispatchWorkItem { [weak self] in
            let result = Result {
                let stamp = open == nil ? DiskStamp.of(url) : nil
                let workbook = try open ?? XLSXWorkbook(url: url)
                // The tabs don't wait for the first sheet, which may be slow or too large.
                if open == nil {
                    DispatchQueue.main.async {
                        guard let self, self.workbook == nil, self.workbookReadsFrom <= read else { return }
                        self.workbookStamp = stamp
                        self.showTabs(workbook)
                    }
                }
                return try workbook.csv(workbook.sheets[index])
            }
            DispatchQueue.main.async {
                guard let self, self.sheetReads == read else { return }
                self.finishSheet(result)
            }
        }
        sheetRead = item
        Self.sheetQueue.async(execute: item)
    }

    private func showTabs(_ workbook: XLSXWorkbook) {
        self.workbook = workbook
        guard workbook.sheets.count > 1, let grid else { return }
        let tabs = SheetTabBar(names: workbook.sheets.map(\.name)) { [weak self] in self?.selectSheet($0) }
        tabs.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabs)
        gridBottom?.isActive = false
        NSLayoutConstraint.activate([
            grid.view.bottomAnchor.constraint(equalTo: tabs.topAnchor),
            tabs.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabs.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        sheetTabs = tabs
    }

    private func finishSheet(_ result: Result<String, any Error>) {
        let sheet = workbook?.sheets[sheetIndex]
        let name = sheet?.name ?? ""
        switch result {
        case .success where sheet?.isChart == true:
            banner.text = String(localized: "“\(name)” is a chart. Open in Quick Look to see it.")
        case .success(let csv):
            let count = workbook?.sheets.count ?? 1
            let which = count > 1 ? String(localized: "“\(name)”, sheet \(sheetIndex + 1) of \(count)") : String(localized: "“\(name)”")
            banner.text = csv.isEmpty
                ? String(localized: "“\(name)” is empty.")
                : String(localized: "Converted from Excel, read-only: \(which). The original file isn’t changed.")
            grid?.render(text: csv as NSString, fileName: "sheet.csv", large: false, sourceGeneration: 0, scrollFraction: 0)
        case .failure(let error as OfficeLimitError):
            banner.text = showTooLarge(error)
        case .failure(let error):
            let what = sheet == nil ? url.lastPathComponent : name
            let text = String(localized: "“\(what)” couldn’t be read (\(String(describing: error))). Open in Quick Look instead.")
            failure = text
            banner.text = text
        }
    }

    /// "Too large to preview", with Open in Quick Look; returns the message.
    /// The grid (blank) is hidden, so the banner carries the message.
    @discardableResult
    private func showTooLarge(_ error: OfficeLimitError) -> String {
        tooLarge = error
        let noun = plan.office == .word ? String(localized: "document")
            : workbook == nil ? String(localized: "workbook") : String(localized: "sheet")
        let reason = error.reason()
        let message: String
        let title: String
        switch error {
        case .tooLarge:
            title = String(localized: "Too large to preview")
            message = String(localized: "This \(noun) is too large to preview here (\(reason)). Open in Quick Look instead.")
        case .unsafeXML:
            title = String(localized: "Can’t preview here")
            message = String(localized: "This \(noun) can’t be previewed here (\(reason)). Open in Quick Look instead.")
        }
        failure = message
        grid?.view.isHidden = true
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Open in Quick Look"), style: .default) { [weak self] _ in self?.presentQuickLook() })
        a.addAction(UIAlertAction(title: String(localized: "Not Now"), style: .cancel))
        if viewIfLoaded?.window != nil { present(a, animated: true) }
        return message
    }

    private func applyTheme() {
        guard let grid else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        grid.applyTheme(AppSettings.theme.palette(systemIsDark: dark), zoom: 1)
    }

    // MARK: Open as Text

    /// A `.docx`'s paragraphs or a PDF's text, read off the main thread
    /// and shown in a read-only view; nothing is written anywhere. A PDF
    /// with no text layer is read by on-device text recognition.
    func openAsText() {
        guard plan.canOpenAsText, !isExtracting else { return }
        if plan.primary == .model {
            // The file is text: the editor opens it, not a copy.
            modelViewer?.cancel()
            dismiss(animated: true) { [scope, onOpenText] in
                scope.stop()
                onOpenText()
            }
            return
        }
        isExtracting = true
        updateMenu()
        let url = url
        if plan.isPDF { openPDFAsText(url: url); return }
        DispatchQueue.global(qos: .userInitiated).async {
            // The viewer holds the file's security scope for as long as it is up.
            let (text, limit): (String?, OfficeLimitError?) = {
                do { return (try DocxText.text(url: url), nil) } catch let e as OfficeLimitError { return (nil, e) } catch { return (nil, nil) }
            }()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isExtracting = false
                self.updateMenu()
                if let limit {
                    self.showTooLarge(limit)
                    return
                }
                guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.showTextProblem(String(localized: "“\(url.lastPathComponent)” has no text Owlink can take out."))
                    return
                }
                self.pushText(text, url: url, note: nil)
            }
        }
    }

    /// The running scan recognition. Cancelled on Cancel, on leaving the
    /// viewer, and when the viewer is freed (the handle's own deinit).
    let recognition = RecognitionHandle()
    /// The in-view "Recognizing text, page N of M" strip with its Cancel.
    /// Not a modal alert: an alert still animating in when a short scan
    /// finished swallowed the dismiss, and the result never appeared.
    private(set) var recognitionStrip: UIView?
    private let recognitionLabel = UILabel()

    private func openPDFAsText(url: URL) {
        let password = pdfViewer?.password
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = await PDFTextExtraction.extractRecognising(url: url, password: password) { done, total in
                DispatchQueue.main.async { self?.showRecognitionProgress(done: done, total: total) }
            }
            await MainActor.run { self?.finishPDF(outcome, url: url) }
        }
        recognition.set(task)
    }

    /// Shown once recognition starts (a PDF with a text layer never gets here).
    private func showRecognitionProgress(done: Int, total: Int) {
        guard isExtracting, recognition.isRunning, done < total else { return }
        showStrip(String(localized: "Recognizing text, page \(done + 1) of \(total)"))
    }

    /// The strip with a spinner, `text` and Cancel (which cancels what runs).
    func showStrip(_ text: String) {
        recognitionLabel.text = text
        guard recognitionStrip == nil else { return }

        recognitionLabel.font = .preferredFont(forTextStyle: .subheadline)
        recognitionLabel.adjustsFontForContentSizeCategory = true
        recognitionLabel.numberOfLines = 0
        recognitionLabel.accessibilityIdentifier = "viewer.ocr.progress"
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let cancel = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "Cancel")) { [weak self] _ in
            // Speaker Names shows the strip too, for Apple's speech model (hunt30-05). Only one of them runs.
            self?.recognition.cancel()
            self?.speakerSearch.cancel()
        })
        cancel.accessibilityIdentifier = "viewer.ocr.cancel"
        cancel.setContentHuggingPriority(.required, for: .horizontal)
        cancel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [spinner, recognitionLabel, cancel])
        row.axis = .horizontal
        row.spacing = 10
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        row.backgroundColor = .secondarySystemBackground
        row.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            row.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        recognitionStrip = row
    }

    private func finishPDF(_ outcome: PDFTextOutcome, url: URL) {
        recognition.set(nil)
        recognitionStrip?.removeFromSuperview()
        recognitionStrip = nil
        isExtracting = false
        updateMenu()
        let name = url.lastPathComponent
        switch outcome {
        case .text(let t): pushText(t, url: url, note: nil)
        case .recognised(let r):
            pushText(r.text, url: url, note: Self.recognizedNote(r))
        case .cancelled: break
        case .unreadable: showTextProblem(String(localized: "“\(name)” couldn’t be read. If it’s in iCloud, open it once in Files so it downloads, then try again."))
        case .locked: showTextProblem(String(localized: "“\(name)” is password protected, so Owlink can’t take its text out."))
        case .noPages: showTextProblem(String(localized: "“\(name)” has no pages."))
        case .noTextLayer: showTextProblem(String(localized: "“\(name)” has no text layer (it may be a scan), so there is no text to take out."))
        case .recognitionFailed(let page): showTextProblem(String(localized: "Text recognition failed on page \(page) of “\(name)”. Try again."))
        case .nothingRecognised(let read, let count): showTextProblem(Self.nothingRecognized(name, pagesRead: read, pageCount: count))
        }
    }

    /// The line above text that was recognized, or that leaves out scanned pages.
    static func recognizedNote(_ r: RecognisedPDFText) -> String {
        var parts: [String] = []
        if r.hasRecognisedText { parts.append(String(localized: "Text recognized from scanned pages, may contain errors.")) }
        if r.truncated {
            parts.append(r.pagesRead > 0 ? String(localized: "Scanned pages after page \(r.pagesRead) of \(r.pageCount) weren’t read.")
                                         : String(localized: "The scanned pages weren’t read."))
        }
        return parts.joined(separator: " ")
    }

    /// A scan with no text on the pages that were read, which may not be all of them.
    static func nothingRecognized(_ name: String, pagesRead: Int, pageCount: Int) -> String {
        guard pagesRead < pageCount else {
            return String(localized: "“\(name)” is a scan, and no text could be recognized on its pages.")
        }
        return String(localized: "“\(name)” is a scan, and no text could be recognized on its first \(pagesRead) pages. The other \(pageCount - pagesRead) weren’t read.")
    }

    // MARK: Transcribe

    /// Tests: instead of MediaTranscriber (the simulator has no speech model).
    static var transcriberForTests: (@Sendable (URL) async throws -> Transcript)?
    /// Tests: the file Save would hand to the picker.
    static var transcriptPickerForTests: ((URL) -> Void)?
    /// What was said, once transcribed.
    private(set) var transcript: Transcript?
    /// The transcript beside the recording; where there is no room it has a screen of its own.
    private(set) var transcriptView: TranscriptView?
    private weak var transcriptScreen: TranscriptScreen?
    /// Tests: instead of SpeakerFinder and its model.
    static var speakersForTests: (@Sendable (URL) async throws -> [SpeakerTurn])?
    let speakerSearch = RecognitionHandle()
    /// Counts the searches, so that a cancelled one that ends late doesn't end the next.
    private var searches = 0
    private var afterSaving: (() -> Void)?

    private func showTranscript(_ new: Transcript) {
        transcript = new
        transcriptView?.removeFromSuperview()
        let beside = TranscriptView(new, actions: transcriptActions)
        view.addSubview(beside)
        transcriptView = beside
        placeFileDetails()
        updateMenu()
    }

    private func pushTranscript() {
        guard let transcript else { return }
        let base = (url.lastPathComponent as NSString).deletingPathExtension
        let screen = TranscriptScreen(transcript, title: Self.transcriptName(base), actions: transcriptActions)
        transcriptScreen = screen
        if speakerSearch.isRunning { updateTranscript(finding: String(localized: "Cancel")) }
        navigationController?.pushViewController(screen, animated: true)
    }

    private var transcriptActions: TranscriptView.Actions {
        .init(save: { [weak self] in self?.saveTranscript() },
              speakers: { [weak self] in
                  guard let self else { return }
                  if speakerSearch.isRunning { speakerSearch.cancel() } else { findSpeakers() }
              },
              rename: { [weak self] in self?.askForName(of: $0) })
    }

    private func updateTranscript(finding: String? = nil) {
        guard let transcript else { return }
        transcriptView?.show(transcript, finding: finding)
        transcriptScreen?.transcriptView.show(transcript, finding: finding)
    }

    // MARK: Who speaks

    private static var hasSpeakerModel: Bool { speakersForTests != nil || SpeakerModel().isInstalled }

    /// Labels the transcript's lines. The first time, it asks before it gets
    /// the model. The transcript stays as it is meanwhile, and if anything
    /// goes wrong.
    func findSpeakers() {
        guard !isExtracting, !speakerSearch.isRunning, let words = transcript, words.speakers == nil else { return }
        let url = url
        searches += 1
        let search = searches
        speakerSearch.set(Task { [weak self] in
            let result: Result<Transcript, any Error>
            do { result = .success(try await Self.label(words, url, viewer: self)) } catch { result = .failure(error) }
            self?.finishSpeakers(result, search: search)
        })
        updateTranscript(finding: String(localized: "Cancel"))
        updateMenu()
    }

    private func finding(_ text: String) {
        if speakerSearch.isRunning { updateTranscript(finding: text) }
    }

    private static func label(_ words: Transcript, _ url: URL, viewer: FileViewerController?) async throws -> Transcript {
        if !hasSpeakerModel {
            let model = SpeakerModel()
            let size = ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)
            guard await viewer?.ask(String(localized: "Download the speaker model?"),
                                    String(localized: "Owlink gets it from huggingface.co once (\(size)). It tells voices apart on this device, and your recording isn’t sent anywhere."),
                                    yes: String(localized: "Download")) == true else { throw CancellationError() }
            do {
                try await model.download { [weak viewer] done in
                    DispatchQueue.main.async { viewer?.finding(String(localized: "Downloading, \(Int(done * 100))%")) }
                }
            } catch let e as ModelDownloadError {
                throw TranscriptProblem(text: String(localized: "The speaker model couldn’t be downloaded.") + " " + e.message)
            }
        }
        var words = words
        if words.segments.isEmpty {
            // Kept from before the app was last closed: the text, but not each word's time.
            words = try await transcript(of: url, viewer: viewer)
        }
        if let fake = speakersForTests { return words.labeled(try await fake(url)) }
        let turns = try await SpeakerFinder.turns(in: url, mimeType: mimeType(of: url)) { [weak viewer] done in
            DispatchQueue.main.async { viewer?.finding(String(localized: "Finding speakers, \(Int(done * 100))%")) }
        }
        return words.labeled(turns)
    }

    private func finishSpeakers(_ result: Result<Transcript, any Error>, search: Int) {
        guard search == searches else { return }
        speakerSearch.set(nil)
        if !isExtracting {
            recognitionStrip?.removeFromSuperview()
            recognitionStrip = nil
        }
        switch result {
        case .success(let new) where new.speakers?.isEmpty == false:
            transcript = new
            TranscriptStore.keep(new, for: url)
        case .success:
            transcript?.speakers = []
            if let transcript, transcript.isUnsaved { TranscriptStore.keep(transcript, for: url) }
            showTextProblem(String(localized: "Only one speaker was heard, so no names are needed."))
        case .failure(is CancellationError): break
        case .failure(let e as TranscriptProblem): showTextProblem(e.text)
        case .failure: showTextProblem(String(localized: "The speakers couldn’t be told apart. The transcript is unchanged."))
        }
        updateTranscript()
        updateMenu()
    }

    private func askForName(of speaker: Int) {
        guard let transcript, transcript.speakers?.indices.contains(speaker) == true else { return }
        let a = UIAlertController(title: String(localized: "Who is \(transcript.name(speaker))?"), message: String(localized: "The name changes everywhere in this transcript."), preferredStyle: .alert)
        a.addTextField { field in
            field.text = transcript.name(speaker)
            field.autocapitalizationType = .words
            field.clearButtonMode = .always
            field.accessibilityLabel = String(localized: "Name")
        }
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        a.addAction(UIAlertAction(title: String(localized: "Rename"), style: .default) { [weak self, weak a] _ in self?.rename(speaker, to: a?.textFields?.first?.text ?? "") })
        presenter.present(a, animated: true)
    }

    func rename(_ speaker: Int, to name: String) {
        transcript?.rename(speaker, to: name)
        if let transcript, transcript.isUnsaved { TranscriptStore.keep(transcript, for: url) }
        updateTranscript()
    }

    /// This screen, or the transcript's over it.
    private var presenter: UIViewController { navigationController?.topViewController ?? self }

    private func ask(_ title: String, _ message: String, yes: String) async -> Bool {
        await withCheckedContinuation { answer in
            let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: yes, style: .default) { _ in answer.resume(returning: true) })
            a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in answer.resume(returning: false) })
            let presenter = presenter
            guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { answer.resume(returning: false); return }
            presenter.present(a, animated: true)
        }
    }

    static func transcriptName(_ base: String) -> String { String(localized: "\(base) (transcript)") }

    /// Done: asks first about a transcript that is in no file.
    func done() {
        askAboutTranscript(String(localized: "It isn’t in a file yet."), without: String(localized: "Don’t Save")) { [weak self] in self?.close() }
    }

    private func askAboutTranscript(_ why: String, without: String, then: @escaping () -> Void) {
        guard transcript?.isUnsaved == true else { then(); return }
        let a = UIAlertController(title: String(localized: "Save the transcript of “\(url.lastPathComponent)”?"), message: why, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Save…"), style: .default) { [weak self] _ in self?.saveTranscript(then: then) })
        a.addAction(UIAlertAction(title: without, style: .destructive) { [weak self] _ in
            self?.transcriptIsKeptElsewhere()
            then()
        })
        a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        present(a, animated: true)
    }

    /// The transcript as a text file, where the user picks.
    func saveTranscript(then: (() -> Void)? = nil) {
        guard let transcript else { return }
        let base = (url.lastPathComponent as NSString).deletingPathExtension
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent(Self.transcriptName(base) + ".txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(transcript.text.utf8).write(to: file)
        } catch {
            showTextProblem(String(localized: "The transcript couldn’t be saved."))
            return
        }
        afterSaving = then
        if let test = Self.transcriptPickerForTests { test(file); return }
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.delegate = self
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        transcriptIsKeptElsewhere()
        let then = afterSaving
        afterSaving = nil
        then?()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { afterSaving = nil }

    /// Saved, or not wanted.
    private func transcriptIsKeptElsewhere() {
        transcript?.isUnsaved = false
        TranscriptStore.remove(for: url)
    }

    /// The speech in an audio or video file as text, on this device: beside
    /// it, or on a screen of its own where there is no room.
    func transcribe() {
        guard plan.canTranscribe, !isExtracting else { return }
        isExtracting = true
        updateMenu()
        let url = url
        let task = Task { [weak self] in
            let result: Result<Transcript, any Error>
            do { result = .success(try await Self.transcript(of: url, viewer: self)) } catch { result = .failure(error) }
            self?.finishTranscription(result, url: url)
        }
        recognition.set(task)
        showStrip(String(localized: "Getting ready to transcribe…"))
    }

    private struct TranscriptProblem: Error { let text: String }

    private static func transcript(of url: URL, viewer: FileViewerController?) async throws -> Transcript {
        if let fake = transcriberForTests { return try await fake(url) }
        let locale: Locale
        switch await MediaTranscriber.availability() {
        case .ready(let l): locale = l
        case .needsDownload(let l):
            guard await viewer?.askToDownload(l) == true else { throw CancellationError() }
            viewer?.showStrip(String(localized: "Downloading the speech model from Apple…"))
            try await MediaTranscriber.download(l)
            locale = l
        case .osTooOld, .unsupportedDevice: throw TranscriptProblem(text: String(localized: "This device can’t transcribe speech."))
        case .unsupportedLanguage: throw TranscriptProblem(text: String(localized: "None of your preferred languages can be transcribed (Settings › General › Language & Region)."))
        }
        try Task.checkCancellation()
        return try await MediaTranscriber.transcribe(url, mimeType: mimeType(of: url), locale: locale) { done in
            DispatchQueue.main.async { [weak viewer] in
                guard let viewer, viewer.isExtracting, viewer.recognition.isRunning else { return }
                viewer.showStrip(String(localized: "Transcribing on this device, \(Int(done * 100))%"))
            }
        }
    }

    /// What the file is, when its name says something else.
    private static func mimeType(of url: URL) -> String? {
        var prefix = Data()
        if let h = try? FileHandle(forReadingFrom: url) {
            prefix = (try? h.read(upToCount: DocumentKind.prefixLength)) ?? Data()
            try? h.close()
        }
        let format = MediaFormat.detect(prefix)
        return format == MediaFormat.forExtension(url.lastPathComponent) ? nil : format?.mimeType
    }

    /// The model is the only thing that ever comes over the network; ask first.
    private func askToDownload(_ locale: Locale) async -> Bool {
        let language = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        return await ask(String(localized: "Download the speech model for \(language)?"),
                         String(localized: "It comes from Apple once. Transcribing then happens on this device, and your recording isn’t sent anywhere."),
                         yes: String(localized: "Download"))
    }

    private func finishTranscription(_ result: Result<Transcript, any Error>, url: URL) {
        recognition.set(nil)
        recognitionStrip?.removeFromSuperview()
        recognitionStrip = nil
        isExtracting = false
        updateMenu()
        let name = url.lastPathComponent
        switch result {
        case .success(let words) where !words.isEmpty:
            // On disk first: the app may be ended at any time.
            TranscriptStore.keep(words, for: url)
            showTranscript(words)
            if !hasRoomForDetails { pushTranscript() }
            // The words are there already; the names follow, once someone has asked for them before.
            if Self.hasSpeakerModel { findSpeakers() }
        case .success: showTextProblem(String(localized: "No speech was found in “\(name)”."))
        case .failure(is CancellationError): break
        case .failure(let e as TranscriptProblem): showTextProblem(e.text)
        case .failure(TranscriptionError.noAudio): showTextProblem(String(localized: "“\(name)” has no sound to transcribe."))
        case .failure: showTextProblem(String(localized: "“\(name)” couldn’t be transcribed."))
        }
    }

    private func showTextProblem(_ message: String) {
        failure = message
        let a = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        presenter.present(a, animated: true)
    }

    private func pushText(_ text: String, url: URL, note: String?) {
        let base = (url.lastPathComponent as NSString).deletingPathExtension
        navigationController?.pushViewController(ReadOnlyTextController(text: text, title: String(localized: "\(base) (text)"), note: note), animated: true)
    }
}

/// Text taken out of a file, selectable and read-only.
final class ReadOnlyTextController: UIViewController {
    let textView = UITextView()
    private let text: String
    /// Shown above the text, e.g. that it was recognized and may contain errors.
    private let note: String?
    let noteLabel = UILabel()

    init(text: String, title: String, note: String? = nil) {
        self.text = text
        self.note = note
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        textView.isEditable = false
        textView.alwaysBounceVertical = true
        textView.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: CGFloat(AppSettings.fontSize)))
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.text = text
        textView.accessibilityIdentifier = "viewer.text"
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        var top = view.safeAreaLayoutGuide.topAnchor
        if let note {
            noteLabel.text = note
            noteLabel.numberOfLines = 0
            noteLabel.font = .preferredFont(forTextStyle: .footnote)
            noteLabel.adjustsFontForContentSizeCategory = true
            noteLabel.textColor = .secondaryLabel
            noteLabel.accessibilityIdentifier = "viewer.textNote"
            noteLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(noteLabel)
            NSLayoutConstraint.activate([
                noteLabel.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
                noteLabel.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
                noteLabel.topAnchor.constraint(equalTo: top, constant: 8),
            ])
            top = noteLabel.bottomAnchor
        }
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: top),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

/// Holds the scan-recognition task so it can be cancelled from anywhere,
/// including after its viewer is gone: dropping the handle cancels the task.
final class RecognitionHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func set(_ new: Task<Void, Never>?) {
        lock.lock(); task = new; lock.unlock()
    }

    func cancel() {
        lock.lock(); let t = task; task = nil; lock.unlock()
        t?.cancel()
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return task != nil
    }

    /// The `task` it holds, for tests.
    var current: Task<Void, Never>? {
        lock.lock(); defer { lock.unlock() }
        return task
    }

    deinit { task?.cancel() }
}
