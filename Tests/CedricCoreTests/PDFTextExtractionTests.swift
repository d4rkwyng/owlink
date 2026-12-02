#if canImport(PDFKit)
import Foundation
import Testing
import CoreGraphics
import CoreText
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
}
#endif
