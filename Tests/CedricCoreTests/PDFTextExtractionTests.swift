#if canImport(PDFKit)
import Foundation
import Testing
import CoreGraphics
import CoreText
import PDFKit
#if canImport(Vision)
import Vision
#endif
@testable import CedricCore

@Suite struct PDFTextExtractionTests {
    // MARK: pure classification

    @Test func classifiesEachOutcome() {
        #expect(PDFTextExtraction.classify(loaded: false, isLocked: false, pageCount: 0, string: nil) == .unreadable)
        #expect(PDFTextExtraction.classify(loaded: true, isLocked: true, pageCount: 3, string: nil) == .locked)
        #expect(PDFTextExtraction.classify(loaded: true, isLocked: false, pageCount: 0, string: "") == .noPages)
        #expect(PDFTextExtraction.classify(loaded: true, isLocked: false, pageCount: 2, string: nil) == .noTextLayer)
        #expect(PDFTextExtraction.classify(loaded: true, isLocked: false, pageCount: 2, string: " \n\t ") == .noTextLayer)
        #expect(PDFTextExtraction.classify(loaded: true, isLocked: false, pageCount: 1, string: "a\r\nb") == .text("a\nb"))
    }

    // MARK: generated PDFs

    private func makePDF(_ draw: (CGContext) -> Void) -> Data {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data)!
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        draw(ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    private func textPDF() -> Data {
        makePDF { ctx in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Hello owl PDF"))
            ctx.textPosition = CGPoint(x: 20, y: 150)
            CTLineDraw(line, ctx)
        }
    }

    /// Pages that are only a filled rectangle (an image-like page with no text layer).
    private func imageOnlyPDF() -> Data {
        makePDF { ctx in
            let cs = CGColorSpaceCreateDeviceRGB()
            let px = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            px.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            px.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            ctx.draw(px.makeImage()!, in: CGRect(x: 10, y: 10, width: 280, height: 280))
        }
    }

    /// A text PDF encrypted with a user password, so it opens locked.
    private func lockedPDF() -> Data {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data)!
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let info: [CFString: Any] = [kCGPDFContextUserPassword: "owl", kCGPDFContextOwnerPassword: "owl-owner"]
        let ctx = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary)!
        ctx.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Secret owl PDF"))
        ctx.textPosition = CGPoint(x: 20, y: 150)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    @Test func passwordProtectedPDFIsLocked() async throws {
        let url = try write(lockedPDF(), "locked.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(PDFDocument(url: url)?.isLocked == true, "fixture must really be encrypted")
        #expect(PDFTextExtraction.extract(url: url) == .locked)
        #expect(await PDFTextExtraction.extractRecognising(url: url) == .locked)
        // opus-30: with the password that unlocked it in the viewer, its text.
        #expect(await PDFTextExtraction.extractRecognising(url: url, password: "wrong") == .locked)
        guard case .text(let s) = await PDFTextExtraction.extractRecognising(url: url, password: "owl") else {
            Issue.record("expected text"); return
        }
        #expect(s.contains("Secret owl PDF"))
    }

    private func write(_ data: Data, _ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pdftext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test func textPDFGivesItsText() throws {
        let url = try write(textPDF(), "t.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        guard case .text(let s) = PDFTextExtraction.extract(url: url) else {
            Issue.record("expected text"); return
        }
        #expect(s.contains("Hello owl PDF"))
    }

    @Test func imageOnlyPDFHasNoTextLayer() throws {
        let url = try write(imageOnlyPDF(), "scan.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(PDFTextExtraction.extract(url: url) == .noTextLayer)
    }

    @Test func notAPDFOrMissingIsUnreadable() throws {
        let url = try write(Data("not a pdf".utf8), "x.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(PDFTextExtraction.extract(url: url) == .unreadable)
        #expect(PDFTextExtraction.extract(url: url.deletingLastPathComponent().appendingPathComponent("gone.pdf")) == .unreadable)
    }

    // MARK: recognition (scans)

    /// A page that is one bitmap of `lines` drawn in large black type on white:
    /// no text layer, so only recognition can read it.
    private func scannedPDF(pages: [[String]]) -> Data {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data)!
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for lines in pages {
            let cs = CGColorSpaceCreateDeviceRGB()
            let bmp = CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            bmp.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            bmp.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
            bmp.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            let font = CTFontCreateWithName("Helvetica" as CFString, 72, nil)
            for (n, text) in lines.enumerated() {
                let attr = NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                ])
                bmp.textPosition = CGPoint(x: 80, y: 1300 - CGFloat(n) * 160)
                CTLineDraw(CTLineCreateWithAttributedString(attr), bmp)
            }
            ctx.beginPDFPage(nil)
            ctx.draw(bmp.makeImage()!, in: box)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// flake-19 diagnostic (test-only): on a miss, name the outcome case and redo each
    /// page's Vision pass directly, since PDFTextExtraction.recognise swallows Vision's
    /// error into "". Runs only after a failure, so a pass costs nothing.
    private func ocrDiagnosis(_ outcome: PDFTextOutcome, _ url: URL) -> String {
        var parts = ["outcome=\(outcome)"]
        #if canImport(Vision)
        guard let doc = PDFDocument(url: url) else { return (parts + ["reopen failed"]).joined(separator: "; ") }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { parts.append("p\(i): no page"); continue }
            guard let image = PDFTextExtraction.render(page) else { parts.append("p\(i): render nil"); continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                parts.append("p\(i): \(image.width)x\(image.height) retry ok, \(lines.count) lines: \(lines.prefix(3))")
            } catch {
                let e = error as NSError
                parts.append("p\(i): \(image.width)x\(image.height) Vision error \(e.domain) \(e.code): \(e.localizedDescription)")
            }
        }
        #endif
        return parts.joined(separator: "; ")
    }

    @Test func scannedPDFHasNoTextLayerButIsRecognised() async throws {
        let url = try write(scannedPDF(pages: [["Hello owl scanner", "Quick brown fox"]]), "scan.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(PDFTextExtraction.extract(url: url) == .noTextLayer)
        let outcome = await PDFTextExtraction.extractRecognising(url: url)
        guard case .recognised(let r) = outcome else {
            Issue.record("expected recognised text; \(ocrDiagnosis(outcome, url))"); return
        }
        let lower = r.text.lowercased()
        #expect(lower.contains("hello"))
        #expect(lower.contains("owl"))
        #expect(lower.contains("scanner"))
        #expect(lower.contains("fox"))
        #expect(r.pagesRead == 1 && r.pageCount == 1 && !r.truncated)
    }

    @Test func recognisedPagesAreJoinedWithABlankLineAndReportProgress() async throws {
        let url = try write(scannedPDF(pages: [["First page apple"], ["Second page banana"]]), "two.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let seen = Locked<[[Int]]>([])
        let outcome = await PDFTextExtraction.extractRecognising(url: url) { done, total in seen.append([done, total]) }
        guard case .recognised(let r) = outcome else {
            Issue.record("expected recognised text; \(ocrDiagnosis(outcome, url))"); return
        }
        let lower = r.text.lowercased()
        #expect(lower.contains("apple") && lower.contains("banana"))
        #expect(r.text.contains("\n\n"))
        #expect(seen.value == [[0, 2], [1, 2], [2, 2]])
    }

    /// `contains` still passes if pages are joined backwards. The ranges must
    /// increase in document order.
    @Test func recognisedPagesKeepDocumentOrder_FIX() async throws {
        let url = try write(scannedPDF(pages: [["Alpha first apple"], ["Bravo second banana"], ["Charlie third cherry"]]), "order.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outcome = await PDFTextExtraction.extractRecognising(url: url)
        guard case .recognised(let r) = outcome else {
            Issue.record("expected recognised text; \(ocrDiagnosis(outcome, url))"); return
        }
        let lower = r.text.lowercased()
        let apple = try #require(lower.range(of: "apple"))
        let banana = try #require(lower.range(of: "banana"))
        let cherry = try #require(lower.range(of: "cherry"))
        #expect(apple.lowerBound < banana.lowerBound && banana.lowerBound < cherry.lowerBound)
    }

    /// The whole page sequence, not first occurrences: pages are neither in
    /// text order nor in length order (so a sort cannot pass), and each page
    /// carries one unique token, so a page repeated or dropped shows up too.
    @Test func recognisedPageSequenceIsExactlyTheDocumentOrder_FIX() async throws {
        let url = try write(scannedPDF(pages: [["Zulu apple"], ["Alpha banana"], ["Mike cherry"]]), "sequence.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outcome = await PDFTextExtraction.extractRecognising(url: url)
        guard case .recognised(let r) = outcome else {
            Issue.record("expected recognised text; \(ocrDiagnosis(outcome, url))"); return
        }
        let tokens = ["apple", "banana", "cherry"]
        let sequence = r.text.lowercased().components(separatedBy: "\n\n").map { page in
            tokens.filter { page.contains($0) }.joined(separator: "+")
        }
        #expect(sequence == tokens, "page sequence \(sequence)")
    }

    @Test func pageCapTruncatesAndSaysSo() async throws {
        let url = try write(scannedPDF(pages: [["Alpha one"], ["Bravo two"], ["Charlie three"]]), "three.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 2)
        guard case .recognised(let r) = outcome else {
            Issue.record("expected recognised text; \(ocrDiagnosis(outcome, url))"); return
        }
        #expect(r.pagesRead == 2 && r.pageCount == 3 && r.truncated)
        #expect(!r.text.lowercased().contains("charlie"))
    }

    @Test func blankScanIsNothingRecognised() async throws {
        let url = try write(scannedPDF(pages: [[]]), "blank.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(await PDFTextExtraction.extractRecognising(url: url) == .nothingRecognised(pagesRead: 1, pageCount: 1))
    }

    /// The page cap stopped before the last page: "no text" must be able to say so.
    @Test func noTextOnTheFirstPagesSaysHowManyWereRead() async throws {
        let url = try write(scannedPDF(pages: [[], [], ["Charlie"]]), "blankstart.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 2, recogniser: { _ in "" }, progress: { _, _ in })
        #expect(outcome == .nothingRecognised(pagesRead: 2, pageCount: 3))
    }

    private struct VisionBoom: Error {}

    @Test func pageThatFailsOnceIsRetriedAndRecognised() async throws {
        let url = try write(scannedPDF(pages: [["Hello owl retry"]]), "retry.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let calls = Locked<Int>(0)
        let visionError = Locked<String>("none")
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 10, recogniser: { image in
            calls.set(calls.value + 1)
            if calls.value == 1 { throw VisionBoom() }
            do { return try PDFTextExtraction.recognise(image) } catch { visionError.set("\(error as NSError)"); throw error }
        }, progress: { _, _ in })
        guard case .recognised(let r) = outcome else { Issue.record("expected recognised, got \(outcome); real Vision error: \(visionError.value)"); return }
        #expect(r.text.lowercased().contains("retry"))
        #expect(calls.value == 2)
    }

    @Test func pageThatAlwaysFailsIsRecognitionFailedNotNothingRecognised() async throws {
        let url = try write(scannedPDF(pages: [["First ok"], ["Second fails"]]), "fail.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let calls = Locked<Int>(0)
        let visionError = Locked<String>("none")
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 10, recogniser: { image in
            calls.set(calls.value + 1)
            // Page 1 reads fine; every attempt on page 2 throws.
            if calls.value >= 2 { throw VisionBoom() }
            do { return try PDFTextExtraction.recognise(image) } catch { visionError.set("\(error as NSError)"); throw error }
        }, progress: { _, _ in })
        #expect(outcome == .recognitionFailed(page: 2), "real Vision error: \(visionError.value)")
        if case .nothingRecognised = outcome { Issue.record("a failure read as no text") }
        #expect(calls.value == 3, "page 1 once, page 2 twice (one retry), then stop")
    }

    #if canImport(Vision)
    private final class ImageBox: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    /// `PDFTextExtraction.recognise` blocks (Vision waits on a semaphore); an
    /// async test must never call it on the cooperative pool, where a 3-thread
    /// CI runner deadlocks (#227). Production runs it on its own queue; so do these.
    private func recogniseOffPool(_ image: CGImage, perform: @escaping PDFTextExtraction.VisionPerform,
                                  readText: @escaping PDFTextExtraction.TextReader = PDFTextExtraction.readRecognisedText) async throws -> String {
        let box = ImageBox(image)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try PDFTextExtraction.recognise(box.image, perform: perform, readText: readText) })
            }
        }
    }

    /// flake-pdf-01: on geonosis under load the Neural Engine run fails
    /// (CRImageReaderError.e5rtError "e5rt_stream_completion_handler call
    /// failed", 10) and the immediate retry went back to the same engine.
    /// A Neural Engine failure must fall back to the CPU, not fail the page.
    @Test func recogniseFallsBackToTheCPUWhenTheNeuralEngineRunFails() async throws {
        let url = try write(scannedPDF(pages: [["Hello owl cpu"]]), "cpu.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let image = try #require(PDFTextExtraction.render(page))
        let modes = Locked<[Bool]>([])
        let text = try await recogniseOffPool(image, perform: { request, img, cpuOnly in
            modes.set(modes.value + [cpuOnly])
            if !cpuOnly { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 10) }
            try PDFTextExtraction.performVision(request, img, cpuOnly)
        })
        #expect(modes.value == [false, true], "first the default engine, then CPU only")
        #expect(text.lowercased().contains("hello"), "CPU run read the page: \(text)")
    }

    /// The fallback is logged once per document, not per page.
    @Test func aDocumentWithThreeFallbackPagesLogsOnce() async throws {
        let url = try write(scannedPDF(pages: [["One"], ["Two"], ["Three"]]), "three-fb.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let logged = Locked<[Int]>([])
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 10, perform: { request, img, cpuOnly in
            if !cpuOnly { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 10) }
            try PDFTextExtraction.performVision(request, img, cpuOnly)
        }, onCPUFallback: { logged.set(logged.value + [$0]) }, progress: { _, _ in })
        guard case .recognised(let r) = outcome else { Issue.record("expected recognised, got \(outcome)"); return }
        #expect(r.pagesRead == 3)
        #expect(logged.value == [3], "one log line for the document, naming 3 pages")
    }

    /// flake-pdf-04: a page whose CPU run fails once too is tried again from the start, and falls
    /// back twice. The log names pages, not attempts.
    @Test func aPageThatFallsBackTwiceCountsAsOnePage() async throws {
        let url = try write(scannedPDF(pages: [["One"], ["Two"]]), "twice-fb.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let logged = Locked<[Int]>([])
        let modes = Locked<[Bool]>([])
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 10, perform: { _, _, cpuOnly in
            let firstCPURun = cpuOnly && !modes.value.contains(true)
            modes.set(modes.value + [cpuOnly])
            if !cpuOnly || firstCPURun { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 10) }
        }, onCPUFallback: { logged.set(logged.value + [$0]) }, readText: stubbedLines(["One", "Two"]), progress: { _, _ in })
        guard case .recognised(let r) = outcome else { Issue.record("expected recognised, got \(outcome)"); return }
        #expect(r.text == "One\n\nTwo")
        #expect(modes.value == [false, true, false, true, false, true], "page 1: both engines, twice; page 2: both, once")
        #expect(logged.value == [2], "two pages fell back")
    }

    /// flake-pdf-03: Vision is stubbed here (only `perform` and `readText`), so a Neural Engine
    /// failure under parallel load can't add a CPU retry; page selection, fallback and logging are real.
    /// `readText` hands out one line per page, in page order (pages run one at a time).
    private func stubbedLines(_ lines: [String]) -> PDFTextExtraction.TextReader {
        let next = Locked<Int>(0)
        return { _ in
            let i = next.value
            next.set(i + 1)
            return i < lines.count ? [lines[i]] : []
        }
    }

    @Test func aDocumentThatNeverFallsBackLogsNothing() async throws {
        let url = try write(scannedPDF(pages: [["One"], ["Two"]]), "no-fb.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let logged = Locked<[Int]>([])
        let modes = Locked<[Bool]>([])
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 10, perform: { _, _, cpuOnly in
            modes.set(modes.value + [cpuOnly])
        }, onCPUFallback: { logged.set(logged.value + [$0]) }, readText: stubbedLines(["One", "Two"]), progress: { _, _ in })
        guard case .recognised(let r) = outcome else { Issue.record("expected recognised, got \(outcome)"); return }
        #expect(r.text == "One\n\nTwo")
        #expect(modes.value == [false, false], "one default-engine run per page")
        #expect(logged.value.isEmpty)
    }

    /// The Neural Engine run fails once; that page is retried on the CPU, the text is still read,
    /// and the document logs one fallback.
    @Test func aNeuralEngineFailureRetriesOnTheCPULogsOnceAndStillReadsTheText() async throws {
        let url = try write(scannedPDF(pages: [["One"], ["Two"]]), "one-fb.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let logged = Locked<[Int]>([])
        let modes = Locked<[Bool]>([])
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 10, perform: { _, _, cpuOnly in
            let first = modes.value.isEmpty
            modes.set(modes.value + [cpuOnly])
            if first && !cpuOnly { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 10) }
        }, onCPUFallback: { logged.set(logged.value + [$0]) }, readText: stubbedLines(["One", "Two"]), progress: { _, _ in })
        guard case .recognised(let r) = outcome else { Issue.record("expected recognised, got \(outcome)"); return }
        #expect(r.text == "One\n\nTwo")
        #expect(modes.value == [false, true, false], "page 1: engine then CPU; page 2: engine only")
        #expect(logged.value == [1], "one log line, naming the one page that fell back")
    }

    @Test func recogniseThrowsWhenTheCPURunFailsToo() async throws {
        let url = try write(scannedPDF(pages: [["Hello owl cpu"]]), "cpu2.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let image = try #require(PDFTextExtraction.render(page))
        await #expect(throws: VisionBoom.self) {
            _ = try await recogniseOffPool(image, perform: { _, _, _ in throw VisionBoom() })
        }
    }

    @Test func aWorkingEngineIsRunOnceAndNeverFallsBack() async throws {
        let url = try write(scannedPDF(pages: [["Hello owl cpu"]]), "cpu3.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let image = try #require(PDFTextExtraction.render(page))
        let modes = Locked<[Bool]>([])
        // Vision is stubbed: a real run can fail under load and add a CPU run (flake-pdf-04).
        let text = try await recogniseOffPool(image, perform: { _, _, cpuOnly in
            modes.set(modes.value + [cpuOnly])
        }, readText: stubbedLines(["Hello owl cpu"]))
        #expect(modes.value == [false])
        #expect(text == "Hello owl cpu")
    }
    #endif

    @Test func blankPageWithWorkingRecogniserStaysNothingRecognised() async throws {
        let url = try write(scannedPDF(pages: [[]]), "blank2.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 10, recogniser: { _ in "" }, progress: { _, _ in })
        #expect(outcome == .nothingRecognised(pagesRead: 1, pageCount: 1))
    }

    @Test func textLockedAndUnreadableSkipRecognition() async throws {
        let t = try write(textPDF(), "t.pdf")
        defer { try? FileManager.default.removeItem(at: t.deletingLastPathComponent()) }
        guard case .text(let s) = await PDFTextExtraction.extractRecognising(url: t) else { Issue.record("expected text"); return }
        #expect(s.contains("Hello owl PDF"))
        let bad = try write(Data("not a pdf".utf8), "x.pdf")
        defer { try? FileManager.default.removeItem(at: bad.deletingLastPathComponent()) }
        #expect(await PDFTextExtraction.extractRecognising(url: bad) == .unreadable)
    }

    @Test func cancellingStopsBetweenPages() async throws {
        let url = try write(scannedPDF(pages: [["One"], ["Two"], ["Three"], ["Four"]]), "four.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let started = Locked<Int>(0)
        let task = Task.detached {
            await PDFTextExtraction.extractRecognising(url: url) { done, _ in started.set(done + 1) }
        }
        // Cancel as soon as the first page has begun.
        while started.value == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(started.value < 4)
    }

    @Test func cancellingALongScanReturnsPromptly() async throws {
        let url = try write(scannedPDF(pages: (1...30).map { ["Page \($0)"] }), "thirty.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let started = Locked<Int>(0)
        let task = Task.detached {
            await PDFTextExtraction.extractRecognising(url: url) { done, _ in started.set(done + 1) }
        }
        while started.value == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        let outcome = await task.value
        let took = clock.now - start
        #expect(outcome == .cancelled)
        // Promptness is structural: only the page in flight finishes. Wall
        // time per page varies widely (a CI simulator's Vision took ~15 s for
        // one page under parallel tests), so the clock bound only guards
        // against reading the other 28+ pages.
        #expect(started.value <= 2, "stops at the next page boundary, started \(started.value)")
        #expect(took < .seconds(60), "took \(took)")
    }

    @Test func alreadyCancelledTaskReadsNoPages() async throws {
        let url = try write(scannedPDF(pages: [["One"], ["Two"]]), "two.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let calls = Locked<Int>(0)
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return await PDFTextExtraction.extractRecognising(url: url) { _, _ in calls.set(calls.value + 1) }
        }
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(calls.value == 0)
    }

    @Test func hugePageIsRenderedWithinThePixelCap() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 14_400, height: 14_400)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
        let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
        let image = try #require(PDFTextExtraction.render(page))
        #expect(CGFloat(image.width * image.height) <= PDFTextExtraction.maxRenderPixels + 1)
        #expect(CGFloat(max(image.width, image.height)) <= PDFTextExtraction.maxRenderSide)
    }
}

/// A tiny lock-guarded box for values a progress callback writes.
private final class Locked<T>: @unchecked Sendable {
    fileprivate let lock = NSLock()
    fileprivate var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.lock(); defer { lock.unlock() }; return v }
    func set(_ n: T) { lock.lock(); v = n; lock.unlock() }
}
extension Locked where T == [Bool] {}
extension Locked where T == [Int] {}
extension Locked where T == [[Int]] {
    func append(_ x: [Int]) { lock.lock(); v.append(x); lock.unlock() }
}
#endif
