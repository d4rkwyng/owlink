import AppKit
import CedricCore
import PDFKit
import WebKit

/// File › Export as HTML… / Export as PDF…, and Edit › Copy as HTML /
/// Copy as Rich Text, for Markdown: the rendered document (as the preview
/// renders it, fenced code coloured) in a theme-neutral light style,
/// whatever theme the editor uses.
extension EditorWindowController {
    /// The document's name without its extension.
    var exportBaseName: String {
        MarkdownExport.baseName(displayName: doc.displayName)
    }

    /// A standalone page, light style, with no script: raw HTML blocks'
    /// `<script>`, frames and `on…=` handlers are removed (it is opened
    /// in a browser later), and a CSP forbids script as a second layer.
    /// So Mermaid blocks stay code and math stays TeX here, whatever the
    /// preview's Allow JavaScript (the PDF export follows it instead).
    /// Wikilinks and `![[embeds]]` resolve in `vault` and point at their
    /// files relative to the document's folder; notes are inlined.
    nonisolated static func exportPage(markdown: String, title: String, vault: WikiVault? = nil) -> String {
        MarkdownExport.page(markdown: markdown, title: title, vault: vault)
    }

    /// The selection's Markdown, or the whole document's.
    var exportSelectionMarkdown: String {
        let r = textView.selectedRange()
        let ns = textView.string as NSString
        return r.length > 0 ? ns.substring(with: r) : ns as String
    }

    /// What an export writes: Markdown, its name without the extension, and its folder.
    typealias ExportSource = (markdown: String, name: String, folder: URL?)

    /// This tab's document (the File menu); nil if it isn't Markdown.
    var documentExportSource: ExportSource? {
        guard doc.language == .markdown else { return nil }
        return (textView.string, exportBaseName, doc.fileURL?.deletingLastPathComponent())
    }

    /// The document the preview shows (its Export button): after a link,
    /// the linked one (astra-356).
    func previewExportSource() -> ExportSource? {
        guard let preview, let linked = preview.linked else { return preview?.isHome == false ? nil : documentExportSource }
        guard linked.language == .markdown else { return nil }
        return (linked.text, MarkdownExport.baseName(displayName: linked.url.lastPathComponent), linked.url.deletingLastPathComponent())
    }

    func exportHTML(_ source: ExportSource? = nil) {
        guard let (text, title, folder) = source ?? documentExportSource else { NSSound.beep(); return }
        let vault = PreviewController.exportVault(for: folder)
        // Rendered off the main thread (a crafted document must not hang
        // the app), then the save panel.
        MarkdownWork.run({ Self.exportPage(markdown: text, title: title, vault: vault) }) { [weak self] html in
            guard let self else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = title + ".html"
            if let folder { panel.directoryURL = folder }
            let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
                guard r == .OK, let url = panel.url else { return }
                self?.writeHTMLExport(html, to: url, folder: folder, vault: vault)
            }
            if let w = self.window { panel.beginSheetModal(for: w, completionHandler: done) } else { done(panel.runModal()) }
        }
    }

    func exportPDF(_ source: ExportSource? = nil) {
        guard let (text, title, folder) = source ?? documentExportSource else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = title + ".pdf"
        if let folder { panel.directoryURL = folder }
        // Diagrams and math are drawn when the preview's Allow JavaScript is on.
        let rich = preview?.liveDocumentJavaScript ?? false
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            MarkdownPDFExport.run(markdown: text, folder: folder, title: title, rich: rich, to: url) { error in
                if let error { self?.showSaveError(error, saving: url, offer: .none) }
            }
        }
        if let w = window { panel.beginSheetModal(for: w, completionHandler: done) } else { done(panel.runModal()) }
    }

    /// Beside the document the page keeps its pictures' paths; anywhere
    /// else they would be missing, so the page holds them (astra-36).
    func writeHTMLExport(_ html: String, to url: URL, folder: URL?, vault: WikiVault?, done: (@MainActor () -> Void)? = nil) {
        guard let folder, !MarkdownExport.keepsImagePaths(savedAt: url, documentFolder: folder) else {
            writeExport(Data(html.utf8), to: url)
            done?()
            return
        }
        let openedRoot = PreviewController.openedRoot(for: folder)
        MarkdownWork.run({ MarkdownExport.embeddingImages(html, folder: folder, openedRoot: openedRoot, vault: vault) }) { [weak self] page in
            self?.writeExport(Data(page.utf8), to: url)
            done?()
        }
    }

    private func writeExport(_ data: Data, to url: URL) {
        do { try DocumentWrite.write(data, to: url) } catch { showSaveError(error, saving: url, offer: .none) }
    }

    /// Edit › Copy as HTML: the rendered HTML of the selection (or the
    /// whole document), as text. Rendered off the main thread; `done`
    /// runs once the pasteboard has it, or once this copy is no longer
    /// the one that should write (the pasteboard changed, or another tab
    /// is in front).
    func copyAsHTML(done: (@MainActor () -> Void)? = nil) {
        guard doc.language == .markdown else { NSSound.beep(); return }
        let write = PasteboardWrite(changeCount: NSPasteboard.general.changeCount)
        let md = exportSelectionMarkdown
        let vault = PreviewController.exportVault(for: doc.fileURL?.deletingLastPathComponent())
        MarkdownWork.run({ HTMLScrub.noScript(Markdown.render(md, options: .export(vault: vault))) }) { [weak self] html in
            guard let self, self.pasteboardWriteIsCurrent(write) else { done?(); return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(html, forType: .string)
            done?()
        }
    }

    /// Edit › Copy as Rich Text: the rendered selection (or document) as
    /// RTF and HTML for mail, notes and word processors, and its plain text.
    /// AppKit's HTML importer stays on the main thread (off it, it sometimes
    /// returned nothing). The vault's note-name index does not: a document
    /// with `[[wikilinks]]` reuses the preview's index when that is already
    /// built, and otherwise builds it on a background queue before the
    /// pasteboard is written. With no wikilinks, `done` runs synchronously.
    /// The async completion writes only when the general pasteboard's
    /// change count is still what it was when this request started (no
    /// copy has happened since, in this app or any other) and this tab
    /// is still the active one.
    func copyAsRichText(done: (@MainActor () -> Void)? = nil) {
        guard doc.language == .markdown else { NSSound.beep(); done?(); return }
        // Taken now, before the background index walk. A later copy — plain
        // AppKit included — advances this count before the completion writes.
        let write = PasteboardWrite(changeCount: NSPasteboard.general.changeCount)
        let markdown = exportSelectionMarkdown
        let title = exportBaseName
        let folder = doc.fileURL?.deletingLastPathComponent()
        if let ready = preview?.vaultReadyForExport(of: folder) {
            writeRichText(markdown: markdown, title: title, vault: ready)
            done?()
            return
        }
        let vault = PreviewController.exportVault(for: folder)
        // No names to look up: render here. The checks read the pasteboard as soon as `done` returns.
        guard let vault, markdown.contains("[[") else {
            writeRichText(markdown: markdown, title: title, vault: vault)
            done?()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            vault.prepareIndex()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { done?(); return }
                    self.writeRichText(markdown: markdown, title: title, vault: vault, write: write)
                    done?()
                }
            }
        }
    }

    /// The pasteboard's change count is still the one this copy recorded, and this tab is still active.
    private func pasteboardWriteIsCurrent(_ write: PasteboardWrite) -> Bool {
        let active = (NSApp.delegate as? AppDelegate)?.currentTab === self
        return write.allowsWrite(changeCount: NSPasteboard.general.changeCount, documentIsActive: active)
    }

    /// Renders `markdown` and puts RTF, HTML and plain text on the pasteboard.
    /// Main thread only: AppKit's HTML importer runs there. The importer is
    /// given `RichCopyHTML` only (an allowlist rebuild: bare tags, `a href`
    /// and local or `data:` `img src`), never the scrub's output: the system
    /// importer fetches remote resources that the scrub misses. When `write` is
    /// set (an async copy), the pasteboard is written only if that change
    /// count is still current and this tab is still active — checked after
    /// the HTML import, which can spin the run loop.
    private func writeRichText(markdown: String, title: String, vault: WikiVault?, write: PasteboardWrite? = nil) {
        let (page, pasted) = RichCopyHTML.pages(markdown: markdown, vault: vault)
        guard let attributed = NSAttributedString(html: Data(page.utf8), options: [.characterEncoding: String.Encoding.utf8.rawValue],
                                                  documentAttributes: nil) else { NSSound.beep(); return }
        if let write, !pasteboardWriteIsCurrent(write) { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        if let rtf = try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                                          documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            item.setData(rtf, forType: .rtf)
        }
        item.setString(pasted, forType: .html)
        item.setString(attributed.string, forType: .string)
        pb.writeObjects([item])
    }
}

/// Markdown work kept off the main thread (Copy as HTML, export): a
/// crafted document can take a while and must not beachball the app. A
/// thread of its own with a main-thread-sized stack, as rendering recurses
/// into nested lists and quotes.
enum MarkdownWork {
    static func run(_ work: @escaping @Sendable () -> String, then: @escaping @MainActor @Sendable (String) -> Void) {
        let t = Thread {
            let result = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { then(result) } }
        }
        t.stackSize = 8 << 20
        t.qualityOfService = .userInitiated
        t.start()
    }
}

/// Renders the Markdown in an offscreen preview (light style, same rules:
/// no page script, no network, files from the document's folder only) and
/// writes it, paginated between blocks, to a PDF file. `rich` (the tab's
/// Allow JavaScript is on): Mermaid diagrams and math are drawn, by the
/// bundled scripts alone (the policy lets no other script run), and the
/// page is printed once they are done.
@MainActor
final class MarkdownPDFExport: NSObject {
    private static var running: [MarkdownPDFExport] = []
    private let preview = PreviewController()
    private let window: NSWindow
    private let url: URL
    /// The file already at `url` when the export began.
    private let before: DiskStamp?
    private let done: (Error?) -> Void
    private var finished = false

    private init(url: URL, done: @escaping (Error?) -> Void) {
        self.url = url
        before = DiskStamp.of(url)
        self.done = done
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: Self.pageWidth, height: Self.pageHeight), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init()
        // The window keeps its own content view for its whole life; the web
        // view is a subview, taken out (never swapped out) at the end.
        // (Replacing the content view under a WKWebView traps in WebKit's
        // window-visibility observer.)
        preview.webView.frame = window.contentView?.bounds ?? .zero
        preview.webView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(preview.webView)
    }

    static func run(markdown: String, folder: URL?, title: String, rich: Bool = false, to url: URL, done: @escaping (Error?) -> Void) {
        let job = MarkdownPDFExport(url: url, done: done)
        running.append(job)
        job.preview.exportLinks = true
        job.preview.bundledScriptsOnly = true
        job.preview.allowJavaScript = rich
        job.preview.onLoaded = { [weak job] in
            // Let images settle a moment (and diagrams draw) before printing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { job?.waitForRich(until: Date().addingTimeInterval(richDeadline)) }
        }
        job.preview.show(text: markdown, language: .markdown, palette: EditorPalettes.light, baseURL: folder)
        // Never hang: give up after 30 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak job] in
            job?.finish(NSError(domain: "Cedric", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The PDF could not be made in time.")]))
        }
    }

    /// A page: US Letter's proportions at the page's 760-point width.
    static let pageWidth: CGFloat = 760
    static var pageHeight: CGFloat { (pageWidth * 11 / 8.5).rounded() }

    /// How long diagrams and math may take to draw (a check shortens it).
    static var richDeadline: TimeInterval = 15

    /// Why no PDF was made when the page's diagrams and math didn't finish.
    /// (The save alert shows the failure reason: SaveFailure.)
    static var richTimeoutError: NSError {
        let why = String(localized: "The diagrams and math in this document didn’t finish drawing in time, so no PDF was saved. Try again, or turn off Allow JavaScript in the preview to export the diagram source and TeX as text.")
        return NSError(domain: "Cedric", code: 2, userInfo: [NSLocalizedDescriptionKey: why, NSLocalizedFailureReasonErrorKey: why])
    }

    /// Prints once the page's diagrams and math are drawn (PreviewRich's
    /// done mark); at once when it has none. At `deadline` with drawing
    /// still outstanding, no PDF is written: the export fails with
    /// `richTimeoutError` (Astra review, 0.6 batch 4), rather than saving
    /// a page of half-drawn diagrams or raw source as a success.
    private func waitForRich(until deadline: Date) {
        guard !finished else { return }
        guard !preview.lastNeeds.isEmpty else { print(); return }
        preview.webView.evaluateJavaScript("document.documentElement.getAttribute('\(PreviewRich.doneAttribute)')", in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, !self.finished else { return }
                if case .success(let v) = result, v as? String == "done" { self.print() }
                else if Date() >= deadline { self.finish(Self.richTimeoutError) }
                else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitForRich(until: deadline) } }
            }
        }
    }

    /// Pages cut between blocks (never through a line where a block
    /// boundary fits), each made with createPDF and joined. (WebKit's
    /// print operation needs a print session on screen; createPDF doesn't.)
    private func print() {
        let h = Self.pageHeight
        let js = """
        (() => { \(PDFFit.script)
          \(PageBreaks.blocksScript)
          return [document.documentElement.scrollHeight, \(PageBreaks.contentEndScript), out, heads]; })()
        """
        guard !finished else { return }
        preview.webView.evaluateJavaScript(js, in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, !self.finished else { return }
                var total = h
                var bottoms: [CGFloat] = []
                var end: CGFloat?
                if case .success(let v) = result, let a = v as? [Any] {
                    total = CGFloat((a.first as? NSNumber)?.doubleValue ?? Double(h))
                    let numbers = { (v: Any) in ((v as? [Any]) ?? []).compactMap { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } } }
                    if a.count == 4 {
                        end = (a[1] as? NSNumber).map { CGFloat($0.doubleValue) }
                        bottoms = PageBreaks.keepingHeadings(numbers(a[2]), headings: numbers(a[3]), pageHeight: h)
                    }
                }
                self.makePages(PageBreaks.cuts(total: total, pageHeight: h, boundaries: bottoms, contentEnd: end))
            }
        }
    }

    private func makePages(_ cuts: [CGFloat]) {
        let doc = PDFDocument()
        var k = 0
        @MainActor func next() {
            guard k + 1 < cuts.count else {
                guard let data = doc.dataRepresentation() else { finish(CocoaError(.fileWriteUnknown)); return }
                do { try DocumentWrite.writeExport(data, to: url, before: before); finish(nil) } catch { finish(error) }
                return
            }
            let y0 = cuts[k], y1 = cuts[k + 1]
            k += 1
            let config = WKPDFConfiguration()
            config.rect = CGRect(x: 0, y: y0, width: Self.pageWidth, height: y1 - y0)
            preview.webView.createPDF(configuration: config) { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self, !self.finished else { return }
                    guard case .success(let data) = result, let part = PDFDocument(data: data), let page = part.page(at: 0) else {
                        if case .failure(let e) = result { self.finish(e) } else { self.finish(CocoaError(.fileWriteUnknown)) }
                        return
                    }
                    // Every page the same size, content at the top.
                    let box = page.bounds(for: .mediaBox)
                    let full = Self.pageHeight
                    if box.height < full {
                        page.setBounds(NSRect(x: box.minX, y: box.maxY - full, width: box.width, height: full), for: .mediaBox)
                    }
                    Self.relink(page, savedIn: self.url.deletingLastPathComponent())
                    doc.insert(page, at: doc.pageCount)
                    next()
                }
            }
        }
        next()
    }

    /// The page's links into the app (`cedric-doc:`, as WebKit resolves a
    /// relative link against the preview's base) made relative to the
    /// folder the PDF is saved in, so they still work beside the files.
    static func relink(_ page: PDFPage, savedIn folder: URL) {
        for a in page.annotations {
            guard let u = a.url, u.scheme == PreviewFolder.scheme, let rel = PreviewFolder.relativeLink(for: u, from: folder) else { continue }
            a.url = URL(string: rel)
        }
    }

    /// Ends the job (once): stops the page, takes the web view out of the
    /// window, and lets the window go on the next turn of the run loop,
    /// after WebKit is done with this one. Always on the main thread.
    private func finish(_ error: Error?) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !finished else { return }
        finished = true
        preview.onLoaded = nil
        preview.webView.stopLoading()
        preview.webView.removeFromSuperview()
        done(error)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.window.orderOut(nil)
                Self.running.removeAll { $0 === self }
            }
        }
    }

    /// Exports still running (for the checks).
    static var runningCount: Int { running.count }
}
