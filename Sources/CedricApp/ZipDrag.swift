import AppKit
import CedricCore
import UniformTypeIdentifiers

/// The items of one zip tab being written where they were dropped. They
/// are written one after another, each when the receiver asks for it.
struct ZipDrags {
    private var job: ZipExtraction?
    private var stopped = false
    private(set) var total = 0
    /// Bytes written of the one under way, and of those before it.
    private var current = 0, currentSize = 0, before = 0
    private(set) var files = 0
    private(set) var skipped: [ZipExtractor.Skipped] = []
    private(set) var failure: (any Error)?
    /// Rises with each one, so the last is known to be the last.
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }
    var isWriting: Bool { job != nil }
    var done: Int { before &+ current }

    /// After Stop, the rest of the same drop is stopped too.
    mutating func start(_ job: ZipExtraction, size: Int) {
        self.job = job
        currentSize = size
        current = 0
        total = total &+ size
        count += 1
        if stopped { job.cancel() }
    }

    mutating func progress(_ bytes: Int) { current = bytes }

    mutating func cancel() {
        stopped = true
        job?.cancel()
    }

    mutating func finish(_ result: Result<ZipExtractor.Result, any Error>) {
        job = nil
        before = before &+ currentSize
        current = 0
        switch result {
        case .success(let r):
            files += r.files
            skipped += r.skipped
        case .failure(let e):
            // A real problem is said rather than a Stop.
            if failure == nil || failure is CancellationError { failure = e }
        }
    }
}

/// Writes one dragged file or folder when its place is known: the receiver
/// (Finder) asks on `queue`, off the main thread. It holds all it needs,
/// so a drop still finishes after the zip's tab is closed.
final class ZipPromise: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    /// One at a time: they come from one file.
    static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "owlink.zip-drag"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    /// The one being written now, for quitting.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: ZipExtraction?

    private let node: ZipNode
    private let extractor: ZipExtractor
    private weak var tab: ZipTabController?

    @MainActor init(_ node: ZipNode, _ extractor: ZipExtractor, tab: ZipTabController) {
        self.node = node
        self.extractor = extractor
        self.tab = tab
        Self.stopsAtQuit
    }

    /// Quitting: what is half written goes, and nothing more starts.
    private static let stopsAtQuit: Void = {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in stopAll() }
    }()

    static func stopAll() {
        queue.cancelAllOperations()
        lock.lock()
        let job = current
        lock.unlock()
        job?.cancelAndWait()
    }

    static func type(of node: ZipNode) -> UTType {
        if node.isDirectory { return .folder }
        return UTType(filenameExtension: (node.name as NSString).pathExtension, conformingTo: .data) ?? .data
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { node.name }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        let job = ZipExtraction(), node = node
        Self.lock.lock()
        Self.current = job
        Self.lock.unlock()
        onTab { $0.dragStarted(job, node) }
        var last = DispatchTime.now().uptimeNanoseconds
        let result = Result {
            try job.run(extractor, node, to: url) { bytes in
                let now = DispatchTime.now().uptimeNanoseconds
                guard now - last > 100_000_000 else { return }
                last = now
                onTab { $0.dragMoved(bytes) }
            }
        }
        Self.lock.lock()
        Self.current = nil
        Self.lock.unlock()
        let place = url.deletingLastPathComponent().lastPathComponent
        onTab { $0.dragEnded(result, in: place) }
        switch result {
        case .success: completionHandler(nil)
        case .failure(let e): completionHandler(e is CancellationError ? CocoaError(.userCancelled) : e)
        }
    }

    private func onTab(_ body: @escaping @MainActor @Sendable (ZipTabController) -> Void) {
        DispatchQueue.main.async { [weak tab] in
            MainActor.assumeIsolated { if let tab { body(tab) } }
        }
    }
}

/// Keeps its delegate, which AppKit doesn't: the receiver may ask for the
/// file after the drag has ended here.
final class ZipPromiseProvider: NSFilePromiseProvider {
    private var promise: ZipPromise?

    convenience init(_ promise: ZipPromise, type: UTType) {
        self.init(fileType: type.identifier, delegate: promise)
        self.promise = promise
    }
}

extension ZipTabController {
    /// What dragging this row gives; nil when it can't be extracted, or a
    /// selected folder it is in is dragged with it.
    func dragItem(_ node: ZipNode) -> ZipPromiseProvider? {
        guard let contents, node.problem == nil else { return nil }
        if outline.isRowSelected(outline.row(forItem: node)), !selectedNodes.contains(where: { $0 === node }) { return nil }
        return ZipPromiseProvider(ZipPromise(node, ZipExtractor(contents, zip: fileURL), tab: self), type: ZipPromise.type(of: node))
    }

    func dragStarted(_ job: ZipExtraction, _ node: ZipNode) {
        drags.start(job, size: node.size)
        showProgress(of: drags.total, String(localized: "Extracting…"))
        progress.doubleValue = Double(drags.done)
        updateButtons()
    }

    func dragMoved(_ bytes: Int) {
        drags.progress(bytes)
        progress.doubleValue = Double(drags.done)
    }

    /// One message for a drop of several: said once no other has started
    /// for a moment (how many the receiver will ask for isn't known).
    func dragEnded(_ result: Result<ZipExtractor.Result, any Error>, in place: String) {
        drags.finish(result)
        let count = drags.count
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.drags.count == count, !self.drags.isWriting else { return }
                self.dropEnded(in: place)
            }
        }
    }

    private func dropEnded(in place: String) {
        let all = drags
        drags = ZipDrags()
        updateButtons()
        statusBar.counts.stringValue = all.files == 0 && all.failure != nil ? String(localized: "Nothing was extracted") : Self.extractedText(all.files, to: place)
        // The tab was closed meanwhile: there is no window to say it in.
        guard window?.isVisible == true else { return }
        if let (title, detail) = all.failure.flatMap(ZipText.failure) ?? ZipText.leftOut(all.skipped) { alert(title, detail) }
    }
}
