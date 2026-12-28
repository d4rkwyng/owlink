import Foundation
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(Vision)
import Vision
import CoreML
import os
#endif

/// Why "Open as Text" on a PDF produced what it did. Kept apart so the
/// message can say "scanned" for a PDF that read fine but has no text layer,
/// instead of lumping it with a file that couldn't be read at all.
public enum PDFTextOutcome: Equatable, Sendable {
    /// The file's text, line endings normalized.
    case text(String)
    /// The file couldn't be opened as a PDF (missing, not downloaded, damaged, not a PDF).
    case unreadable
    /// Password-protected and still locked, so no text can be taken out.
    case locked
    /// A PDF with no pages.
    case noPages
    /// Pages, but nothing to select: typically a scan (pages are images).
    case noTextLayer
    /// Text with recognition results or a warning about skipped pages.
    case recognised(RecognisedPDFText)
    /// A scan that recognition found no text on: the first `pagesRead` of its `pageCount` pages.
    case nothingRecognised(pagesRead: Int, pageCount: Int)
    /// Recognition itself failed (Vision returned an error, again after one
    /// retry) on this 1-based page. Not the same as `nothingRecognised`: the
    /// scan may well have text, so the message must say "try again", not "no
    /// text". Recognition stops at the first such page, so only one is named.
    /// Only for a PDF with no text layer at all: the others keep their text (`.recognised`).
    case recognitionFailed(page: Int)
    /// The task was cancelled before recognition finished.
    case cancelled
}

/// Text from scanned pages and any text layers, in page order.
public struct RecognisedPDFText: Equatable, Sendable {
    public let text: String
    /// Pages before the first one that has no text layer and wasn't recognised, or all pages. Text layers of
    /// later pages are in `text` all the same.
    public let pagesRead: Int
    /// Pages in the file.
    public let pageCount: Int
    /// True when at least one page without a text layer wasn't recognised (the page cap, or a failure).
    public var truncated: Bool { pagesRead < pageCount }
    /// Whether any of `text` comes from recognition: false when it is all from text layers.
    public let hasRecognisedText: Bool

    public init(text: String, pagesRead: Int, pageCount: Int, hasRecognisedText: Bool = true) {
        self.text = text
        self.pagesRead = pagesRead
        self.pageCount = pageCount
        self.hasRecognisedText = hasRecognisedText
    }
}

public enum PDFTextExtraction {
    /// Pure classification of what PDFKit reported.
    public static func classify(loaded: Bool, isLocked: Bool, pageCount: Int, string: String?) -> PDFTextOutcome {
        guard loaded else { return .unreadable }
        if isLocked { return .locked }
        guard pageCount > 0 else { return .noPages }
        guard let string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noTextLayer }
        return .text(PDFText.normalize(string))
    }

#if canImport(PDFKit)
    /// Opens `url` and classifies its text. Safe off the main thread (it makes
    /// its own `PDFDocument`). The read goes through `NSFileCoordinator`, which
    /// also makes iCloud download a file that is only a placeholder so far.
    /// The caller holds any security-scoped access.
    public static func extract(url: URL) -> PDFTextOutcome {
        var outcome = PDFTextOutcome.unreadable
        var coordError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            outcome = read(readURL)
        }
        if coordError != nil { return read(url) }
        return outcome
    }

    static func read(_ url: URL) -> PDFTextOutcome {
        let doc = PDFDocument(url: url)
        return classify(loaded: doc != nil, isLocked: doc?.isLocked ?? false, pageCount: doc?.pageCount ?? 0, string: doc?.string)
    }
#endif

#if canImport(PDFKit) && canImport(Vision)
    /// Pages recognised at most, so a huge scan can't run for ever.
    public static let maxRecognisedPages = 200
    /// Longest side, and total pixels, of a rendered page, so a poster-sized
    /// page can't use unbounded memory.
    static let maxRenderSide: CGFloat = 4096
    static let maxRenderPixels: CGFloat = 16_000_000

    /// Like `extract`, but Vision reads pages without a text layer on device.
    /// Only the first `maxPages` pages are eligible for recognition.
    /// Text layers are kept throughout the document.
    ///
    /// `progress(done, total)` is called before each page starts (`done`
    /// pages are finished of `total` to read, the cap applied). Cancelling
    /// the task stops between pages and returns `.cancelled`. Recognition
    /// blocks its thread, so call this from a background task.
    /// `password`: what the person unlocked the file with in the viewer, if it asked for one.
    public static func extractRecognising(
        url: URL,
        password: String? = nil,
        maxPages: Int = maxRecognisedPages,
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) async -> PDFTextOutcome {
        await extractRecognising(url: url, password: password, maxPages: maxPages, perform: performVision, onCPUFallback: logCPUFallback, progress: progress)
    }

    static let log = Logger(subsystem: "CedricCore", category: "PDFTextExtraction")

    /// Called once per scanned document, after it finishes, when any page needed the CPU retry.
    static func logCPUFallback(pages: Int) {
        log.notice("PDF OCR: Neural Engine failed, retried on CPU (\(pages) pages)")
    }

    /// Counts the pages of one scan that fell back to the CPU. A page tried
    /// twice can fall back twice; it counts once.
    private final class FallbackCount: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var pageCounted = false
        func nextPage() { lock.lock(); pageCounted = false; lock.unlock() }
        func fellBack() { lock.lock(); if !pageCounted { n += 1; pageCounted = true }; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// `perform` is the Vision seam; `onCPUFallback(pages)` is called once, after the scan, if any page needed the CPU.
    static func extractRecognising(
        url: URL,
        password: String? = nil,
        maxPages: Int,
        perform: @escaping VisionPerform,
        onCPUFallback: (Int) -> Void,
        readText: @escaping TextReader = readRecognisedText,
        progress: @Sendable (Int, Int) -> Void
    ) async -> PDFTextOutcome {
        let count = FallbackCount()
        let outcome = await extractRecognising(url: url, password: password, maxPages: maxPages, recogniser: { try recognise($0, perform: perform, onFallback: count.fellBack, readText: readText) }, progress: { done, total in
            // Called before each page; pages run one at a time.
            count.nextPage()
            progress(done, total)
        })
        if count.value > 0 { onCPUFallback(count.value) }
        return outcome
    }

    /// One page's recognition, which may throw (Vision does). Tests inject a
    /// failing one; production uses `recognise(_:)`.
    typealias PageRecogniser = @Sendable (CGImage) throws -> String

    static func extractRecognising(
        url: URL,
        password: String? = nil,
        maxPages: Int,
        recogniser: @escaping PageRecogniser,
        progress: @Sendable (Int, Int) -> Void
    ) async -> PDFTextOutcome {
        var data: Data?
        var coordError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            data = try? Data(contentsOf: readURL, options: .mappedIfSafe)
        }
        if coordError != nil { data = try? Data(contentsOf: url, options: .mappedIfSafe) }
        guard let doc = data.flatMap({ PDFDocument(data: $0) }) else { return .unreadable }
        if let password, doc.isLocked { _ = doc.unlock(withPassword: password) }
        if doc.isLocked { return .locked }
        guard doc.pageCount > 0 else { return .noPages }
        return await recognise(doc, maxPages: maxPages, recogniser: recogniser, progress: progress)
    }

    static func recognise(_ doc: PDFDocument, maxPages: Int, recogniser: @escaping PageRecogniser, progress: @Sendable (Int, Int) -> Void) async -> PDFTextOutcome {
        let total = min(doc.pageCount, max(maxPages, 1))
        var pages: [String] = []
        var pagesRead = doc.pageCount
        for i in 0..<doc.pageCount {
            if Task.isCancelled { return .cancelled }
            let text = doc.page(at: i)?.string ?? ""
            let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if i >= total && isEmpty {
                pagesRead = min(pagesRead, i)
                continue
            }
            pages.append(isEmpty ? "" : text)
        }

        let hasTextLayer = pages.contains { !$0.isEmpty }

        func recognised(_ text: String, _ hasRecognisedText: Bool = true) -> PDFTextOutcome {
            .recognised(.init(text: text, pagesRead: pagesRead, pageCount: doc.pageCount, hasRecognisedText: hasRecognisedText))
        }

        // Keep PDFKit's formatting when recognition adds nothing. If the only
        // scans are beyond the cap, report truncation without running Vision.
        var original: PDFTextOutcome {
            let result = classify(loaded: true, isLocked: false, pageCount: doc.pageCount, string: doc.string)
            if pagesRead < doc.pageCount, case .text(let text) = result { return recognised(text, false) }
            return result == .noTextLayer ? .nothingRecognised(pagesRead: pagesRead, pageCount: doc.pageCount) : result
        }
        guard pages.contains("") else { return original }

        var didRecogniseText = false
        // One serial queue per scan: its pages run one at a time, and a
        // second file's scan (or a cancelled one) never waits behind it.
        let queue = DispatchQueue(label: "owlink.pdf-recognition", qos: .userInitiated)
        read: for i in 0..<total {
            if Task.isCancelled { return .cancelled }
            progress(i, total)
            guard pages[i].isEmpty else { continue }
            switch await recognisePage(doc, at: i, on: queue, recogniser: recogniser) {
            case .success(let text):
                pages[i] = text
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { didRecogniseText = true }
            case .failure:
                guard hasTextLayer else { return .recognitionFailed(page: i + 1) }
                pagesRead = min(pagesRead, i)
                break read
            }
            await Task.yield()
        }
        if Task.isCancelled { return .cancelled }
        progress(total, total)
        guard didRecogniseText else { return original }
        let joined = pages.joined(separator: "\n\n")
        return recognised(PDFText.normalize(joined))
    }

    /// One page rendered and recognised on a GCD queue. Rendering and Vision
    /// block their thread for up to seconds; doing that on Swift's
    /// cooperative pool (a handful of threads, three on a CI runner) starved
    /// every other task, and several scans at once deadlocked the process.
    /// A page whose recogniser throws is tried once more; a second error is
    /// returned as `.failure`. A page that can't be rendered counts as blank.
    static func recognisePage(_ doc: PDFDocument, at index: Int, on queue: DispatchQueue,
                              recogniser: @escaping PageRecogniser) async -> Result<String, Error> {
        let box = UncheckedSendableBox(doc)
        return await withCheckedContinuation { continuation in
            queue.async {
                // Each page's bitmap (up to 64 MB) and Vision's buffers are
                // autoreleased; drain them per page so a long scan stays flat.
                let result: Result<String, Error> = autoreleasepool {
                    guard let page = box.value.page(at: index), let image = render(page) else { return .success("") }
                    let first = Result { try recogniser(image) }
                    if case .failure = first { return Result { try recogniser(image) } }
                    return first
                }
                continuation.resume(returning: result)
            }
        }
    }

    /// The page on white at about 2x, scaled down to stay within the pixel caps.
    static func render(_ page: PDFPage) -> CGImage? {
        guard let ref = page.pageRef else { return nil }
        var box = ref.getBoxRect(.cropBox)
        if ref.rotationAngle % 180 != 0 { box = CGRect(x: 0, y: 0, width: box.height, height: box.width) }
        guard box.width > 0, box.height > 0 else { return nil }
        var scale: CGFloat = 2
        scale = min(scale, maxRenderSide / max(box.width, box.height))
        scale = min(scale, (maxRenderPixels / (box.width * box.height)).squareRoot())
        let w = max(Int((box.width * scale).rounded()), 1), h = max(Int((box.height * scale).rounded()), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let target = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(target)
        ctx.concatenate(ref.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(ref)
        return ctx.makeImage()
    }

    /// Runs one prepared request on an image; `cpuOnly` keeps it off the Neural Engine.
    /// Tests inject a failing one; production uses `performVision`.
    typealias VisionPerform = @Sendable (_ request: VNRecognizeTextRequest, _ image: CGImage, _ cpuOnly: Bool) throws -> Void

    /// Blocks (VNImageRequestHandler.perform); never call from the cooperative pool.
    /// Not marked noasync: `extractRecognising` passes it as a function value.
    static func performVision(_ request: VNRecognizeTextRequest, _ image: CGImage, _ cpuOnly: Bool) throws {
        if cpuOnly, let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { return true } else { return false } }) {
            request.setComputeDevice(cpu, for: .main)
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    }

    /// One page's lines, top to bottom as Vision reports them.
    /// Blocks; never call from the cooperative pool. A Vision run waits on a
    /// semaphore, so on a 3-thread CI pool a few async callers deadlock the
    /// process (#227). Go through `extractRecognising`, or hop to a DispatchQueue.
    @available(*, noasync, message: "blocks; call the queue-based extract API or hop to a DispatchQueue")
    static func recognise(_ image: CGImage, perform: VisionPerform = performVision, onFallback: () -> Void = {},
                          readText: TextReader = readRecognisedText) throws -> String {
        // The Neural Engine run can fail transiently under load
        // (CRImageReaderError.e5rtError "e5rt_stream_completion_handler call
        // failed", 10; flake-pdf-01), and an immediate retry on the same engine
        // failed again. Try the CPU before reporting the page as failed.
        do { return try recognise(image, cpuOnly: false, perform: perform, readText: readText) }
        catch { onFallback(); return try recognise(image, cpuOnly: true, perform: perform, readText: readText) }
    }

    /// Blocks; never call from the cooperative pool (see `recognise(_:perform:onFallback:)`).
    @available(*, noasync, message: "blocks; call the queue-based extract API or hop to a DispatchQueue")
    static func recognise(_ image: CGImage, cpuOnly: Bool, perform: VisionPerform, readText: TextReader = readRecognisedText) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try perform(request, image, cpuOnly)
        return readText(request).joined(separator: "\n")
    }

    /// The lines of a performed request. Tests inject one, because a test
    /// can't fill in `VNRecognizeTextRequest.results`; production uses `readRecognisedText`.
    typealias TextReader = @Sendable (VNRecognizeTextRequest) -> [String]

    static let readRecognisedText: TextReader = { request in
        (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
#endif
}

/// PDFDocument isn't Sendable; one document is only read from one page
/// job at a time (the loop awaits each page before the next).
private final class UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
