import Foundation

/// How a file opens on iOS: the same classification the Mac uses
/// (`DocumentKind.detect(url:)`, `OfficeFormat.detect(url:)`), reduced to
/// what the iOS viewers can show. Foundation only, so one table of file
/// names and bytes tests it on both platforms.
///
/// The iOS app has no tabs of its own for these kinds: a PDF, an image, an
/// Office / iWork document, a certificate or a sound or movie goes to a read-only Quick Look
/// viewer; an `.xlsx` goes to the CSV grid (converted, read-only) with
/// Quick Look a tap away. Only a file that is none of these (`.text`) goes
/// to the editor, where an unknown binary still gets the binary notice.
public struct ViewerPlan: Equatable, Sendable {
    public enum Primary: Equatable, Sendable {
        /// The text editor (and its binary-file check).
        case editor
        /// Quick Look, read-only.
        case quickLook
        /// The first sheet of an `.xlsx` as a read-only grid.
        case sheetGrid
        /// A zip's contents, with Extract.
        case archive
        /// The 3D model viewer (STL, 3MF).
        case model
    }

    /// What `DocumentKind.detect` says: the Mac's classification.
    public var kind: DocumentKind
    public var office: OfficeFormat?
    public var primary: Primary
    /// "Open as Text" is offered: a `.docx`'s paragraphs or a PDF's text.
    /// (The Mac also reads `.doc` and `.rtfd` through AppKit, which iOS
    /// does not have.)
    public var canOpenAsText: Bool
    /// "Transcribe to Text" is offered: an audio or video file.
    public var canTranscribe: Bool { kind == .media }
    /// The file is a PDF (its text comes from PDFKit).
    public var isPDF: Bool { kind == .pdf }

    public init(kind: DocumentKind, office: OfficeFormat?, primary: Primary, canOpenAsText: Bool) {
        self.kind = kind
        self.office = office
        self.primary = primary
        self.canOpenAsText = canOpenAsText
    }

    /// The plan for a file's kind and first bytes (a zip or OLE2 header
    /// tells `.docx` from `.doc`, `.xlsx` from `.xls`).
    public static func plan<D: Collection>(kind: DocumentKind, office: OfficeFormat?, prefix: D) -> ViewerPlan where D.Element == UInt8 {
        let zip = OfficeFormat.isZip(prefix)
        switch kind {
        case .text:
            return ViewerPlan(kind: kind, office: nil, primary: .editor, canOpenAsText: false)
        case .pdf:
            return ViewerPlan(kind: kind, office: nil, primary: .quickLook, canOpenAsText: true)
        case .model:
            // `plan(url:)` knows whether an STL is text.
            return ViewerPlan(kind: kind, office: nil, primary: .model, canOpenAsText: false)
        case .image, .certificate, .media:
            return ViewerPlan(kind: kind, office: nil, primary: .quickLook, canOpenAsText: false)
        case .archive:
            return ViewerPlan(kind: kind, office: nil, primary: .archive, canOpenAsText: false)
        case .office:
            // The Mac's rule: "Open Sheet as CSV" is a zipped spreadsheet.
            if office == .spreadsheet, zip {
                return ViewerPlan(kind: kind, office: office, primary: .sheetGrid, canOpenAsText: false)
            }
            return ViewerPlan(kind: kind, office: office, primary: .quickLook, canOpenAsText: office == .word && zip)
        }
    }

    /// The plan for a file on disk. Reads its first bytes (and, for a zip
    /// with no telling extension, its directory); never writes.
    public static func plan(url: URL) -> ViewerPlan {
        let kind = DocumentKind.detect(url: url)
        if kind == .model {
            return ViewerPlan(kind: kind, office: nil, primary: .model, canOpenAsText: ModelFormat.forFile(url: url) == .stlText)
        }
        let office = kind == .office ? OfficeFormat.detect(url: url) : nil
        var prefix: [UInt8] = []
        var dir: ObjCBool = false
        if !(FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue),
           let h = try? FileHandle(forReadingFrom: url) {
            prefix = Array((try? h.read(upToCount: 8)) ?? Data())
            try? h.close()
        }
        return plan(kind: kind, office: office, prefix: prefix)
    }
}

/// Plain text out of a `.docx`: the paragraphs of `word/document.xml`, one
/// per line (tabs and line breaks kept), read with ZipArchive and
/// XMLParser, under `OfficeLimits` (untrusted input). This is "Open as Text" on iOS, where NSAttributedString
/// cannot read Office documents.
public enum DocxText {
    public enum DocxError: Error, Equatable { case noDocument }

    public static func text(url: URL) throws -> String {
        try text(ZipArchive(url: url))
    }

    public static func text(_ zip: ZipArchive) throws -> String {
        try zip.checkLimits()
        guard zip.entry("word/document.xml") != nil else { throw DocxError.noDocument }
        return PDFText.normalize(try paragraphs(try zip.contents(of: "word/document.xml"), limits: zip.limits))
    }

    /// The text of a WordprocessingML body (empty when past the limits;
    /// `paragraphs(_:limits:)` throws `OfficeLimitError` instead).
    public static func paragraphs(_ xml: Data) -> String {
        (try? paragraphs(xml, limits: .standard)) ?? ""
    }

    public static func paragraphs(_ xml: Data, limits: OfficeLimits) throws -> String {
        let d = Parser(limits: limits)
        try SafeXML.parse(xml, with: d)
        var out = d.text
        while out.hasSuffix("\n\n") { out.removeLast() }
        return out
    }

    private final class Parser: GuardedXMLDelegate {
        var text = "" { didSet { if text.utf8.count > limits.maxTextCharacters { fail(.text) } } }
        private var inT = false

        private func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

        override func start(_ name: String, _ attributes: [String: String]) {
            switch local(name) {
            case "t": inT = true
            case "tab": text += "\t"
            case "br", "cr": text += "\n"
            default: break
            }
        }

        override func end(_ name: String) {
            switch local(name) {
            case "t": inT = false
            case "p": text += "\n"
            default: break
            }
        }

        override func characters(_ string: String) { if inT { text += string } }
    }
}
