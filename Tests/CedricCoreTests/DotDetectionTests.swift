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

    @Test func rtfNamedDocStaysText() {
        #expect(DocumentKind.detect(prefix: "{\\rtf1\\ansi}".utf8, fileName: "letter.doc") == .text)
    }
}
