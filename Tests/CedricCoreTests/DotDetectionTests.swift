import Foundation
import Testing
import CedricCore

@Suite struct DotDetectionTests {
    @Test func graphvizPrefixIsText() {
        let graph = "digraph g { a -> b }".utf8
        #expect(OfficeFormat.detect(prefix: graph, fileName: "g.dot") == nil)
        #expect(DocumentKind.detect(prefix: graph, fileName: "g.dot") == .text)
    }

    @Test func graphvizFileOpensInEditor() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("g.DOT")
        try Data("digraph g { a -> b }".utf8).write(to: url)
        #expect(OfficeFormat.detect(url: url) == nil)
        #expect(DocumentKind.detect(url: url) == .text)
        #expect(ViewerPlan.plan(url: url).primary == .editor)
    }

    @Test func wordTemplatesStayWord() {
        #expect(OfficeFormat.detect(prefix: OfficeFormat.oleMagic, fileName: "old.dot") == .word)
        #expect(OfficeFormat.detect(prefix: OfficeFormat.zipMagic, fileName: "new.dotx") == .word)
    }

    @Test func damagedOfficeFilesKeepTheirFormats() {
        let junk = "junk".utf8
        #expect(OfficeFormat.detect(prefix: junk, fileName: "bad.doc") == .word)
        #expect(OfficeFormat.detect(prefix: junk, fileName: "bad.xls") == .spreadsheet)
        #expect(OfficeFormat.detect(prefix: junk, fileName: "bad.docx") == .word)
    }

    /// GUARD (HK-47): a damaged binary .dot (not OLE2, so no longer Word)
    /// must not become an editable text buffer that a save could write over
    /// it: the open path holds it as binary (Mac: hex, read-only,
    /// BinaryFile.swift; iOS: EditGate's `.binary` reason, never editable).
    @Test func damagedBinaryDotOpensAsBinaryNotEditableText() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let high = Data((0..<512).map { UInt8(0x80 + $0 % 0x80) })
        let cases: [(String, Data)] = [
            ("zip-header.dot", Data(OfficeFormat.zipMagic) + Data([0, 0, 0x08, 0]) + high),
            ("truncated-ole.dot", Data([0xD0, 0xCF, 0x11, 0x00, 0x00, 0x00]) + high),
        ]
        for (name, bytes) in cases {
            let url = dir.appendingPathComponent(name)
            try bytes.write(to: url)
            // Not Word any more: the read-only zip list (which calls it damaged), or the editor path.
            #expect(DocumentKind.detect(url: url) == (name.hasPrefix("zip") ? .archive : .text), "\(name)")
            #expect(TextCodec.looksBinary(bytes), "\(name): bytes must read as binary")
            let (d, _) = try DocumentRead.read(url, forOpen: true)
            #expect(d.looksBinary, "\(name): the open path must hold it as binary")
            #expect(EditGate(binary: d.looksBinary).isEditable == false, "\(name): never an editable buffer")
        }
    }

    @Test func rtfNamedDocStaysText() {
        #expect(DocumentKind.detect(prefix: "{\\rtf1\\ansi}".utf8, fileName: "letter.doc") == .text)
    }
}
