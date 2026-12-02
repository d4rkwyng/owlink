import Foundation
#if canImport(PDFKit)
import PDFKit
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
}
