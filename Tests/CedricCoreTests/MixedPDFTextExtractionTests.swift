#if canImport(PDFKit) && canImport(Vision)
import CoreGraphics
import CoreText
import Foundation
import Testing
import os
@testable import CedricCore

@Suite struct MixedPDFTextExtractionTests {
    // nil draws a bitmap, "" leaves a blank page, and other strings are selectable.
    private func pdf(_ pages: [String?]) throws -> URL {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for text in pages {
            ctx.beginPDFPage(nil)
            if let text {
                ctx.textPosition = CGPoint(x: 20, y: 50)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text)), ctx)
            } else {
                let bitmap = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                bitmap.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
                ctx.draw(bitmap.makeImage()!, in: box)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        try (data as Data).write(to: url)
        return url
    }

    @Test func onlyScansAreRecognisedInDocumentOrder_FIX() async throws {
        let url = try pdf([nil, "Alpha", nil, "Beta"])
        defer { try? FileManager.default.removeItem(at: url) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let progress = OSAllocatedUnfairLock(initialState: [[Int]]())
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 4, recogniser: { _ in
            calls.withLock { count in
                count += 1
                return count == 1 ? "First\r\nscan" : "Second"
            }
        }, progress: { done, total in progress.withLock { $0.append([done, total]) } })

        #expect(outcome == .recognised(.init(text: "First\nscan\n\nAlpha\n\nSecond\n\nBeta", pagesRead: 4, pageCount: 4)))
        #expect(calls.withLock { $0 } == 2)
        #expect(progress.withLock { $0 } == [[0, 4], [1, 4], [2, 4], [3, 4], [4, 4]])
    }

    @Test func keepsTextAfterFirstSkippedPage_FIX() async throws {
        let url = try pdf(["Alpha", nil, "Beta", nil, "Gamma"])
        defer { try? FileManager.default.removeItem(at: url) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 2, recogniser: { _ in
            calls.withLock { $0 += 1 }
            return "Scan"
        }, progress: { _, _ in })
        #expect(outcome == .recognised(.init(text: "Alpha\n\nScan\n\nBeta\n\nGamma", pagesRead: 3, pageCount: 5)))
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func textLayersBeyondCapAreKeptWithoutTruncation_FIX() async throws {
        let url = try pdf([nil, "Alpha", "Beta"])
        defer { try? FileManager.default.removeItem(at: url) }
        let progress = OSAllocatedUnfairLock(initialState: [[Int]]())
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 1, recogniser: { _ in
            "Scan"
        }, progress: { done, total in progress.withLock { $0.append([done, total]) } })
        #expect(outcome == .recognised(.init(text: "Scan\n\nAlpha\n\nBeta", pagesRead: 3, pageCount: 3)))
        #expect(progress.withLock { $0 } == [[0, 1], [1, 1]])
    }

    @Test func scansOnlyBeyondCapReportTruncationWithoutRecognition_FIX() async throws {
        let url = try pdf(["Alpha", "Beta", nil, "Gamma"])
        defer { try? FileManager.default.removeItem(at: url) }
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 1, recogniser: { _ in
            Issue.record("Unexpected recognition beyond the cap")
            return ""
        }, progress: { _, _ in Issue.record("Unexpected progress") })
        guard case .recognised(let result) = outcome else {
            Issue.record("Expected a truncation warning")
            return
        }
        #expect(result.truncated && result.pagesRead == 2 && result.pageCount == 4 && !result.hasRecognisedText)
        #expect(PDFTextOutcome.text(result.text) == PDFTextExtraction.extract(url: url))
    }

    /// A failure on a scanned page must not cost the text the PDF does have.
    @Test func failureOnAScanKeepsTheTextLayers() async throws {
        struct Failure: Error {}
        let url = try pdf(["Alpha", nil, nil])
        defer { try? FileManager.default.removeItem(at: url) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 3, recogniser: { _ in
            calls.withLock { $0 += 1 }
            throw Failure()
        }, progress: { _, _ in })
        guard case .recognised(let r) = outcome else { Issue.record("\(outcome)"); return }
        #expect(PDFTextOutcome.text(r.text) == PDFTextExtraction.extract(url: url) && r.text.contains("Alpha"))
        #expect(r.pagesRead == 1 && r.pageCount == 3 && !r.hasRecognisedText)
        #expect(calls.withLock { $0 } == 2, "tried twice, then no further page")
    }

    @Test func failureAfterARecognisedPageKeepsBoth() async throws {
        struct Failure: Error {}
        let url = try pdf([nil, nil, "Alpha"])
        defer { try? FileManager.default.removeItem(at: url) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 3, recogniser: { _ in
            if calls.withLock({ $0 += 1; return $0 }) == 1 { return "Scan" }
            throw Failure()
        }, progress: { _, _ in })
        guard case .recognised(let r) = outcome else { Issue.record("\(outcome)"); return }
        #expect(r.text.contains("Scan") && r.text.contains("Alpha"))
        #expect(r.pagesRead == 1 && r.truncated && r.hasRecognisedText)
    }

    @Test func cancellingOnTextPageStopsBeforeScan_FIX() async throws {
        let url = try pdf(["Alpha", nil])
        defer { try? FileManager.default.removeItem(at: url) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let task = Task {
            await PDFTextExtraction.extractRecognising(url: url, maxPages: 2, recogniser: { _ in
                calls.withLock { $0 += 1 }
                return ""
            }, progress: { done, _ in
                if done == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        #expect(await task.value == .cancelled)
        #expect(calls.withLock { $0 } == 0)
    }

    @Test func textOnlyIgnoresRecognitionCapAndSkipsProgress_GUARD() async throws {
        let url = try pdf(["Alpha", "Beta"])
        defer { try? FileManager.default.removeItem(at: url) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 1, recogniser: { _ in
            calls.withLock { $0 += 1 }
            return ""
        }, progress: { _, _ in calls.withLock { $0 += 1 } })
        #expect(calls.withLock { $0 } == 0)
        #expect(outcome == PDFTextExtraction.extract(url: url))
    }

    @Test func blankPageKeepsOriginalTextWithoutRecognitionWarning_GUARD() async throws {
        let url = try pdf(["Alpha", "", "Beta"])
        defer { try? FileManager.default.removeItem(at: url) }
        let outcome = await PDFTextExtraction.extractRecognising(url: url, maxPages: 3, recogniser: { _ in
            " \n"
        }, progress: { _, _ in })
        #expect(outcome == PDFTextExtraction.extract(url: url))
    }
}
#endif
