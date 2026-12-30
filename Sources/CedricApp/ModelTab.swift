import AppKit
import CedricCore
import QuartzCore
import simd

/// The 3D picture: drag turns the model; pinch or a mouse wheel zooms; two
/// fingers, a right-drag or ⌥-drag moves it; the arrow keys turn it; a
/// double-click goes back to the start. Drawn only when something changes.
@MainActor
final class ModelView: NSView {
    var renderer: ModelRenderer? { didSet { renderer?.prepare(metalLayer); needsDisplay = true } }
    var camera = ModelCamera() { didSet { if camera != oldValue { needsDisplay = true; onCamera?() } } }
    var background = SIMD3<Float>(1, 1, 1) { didSet { if background != oldValue { needsDisplay = true } } }
    var onCamera: (() -> Void)?
    /// Frames drawn (checks).
    private(set) var frames = 0
    private let metalLayer = CAMetalLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { metalLayer }
    override var wantsUpdateLayer: Bool { true }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    /// AppKit never calls `updateLayer` for a Metal layer: it asks only the
    /// layer's delegate, which is this view.
    @objc(displayLayer:) func display(_ layer: CALayer) {
        let size = convertToBacking(bounds).size
        metalLayer.contentsScale = window?.backingScaleFactor ?? 2
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        if renderer?.draw(in: metalLayer, camera: camera, background: background) == true { frames += 1 }
    }

    private var aspect: Float { bounds.height > 0 ? Float(bounds.width / bounds.height) : 1 }

    private func pan(_ dx: CGFloat, _ dy: CGFloat) {
        camera.pan(dx: Float(dx), dy: Float(dy), height: Float(bounds.height), aspect: aspect)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { camera = ModelCamera() }
    }

    override func mouseDragged(with event: NSEvent) {
        if event.modifierFlags.contains(.option) { pan(event.deltaX, event.deltaY) }
        else { camera.orbit(dx: Float(event.deltaX), dy: Float(event.deltaY)) }
    }

    override func rightMouseDragged(with event: NSEvent) { pan(event.deltaX, event.deltaY) }
    override func otherMouseDragged(with event: NSEvent) { pan(event.deltaX, event.deltaY) }
    override func magnify(with event: NSEvent) { camera.magnify(by: 1 + Float(event.magnification)) }
    override func smartMagnify(with event: NSEvent) { camera = ModelCamera() }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command) { pan(event.scrollingDeltaX, event.scrollingDeltaY) }
        else { camera.magnify(by: exp(Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1))) }
    }

    override func keyDown(with event: NSEvent) {
        let step: Float = 15
        switch event.specialKey {
        case .leftArrow: camera.orbit(dx: -step, dy: 0)
        case .rightArrow: camera.orbit(dx: step, dy: 0)
        case .upArrow: camera.orbit(dx: 0, dy: -step)
        case .downArrow: camera.orbit(dx: 0, dy: step)
        default: super.keyDown(with: event)
        }
    }
}

/// One 3D model tab (.stl, .3mf): read-only, in a window tabbed with the
/// editor's. The file is read and handed to the GPU off the main thread
/// when the tab is first shown. File › Open as Text opens an STL that is
/// text in the editor, itself, beside this tab. Never writes to the file.
@MainActor
final class ModelTabController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, ViewerTab {
    let id: UUID
    var fileURL: URL
    private(set) var format: ModelFormat?
    private(set) var isLoaded = false
    private(set) var loading = false
    /// What couldn't be shown, and why.
    private(set) var message: String?
    let modelView = ModelView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    /// Its size and triangles beside it.
    private(set) lazy var details = DetailsBody(content: modelView)
    let statusBar = StatusBar()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var fileModified: Date?
    private var appearanceObserver: NSObjectProtocol?
    private var job: Task<Void, Never>?

    var onClose: ((ModelTabController) -> Void)?

    init(fileURL: URL, id: UUID = UUID()) {
        self.id = id
        self.fileURL = fileURL
        self.format = ModelFormat.forModel(url: fileURL)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "CedricEditor"
        window.minSize = NSSize(width: 420, height: 240)
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        for b in [statusBar.languageButton, statusBar.encodingButton, statusBar.lineEndingButton] { b.isHidden = true }
        let stack = NSStackView(views: [details, statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        details.setContentHuggingPriority(.init(1), for: .vertical)
        window.contentView = stack
        window.title = fileURL.lastPathComponent
        window.representedURL = fileURL
        window.tab.toolTip = fileURL.path
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = .systemFont(ofSize: 15)
        messageLabel.isHidden = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        modelView.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            messageLabel.centerXAnchor.constraint(equalTo: modelView.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: modelView.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
        ])
        statusBar.position.stringValue = kindName
        modelView.onCamera = { [weak self] in self?.showZoom() }
        applyAppearance()
        appearanceObserver = NotificationCenter.default.addObserver(forName: .cedricAppearanceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var displayName: String { fileURL.lastPathComponent }
    var kindName: String { format == .threeMF ? String(localized: "3MF model") : String(localized: "STL model") }
    var sessionTab: SessionTab { SessionTab(id: id, path: fileURL.path, untitledName: nil, model: OfficeTabState()) }

    func applyAppearance() {
        window?.appearance = Settings.shared.windowAppearance
        let palette = Settings.shared.palette(for: window?.effectiveAppearance)
        statusBar.background = NSColor(hex: palette.statusBar)
        details.panel.apply(palette)
        let c = NSColor(hex: palette.gutterBackground).usingColorSpace(.sRGB) ?? .windowBackgroundColor
        modelView.layer?.backgroundColor = c.cgColor
        modelView.background = SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
    }

    private func showZoom() { statusBar.zoom.stringValue = modelView.renderer == nil ? "" : "\(Int((modelView.camera.zoom * 100).rounded()))%" }

    // MARK: Loading

    func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        load()
    }

    private func load() {
        job?.cancel()
        let url = fileURL
        fileModified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard FileManager.default.fileExists(atPath: url.path) else {
            show(problem: String(localized: "“\(displayName)” couldn’t be opened: the file has gone."))
            return
        }
        guard let format = ModelFormat.forModel(url: url) else {
            show(problem: ModelText.failure(ModelError.damaged, fileName: displayName))
            return
        }
        self.format = format
        loading = true
        if modelView.renderer == nil { statusBar.counts.stringValue = String(localized: "Reading the model…") }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        job = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { () -> (ModelRenderer, [String], String?, [FileDetailRow]) in
                let mesh = try ModelMesh.load(url: url, format: format, isCancelled: { Task.isCancelled })
                return (try ModelRenderer(mesh: mesh), [ModelText.size(mesh), ModelText.triangles(mesh.triangleCount)], ModelText.missing(mesh), ModelText.rows(mesh, format: format, fileBytes: bytes))
            }
            guard !Task.isCancelled else { return }
            await self?.finish(result)
        }
    }

    private func finish(_ result: Result<(ModelRenderer, [String], String?, [FileDetailRow]), any Error>) {
        guard !Task.isCancelled, window?.delegate != nil else { return }
        loading = false
        switch result {
        case .failure(let e): show(problem: ModelText.failure(e, fileName: displayName))
        case .success(let (renderer, facts, missing, rows)):
            details.show(rows, palette: Settings.shared.palette(for: window?.effectiveAppearance))
            message = nil
            messageLabel.isHidden = true
            modelView.renderer = renderer
            var parts = [kindName] + facts
            if let n = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { parts.append(ImageInfoText.fileSize(Int64(n))) }
            statusBar.position.stringValue = parts.joined(separator: " · ")
            statusBar.counts.stringValue = missing ?? ""
            modelView.setAccessibilityLabel(([displayName, kindName] + facts + [missing].compactMap { $0 }).joined(separator: ", "))
            showZoom()
        }
    }

    private func show(problem: String) {
        loading = false
        message = problem
        details.show([], palette: Settings.shared.palette(for: window?.effectiveAppearance))
        modelView.renderer = nil
        messageLabel.stringValue = problem
        messageLabel.isHidden = false
        modelView.setAccessibilityLabel(problem)
        statusBar.position.stringValue = kindName
        statusBar.counts.stringValue = ""
        showZoom()
    }

    /// A slicer or CAD program saved it again: the new model, seen from the same side.
    func reloadIfChangedOnDisk() {
        guard isLoaded, let mod = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              mod != fileModified else { return }
        load()
    }

    // MARK: Window

    @objc func openInDefaultApp(_ sender: Any?) { AppDelegate.openInDefaultApp(fileURL) }

    /// The file itself, in a text tab (not a copy: it is a text file).
    @objc func openAsText(_ sender: Any?) {
        guard format == .stlText else { NSSound.beep(); return }
        (NSApp.delegate as? AppDelegate)?.open(fileURL, asText: true, background: true)
    }

    @objc func closeWindow(_ sender: Any?) {
        guard let w = window else { return }
        (NSApp.delegate as? AppDelegate)?.closeDocumentWindows(in: w)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        (NSApp.delegate as? AppDelegate)?.shouldCloseDocumentWindow(sender) ?? true
    }

    func windowWillClose(_ notification: Notification) {
        job?.cancel()
        job = nil
        appearanceObserver.map { NotificationCenter.default.removeObserver($0) }
        appearanceObserver = nil
        onClose?(self)
        // AppKit may keep the window a while: the model's memory goes now.
        details.stop()
        modelView.onCamera = nil
        modelView.renderer = nil
        window?.delegate = nil
        window?.contentView = NSView()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        loadIfShown()
        (NSApp.delegate as? AppDelegate)?.viewerTabShown(self)
        (NSApp.delegate as? AppDelegate)?.folderSidebarFollow(self)
    }
    func windowDidBecomeMain(_ notification: Notification) { loadIfShown() }
    func windowDidChangeOcclusionState(_ notification: Notification) { loadIfShown() }

    private func loadIfShown() {
        guard !isLoaded else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isLoaded, let w = self.window, w.isVisible,
                  w.tabGroup.map({ $0.selectedWindow === w }) ?? true else { return }
            self.ensureLoaded()
        }
    }

    // MARK: Menus

    @objc func toggleFileDetails(_ sender: Any?) { Settings.shared.showFileDetails.toggle() }

    @objc func pickLanguageMenu(_ sender: Any?) {}
    @objc func pickEncodingMenu(_ sender: Any?) {}
    @objc func pickLineEndingMenu(_ sender: Any?) {}
    @objc func togglePreview(_ sender: Any?) {}
    @objc func showReplace(_ sender: Any?) {}
    @objc func saveDocument(_ sender: Any?) {}
    @objc func saveDocumentAs(_ sender: Any?) {}
    @objc func findInFilesMenu(_ sender: Any?) {}
    @objc func zoomIn(_ sender: Any?) { modelView.camera.magnify(by: 1.25) }
    @objc func zoomOut(_ sender: Any?) { modelView.camera.magnify(by: 0.8) }
    /// There is no actual size on a screen: ⌘0 and ⌘9 both go back to the start.
    @objc func zoomReset(_ sender: Any?) { modelView.camera = ModelCamera() }
    @objc func zoomToFit(_ sender: Any?) { modelView.camera = ModelCamera() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        if PDFTabController.disabledHere.contains(action) { item.state = .off; return false }
        switch action {
        case #selector(toggleFileDetails(_:)): return details.validate(item)
        case #selector(openAsText(_:)):
            item.title = String(localized: "Open as Text")
            return format == .stlText
        case #selector(openInDefaultApp(_:)):
            item.title = AppDelegate.openInTitle(fileURL)
            return AppDelegate.defaultApp(for: fileURL) != nil
        case #selector(zoomToFit(_:)):
            item.state = .off
            return modelView.renderer != nil
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomReset(_:)): return modelView.renderer != nil
        default: return true
        }
    }
}

// MARK: - App: opening model tabs

extension AppDelegate {
    func modelTab(for url: URL) -> ModelTabController? {
        let std = url.standardizedFileURL
        return modelTabs.first { $0.fileURL.standardizedFileURL == std }
    }

    /// Opens an STL or 3MF file in a 3D tab, or focuses the tab that has it.
    @discardableResult
    func openModel(_ url: URL) -> ModelTabController {
        let std = url.standardizedFileURL
        if let existing = modelTab(for: std) {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let blank = replaceableBlankTab
        let tab = makeModelTab(ModelTabController(fileURL: std))
        tab.ensureLoaded()
        blank?.window?.close()
        noteRecent(std)
        return tab
    }

    @discardableResult
    func makeModelTab(_ tab: ModelTabController, in group: NSWindow? = nil, newWindow: Bool = false, show: Bool = true,
                      tabIndex: Int? = nil) -> ModelTabController {
        tab.onClose = { [weak self] t in
            self?.releaseWaiters(for: t.id)
            guard let self, !self.terminating else { return }
            let last = self.isClosingLastDocument(t.window)
            self.modelTabs.removeAll { $0 === t }
            self.rememberClosedViewer(t)
            if last { self.quitAfterLastClose() }
        }
        modelTabs.append(tab)
        if let window = tab.window { placeViewerWindow(window, in: group, newWindow: newWindow, show: show, tabIndex: tabIndex) }
        return tab
    }
}
