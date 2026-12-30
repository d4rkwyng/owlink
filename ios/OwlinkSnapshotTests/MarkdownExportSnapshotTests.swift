import XCTest
import UIKit
import PDFKit
import WebKit
import CedricCore

@MainActor
final class MarkdownExportSnapshotTests: XCTestCase {
    override func setUp() async throws {
        MarkdownExportIOS.timeLimit = 180
    }

    override func tearDown() async throws {
        MarkdownExportIOS.timeLimit = 30
    }

    func testAnExportThatRunsOutOfTimeSaysSo() async throws {
        MarkdownExportIOS.timeLimit = 0.02
        let result = await withCheckedContinuation { continuation in
            MarkdownExportIOS.makePDF(html: "<p>Hello</p>", folder: nil, openedRoot: nil, vaultRoot: nil) { continuation.resume(returning: $0) }
        }
        XCTAssertThrowsError(try result.get()) {
            XCTAssertEqual($0.localizedDescription, "The PDF could not be made in time.")
        }
    }

    func testProseFontSettingsDefaultsAndLanguageSelection() {
        let defaults = AppSettings.defaults
        let oldEnabled = defaults.object(forKey: AppSettings.Key.useProseFont)
        let oldName = defaults.object(forKey: AppSettings.Key.proseFontName)
        let oldSize = defaults.object(forKey: AppSettings.Key.proseFontSize)
        let oldEditorSize = defaults.object(forKey: AppSettings.Key.fontSize)
        defer {
            restore(AppSettings.Key.useProseFont, oldEnabled)
            restore(AppSettings.Key.proseFontName, oldName)
            restore(AppSettings.Key.proseFontSize, oldSize)
            restore(AppSettings.Key.fontSize, oldEditorSize)
            AppSettings.post()
        }

        defaults.removeObject(forKey: AppSettings.Key.useProseFont)
        defaults.removeObject(forKey: AppSettings.Key.proseFontName)
        defaults.removeObject(forKey: AppSettings.Key.proseFontSize)
        defaults.removeObject(forKey: AppSettings.Key.fontSize)
        let traits = UITraitCollection(horizontalSizeClass: .compact)
        XCTAssertFalse(AppSettings.useProseFont)
        XCTAssertEqual(AppSettings.proseFontSize, 15)

        AppSettings.useProseFont = true
        let editorFont = AppSettings.font(for: traits)
        XCTAssertTrue(editorFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        XCTAssertEqual(AppSettings.font(for: .swift, traits: traits), editorFont)
        XCTAssertEqual(AppSettings.font(for: .markdown, traits: traits), AppSettings.proseFont(for: traits))
        XCTAssertEqual(AppSettings.font(for: .plain, traits: traits), AppSettings.proseFont(for: traits))

        AppSettings.proseFontName = ProseFont.systemSerif
        let serif = AppSettings.font(for: .markdown, traits: traits)
        let systemSerifName = UIFont.systemFont(ofSize: serif.pointSize).fontDescriptor.withDesign(.serif)?.postscriptName
        XCTAssertEqual(serif.fontDescriptor.postscriptName, systemSerifName)
        AppSettings.useProseFont = false
        XCTAssertEqual(AppSettings.font(for: .markdown, traits: traits), editorFont)
    }

    func testExportHTMLAndRenderedPDF() async throws {
        let markdown = "# Hello export"
        let html = await withCheckedContinuation { continuation in
            MarkdownExportIOS.renderPage(markdown: markdown, title: "Export", folder: nil) { page, _, _ in
                continuation.resume(returning: page)
            }
        }
        XCTAssertEqual(html, MarkdownExport.page(markdown: markdown, title: "Export"))
        XCTAssertTrue(html.contains("script-src 'none'"))

        let hostile = #"<script>alert(1)</script><img src="https://evil.example/t.png" onerror="alert(2)">Hello export"#
        let sandboxed = await withCheckedContinuation { continuation in
            MarkdownExportIOS.renderPage(markdown: hostile, title: "Export", folder: nil, remote: false) { page, _, _ in
                continuation.resume(returning: page)
            }
        }
        XCTAssertEqual(sandboxed, MarkdownExport.page(markdown: hostile, title: "Export", remote: false))
        XCTAssertFalse(sandboxed.localizedCaseInsensitiveContains("<script"))
        XCTAssertTrue(sandboxed.contains("default-src 'none'"))
        XCTAssertTrue(sandboxed.contains("connect-src 'none'"))

        let result = await withCheckedContinuation { continuation in
            MarkdownExportIOS.makePDF(html: sandboxed, folder: nil, openedRoot: nil, vaultRoot: nil) { result in
                continuation.resume(returning: result)
            }
        }
        let data = try result.get()
        XCTAssertTrue(data.starts(with: Data("%PDF".utf8)))
        XCTAssertFalse(data.isEmpty)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Hello export") == true)
    }

    private func render(_ markdown: String, folder: URL? = nil) async -> String {
        await withCheckedContinuation { continuation in
            MarkdownExportIOS.renderPage(markdown: markdown, title: "Export", folder: folder) { page, _, _ in
                continuation.resume(returning: page)
            }
        }
    }

    /// astra-36: a shared page is on its own, so its pictures have to be in it.
    func testASharedPageHoldsItsPictures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        try picture.write(to: folder.appendingPathComponent("a.png"))
        let shared = await withCheckedContinuation { continuation in
            MarkdownExportIOS.renderPage(markdown: "![A](a.png)", title: "Export", folder: folder, embedImages: true) { page, _, _ in
                continuation.resume(returning: page)
            }
        }
        XCTAssertTrue(shared.contains("data:image/png;base64," + picture.base64EncodedString()))
        XCTAssertFalse(shared.contains("a.png"))
    }

    private func pagedPDF(_ html: String, folder: URL? = nil) async throws -> (PDFDocument, MarkdownExportIOS.PDFLayout) {
        let result = await withCheckedContinuation { continuation in
            MarkdownExportIOS.makePagedPDF(html: html, folder: folder, openedRoot: nil, vaultRoot: nil) { result in
                continuation.resume(returning: result)
            }
        }
        let (data, layout) = try result.get()
        XCTAssertTrue(data.starts(with: Data("%PDF".utf8)))
        return (try XCTUnwrap(PDFDocument(data: data)), layout)
    }

    private func assertFullSizePages(_ pdf: PDFDocument, file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<pdf.pageCount {
            let box = pdf.page(at: i)!.bounds(for: .mediaBox)
            XCTAssertEqual(box.width, MarkdownExportIOS.pageWidth, accuracy: 1, "page \(i)", file: file, line: line)
            XCTAssertEqual(box.height, MarkdownExportIOS.pageHeight, accuracy: 1, "page \(i)", file: file, line: line)
        }
    }

    /// The last 6 points of the page, drawn: each row is one color (a short page's end isn't painted).
    private func rightMarginIsEmpty(_ page: PDFPage) throws -> Bool {
        let box = page.bounds(for: .mediaBox), width = 6, height = Int(box.height)
        var pixels = [UInt32](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: CGFloat(width) - box.width, y: 0)
            page.draw(with: .mediaBox, to: context)
        }
        return (0..<height).allSatisfy { row in Set(pixels[row * width..<(row + 1) * width]).count == 1 }
    }

    /// astra-358: what ran past the right edge of the page was not in the PDF.
    func testNothingIsLostAtTheRightEdgeOfAPDF() async throws {
        let code = (1...40).map { "word\($0)" }.joined(separator: " ")
        let cells = (1...24).map { "column\($0)" }
        let row = "| " + cells.joined(separator: " | ") + " |"
        let rule = "|" + String(repeating: " --- |", count: cells.count)
        let url = "https://example.com/" + String(repeating: "segment/", count: 25) + "END"
        let markdown = "# Wide\n\n```\n\(code) CODEEND\n```\n\n\(row)\n\(rule)\n\(row)\n\nSee \(url) here.\n\n| Short | Table |\n| --- | --- |\n| one | two |\n"
        let (pdf, _) = try await pagedPDF(await render(markdown))
        assertFullSizePages(pdf)
        // Every character drawn, with where it is: a line broken in the middle of a word still counts.
        var drawn = ""
        for i in 0..<pdf.pageCount {
            let page = pdf.page(at: i)!, box = page.bounds(for: .mediaBox), text = (page.string ?? "") as NSString
            for c in 0..<text.length {
                let r = page.characterBounds(at: c)
                if r.maxX <= box.maxX + 0.5, r.minX >= box.minX - 0.5 { drawn += text.substring(with: NSRange(location: c, length: 1)) }
            }
        }
        let flat = drawn.filter { !$0.isWhitespace }
        XCTAssertTrue(flat.contains("CODEEND"), "the end of a long code line")
        XCTAssertTrue(flat.contains("END"), "the end of a long link")
        // Narrow columns break their words by the letter, so the text alone doesn't show what was cut off: that would
        // cross the page's right margin (FIX: on an iPad the last column did).
        for i in 0..<pdf.pageCount { XCTAssertTrue(try rightMarginIsEmpty(pdf.page(at: i)!), "page \(i): something runs past the right margin") }
        XCTAssertGreaterThanOrEqual(flat.components(separatedBy: "24").count, 3, "the last column in both rows, in: \(drawn)")
        // GUARD: what fits is not broken up.
        XCTAssertTrue(drawn.contains("Short"))
    }

    /// astra-360: the page's own bottom padding got a blank page to itself.
    func testTheBottomPaddingGetsNoPageOfItsOwn() async throws {
        let h = MarkdownExportIOS.pageHeight
        var full = 0
        for lines in 42...56 {
            let code = (1...lines).map { "line \($0)" }.joined(separator: "\n")
            let (pdf, layout) = try await pagedPDF(await render("```\n\(code)\n```"))
            guard let last = layout.bottoms.max(), last <= h, layout.total > h else { continue }
            full += 1
            XCTAssertEqual(pdf.pageCount, 1, "\(lines) lines")
            XCTAssertTrue(pdf.page(at: 0)?.string?.contains("line \(lines)") == true)
            assertFullSizePages(pdf)
        }
        XCTAssertGreaterThan(full, 0, "no length filled the page")
    }

    /// astra-37: the text of a folded callout was not in the PDF.
    func testAFoldedCalloutIsOpenInThePDF() async throws {
        let (pdf, _) = try await pagedPDF(await render("Before\n\n> [!note]- Folded title\n> hiddenbody\n\nAfter\n"))
        let text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined()
        XCTAssertTrue(text.contains("Folded title"))
        XCTAssertTrue(text.contains("hiddenbody"), text)
    }

    func testPDFPagesAreCutBetweenBlocksAtFullPageSize() async throws {
        XCTAssertEqual(MarkdownExportIOS.pageHeight, (760 * 11 / 8.5).rounded())

        // Short: one page, padded to the full page size.
        let (short, shortLayout) = try await pagedPDF(await render("# Hello export"))
        XCTAssertEqual(short.pageCount, 1)
        XCTAssertEqual(shortLayout.cuts.count, 2)
        assertFullSizePages(short)

        // Tall: many headings and paragraphs, several pages, all full size.
        let tall = (1...40).map { "## Section \($0)\n\nParagraph \($0) of the tall export, with enough words to wrap across the page width at least once or twice in the preview style." }
            .joined(separator: "\n\n")
        let (pdf, layout) = try await pagedPDF(await render(tall))
        XCTAssertGreaterThan(layout.total, MarkdownExportIOS.pageHeight)
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 2)
        XCTAssertEqual(pdf.pageCount, layout.cuts.count - 1)
        XCTAssertEqual(layout.cuts, PageBreaks.cuts(total: layout.total, pageHeight: MarkdownExportIOS.pageHeight, boundaries: layout.bottoms))
        assertFullSizePages(pdf)
        // Every inner cut lies on a block bottom (each fits between blocks here).
        for cut in layout.cuts.dropFirst().dropLast() {
            XCTAssertTrue(layout.bottoms.contains(cut), "cut \(cut) is not a block bottom")
        }
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Section 1") == true)
        // The last heading can end the page before (on an iPad with iOS 26.0 it does), so only its paragraph is sure to be on the last one.
        XCTAssertTrue(pdf.page(at: pdf.pageCount - 1)?.string?.contains("Paragraph 40") == true)
        XCTAssertTrue(pdf.string?.contains("Section 40") == true)
    }

    func testBlockThatWouldNotFitMovesToTheNextPage() async throws {
        // A code block most of a page tall, then a long paragraph that
        // can't fit under it: the paragraph starts page 2, not page 1.
        let code = (1...38).map { "line \($0)" }.joined(separator: "\n")
        let paragraph = "SECONDBLOCK " + Array(repeating: "This paragraph is long enough that it cannot fit in what is left of the first page.", count: 25).joined(separator: " ")
        let (pdf, layout) = try await pagedPDF(await render("```\n\(code)\n```\n\n\(paragraph)"))
        let h = MarkdownExportIOS.pageHeight
        XCTAssertEqual(layout.cuts, PageBreaks.cuts(total: layout.total, pageHeight: h, boundaries: layout.bottoms))
        let firstBottom = try XCTUnwrap(layout.bottoms.min())
        XCTAssertGreaterThanOrEqual(firstBottom, h / 2, "the code block should be over half a page")
        XCTAssertLessThan(firstBottom, h, "the code block should fit on one page")
        XCTAssertGreaterThan(layout.total, h)
        XCTAssertEqual(layout.cuts[1], firstBottom)
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 2)
        let first = pdf.page(at: 0)?.string ?? ""
        XCTAssertTrue(first.contains("line 38"))
        XCTAssertFalse(first.contains("SECONDBLOCK"))
        XCTAssertTrue(pdf.page(at: 1)?.string?.contains("SECONDBLOCK") == true)
        assertFullSizePages(pdf)
    }

    func testPDFLinksIntoTheFolderAreRelinkedRelative() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("relink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "# Part\n".write(to: folder.appendingPathComponent("other.md"), atomically: true, encoding: .utf8)
        try "# Note\n".write(to: folder.appendingPathComponent("sub/note.md"), atomically: true, encoding: .utf8)
        let html = await render("[Other](other.md#part)\n\n[Note](sub/note.md)", folder: folder)
        let (pdf, _) = try await pagedPDF(html, folder: folder)
        let urls = (0..<pdf.pageCount).flatMap { pdf.page(at: $0)!.annotations.compactMap(\.url) }
        XCTAssertFalse(urls.contains { $0.scheme == PreviewFolder.scheme }, "\(urls)")
        let hrefs = urls.map(\.absoluteString)
        XCTAssertTrue(hrefs.contains("other.md#part"), "\(hrefs)")
        XCTAssertTrue(hrefs.contains("sub/note.md"), "\(hrefs)")
    }

    func testPDFRelinkKeepsFragmentAndSkipsOtherLinks() throws {
        let folder = URL(fileURLWithPath: "/tmp/notes/a", isDirectory: true)
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 100, height: 100)).pdfData { $0.beginPage() }
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        func link(_ s: String) -> PDFAnnotation {
            let a = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 10, height: 10), forType: .link, withProperties: nil)
            a.url = URL(string: s)
            page.addAnnotation(a)
            return a
        }
        let heading = link("cedric-doc://doc/tmp/notes/b/c.md#intro")
        let plain = link("cedric-doc://doc/tmp/notes/a/x%20y.md")
        let query = link("cedric-doc://doc/tmp/notes/a/report.html?order=17&n=a%26b#details")
        let web = link("https://example.com/p#q")
        MarkdownExportIOS.relink(page, savedIn: folder)
        XCTAssertEqual(heading.url?.absoluteString, "../b/c.md#intro")
        XCTAssertEqual(plain.url?.absoluteString, "x%20y.md")
        XCTAssertEqual(query.url?.absoluteString, "report.html?order=17&n=a%26b#details", "astra-361")
        XCTAssertEqual(web.url?.absoluteString, "https://example.com/p#q")
    }

    func testPDFExportWebViewKeepsJavaScriptOffAndNoScripts() async throws {
        var seen: [WKWebViewConfiguration] = []
        MarkdownExportIOS.probeConfiguration = { seen.append($0) }
        defer { MarkdownExportIOS.probeConfiguration = nil }
        _ = try await pagedPDF(await render("# Probe"))
        let configuration = try XCTUnwrap(seen.first)
        XCTAssertEqual(seen.count, 1)
        XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(configuration.userContentController.userScripts.isEmpty)
        XCTAssertNotNil(configuration.urlSchemeHandler(forURLScheme: PreviewFolder.scheme))
        // (WebKit has no way to list script message handlers; the export
        // configuration never adds one.)
    }

    /// astra-357: iOS Print / Export as PDF load a bare-name vault image
    /// that lives outside the note's folder, as the live preview does.
    func testPDFExportLoadsBareNameVaultImages() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("pdf-vault-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let root = temp.appendingPathComponent("vault", isDirectory: true)
        let folder = root.appendingPathComponent("notes", isDirectory: true)
        let images = root.appendingPathComponent("Images", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let image = images.appendingPathComponent("logo.png")
        try Self.pngData().write(to: image)

        let html = await render("![](logo.png)", folder: folder)
        XCTAssertTrue(html.contains("logo.png"), html)
        var probed: [PreviewFiles] = []
        MarkdownExportIOS.probeFiles = { probed.append($0) }
        defer { MarkdownExportIOS.probeFiles = nil }
        let result = await withCheckedContinuation { continuation in
            MarkdownExportIOS.makePagedPDF(html: html, folder: folder, openedRoot: root, vaultRoot: root) { result in
                continuation.resume(returning: result)
            }
        }
        _ = try result.get()
        let files = try XCTUnwrap(probed.first)
        XCTAssertNotNil(files.vault, "the export file handler needs the vault to find bare-name images")
        let page = try XCTUnwrap(PreviewFolder.pageURL(for: folder))
        let bare = try XCTUnwrap(URL(string: "logo.png", relativeTo: page)?.absoluteURL)
        XCTAssertEqual(files.file(for: bare)?.standardizedFileURL.path, image.standardizedFileURL.path)
    }

    /// A 4×4 red PNG.
    private static func pngData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        return renderer.pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }

    private func restore(_ key: String, _ value: Any?) {
        if let value { AppSettings.defaults.set(value, forKey: key) }
        else { AppSettings.defaults.removeObject(forKey: key) }
    }
}
