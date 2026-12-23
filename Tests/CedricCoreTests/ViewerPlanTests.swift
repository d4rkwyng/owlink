import Foundation
import Testing
@testable import CedricCore

/// The iOS app and the Mac classify a file with the same code
/// (`DocumentKind`, `OfficeFormat`); `ViewerPlan` only maps the result to
/// an iOS viewer. This table pins both: the kind is the Mac's, and only a
/// genuinely unknown file goes to the editor (and its binary notice).
@Suite struct ViewerPlanTests {
    static let zip: [UInt8] = [0x50, 0x4B, 0x03, 0x04, 20, 0, 0, 0]
    static let ole = OfficeFormat.oleMagic
    static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8)
    static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 16] + Array("JFIF".utf8)
    static let pdf: [UInt8] = Array("%PDF-1.7\n".utf8)
    static let binary: [UInt8] = [0, 1, 2, 3, 0, 0, 0xFF, 0xFE, 0, 0, 0, 0]

    struct Row {
        var name: String
        var bytes: [UInt8]
        var kind: DocumentKind
        var primary: ViewerPlan.Primary
        var asText: Bool
    }

    static let table: [Row] = [
        Row(name: "budget.xlsx", bytes: zip, kind: .office, primary: .sheetGrid, asText: false),
        Row(name: "budget.xlsm", bytes: zip, kind: .office, primary: .sheetGrid, asText: false),
        Row(name: "old.xls", bytes: ole, kind: .office, primary: .quickLook, asText: false),
        Row(name: "letter.docx", bytes: zip, kind: .office, primary: .quickLook, asText: true),
        Row(name: "template.dotx", bytes: zip, kind: .office, primary: .quickLook, asText: true),
        Row(name: "old.doc", bytes: ole, kind: .office, primary: .quickLook, asText: false),
        Row(name: "deck.pptx", bytes: zip, kind: .office, primary: .quickLook, asText: false),
        Row(name: "old.ppt", bytes: ole, kind: .office, primary: .quickLook, asText: false),
        Row(name: "letter.pages", bytes: zip, kind: .office, primary: .quickLook, asText: false),
        Row(name: "sheet.numbers", bytes: zip, kind: .office, primary: .quickLook, asText: false),
        Row(name: "talk.key", bytes: zip, kind: .office, primary: .quickLook, asText: false),
        Row(name: "paper.pdf", bytes: pdf, kind: .pdf, primary: .quickLook, asText: true),
        Row(name: "download", bytes: pdf, kind: .pdf, primary: .quickLook, asText: true),
        Row(name: "photo.png", bytes: png, kind: .image, primary: .quickLook, asText: false),
        Row(name: "photo.jpg", bytes: jpeg, kind: .image, primary: .quickLook, asText: false),
        Row(name: "noext", bytes: png, kind: .image, primary: .quickLook, asText: false),
        Row(name: "icon.tga", bytes: binary, kind: .image, primary: .quickLook, asText: false),
        Row(name: "notes.txt", bytes: Array("hello\n".utf8), kind: .text, primary: .editor, asText: false),
        Row(name: "vector.svg", bytes: Array("<svg/>".utf8), kind: .text, primary: .editor, asText: false),
        Row(name: "README.md", bytes: Array("# hi".utf8), kind: .text, primary: .editor, asText: false),
        Row(name: "key.pem", bytes: Array("-----BEGIN PRIVATE KEY-----".utf8), kind: .text, primary: .editor, asText: false),
        Row(name: "app.key", bytes: Array("-----BEGIN PRIVATE KEY-----".utf8), kind: .text, primary: .editor, asText: false),
        Row(name: "rtf.doc", bytes: Array("{\\rtf1 hi}".utf8), kind: .text, primary: .editor, asText: false),
        Row(name: "stuff.zip", bytes: zip, kind: .archive, primary: .archive, asText: false),
        Row(name: "download", bytes: zip, kind: .archive, primary: .archive, asText: false),
        Row(name: "book.epub", bytes: zip, kind: .archive, primary: .archive, asText: false),
        Row(name: "empty.zip", bytes: [0x50, 0x4B, 5, 6] + [UInt8](repeating: 0, count: 18), kind: .archive, primary: .archive, asText: false),
        // Genuinely unknown binaries reach the editor, which shows the binary notice.
        Row(name: "mystery.bin", bytes: binary, kind: .text, primary: .editor, asText: false),
        Row(name: "data.dat", bytes: binary, kind: .text, primary: .editor, asText: false),
    ]

    @Test func iOSPlanAgreesWithTheMacClassification() {
        for row in Self.table {
            let kind = DocumentKind.detect(prefix: row.bytes, fileName: row.name)
            #expect(kind == row.kind, "\(row.name) kind \(kind)")
            let office = kind == .office ? OfficeFormat.detect(prefix: row.bytes, fileName: row.name) : nil
            let plan = ViewerPlan.plan(kind: kind, office: office, prefix: row.bytes)
            #expect(plan.kind == DocumentKind.detect(prefix: row.bytes, fileName: row.name), "\(row.name)")
            #expect(plan.primary == row.primary, "\(row.name) primary \(plan.primary)")
            #expect(plan.canOpenAsText == row.asText, "\(row.name) as text")
            // The Mac's rule for "Open Sheet as CSV".
            #expect((plan.primary == .sheetGrid) == (office == .spreadsheet && OfficeFormat.isZip(row.bytes)), "\(row.name)")
        }
    }

    @Test func onlyTextKindsReachTheEditor() {
        for row in Self.table where row.primary == .editor { #expect(row.kind == .text, "\(row.name)") }
        for row in Self.table where row.kind != .text { #expect(row.primary != .editor, "\(row.name)") }
    }
}
