import Foundation
import Testing
@testable import CedricCore

/// astra-36: an exported HTML page lost its pictures anywhere but beside the document.
@Suite struct ExportImagesTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    static var embedded: String { "data:image/png;base64," + png.base64EncodedString() }

    private func folder() throws -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        let docs = base.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("my images"), withIntermediateDirectories: true)
        for name in ["a.png", "my images/b&c.png", "my images/é 100%.png", ".hidden.png", "notes.txt"] { try Self.png.write(to: docs.appendingPathComponent(name)) }
        try Self.png.write(to: base.appendingPathComponent("outside.png"))
        return docs
    }

    private func export(_ markdown: String, _ docs: URL, limit: Int = MarkdownExport.embeddedImageLimit) -> String {
        MarkdownExport.embeddingImages(MarkdownExport.page(markdown: markdown, title: "t"), folder: docs, openedRoot: nil, vault: nil, limit: limit)
    }

    @Test func fixLocalPicturesAreInThePage() throws {
        let docs = try folder(); defer { try? FileManager.default.removeItem(at: docs.deletingLastPathComponent()) }
        for md in ["![A](a.png)", "![B](<my images/b&c.png>)", "![B](my%20images/b%26c.png)", "![B](my%20images/é%20100%.png)", #"<img width=20 SRC='a.png' alt="x">"#, "<img src=a.png>"] {
            let html = export(md, docs)
            #expect(html.contains(Self.embedded), "\(md)")
            #expect(!html.contains("a.png") && !html.contains("c.png"), "\(md)")
        }
        let two = export("![A](a.png) and ![B](<my images/b&c.png>) end", docs)
        #expect(two.components(separatedBy: Self.embedded).count == 3)
        #expect(two.contains(" and ") && two.contains(" end") && two.hasSuffix(MarkdownExport.page(markdown: "x", title: "t").suffix(8)))
    }

    /// GUARD: what the preview wouldn't show from here, and web pictures, are not read.
    @Test func guardOtherReferencesStay() throws {
        let docs = try folder(); defer { try? FileManager.default.removeItem(at: docs.deletingLastPathComponent()) }
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("link.png"), withDestinationURL: docs.deletingLastPathComponent().appendingPathComponent("outside.png"))
        for md in ["![x](../outside.png)", "![x](link.png)", "![x](.hidden.png)", "![x](missing.png)", "![x](notes.txt)", "![x](https://example.com/a.png)",
                   "[a link](a.png)", "`<img src=\"a.png\">`", "<img alt=\"src=a.png\">", "text only"] {
            let page = MarkdownExport.page(markdown: md, title: "t")
            #expect(MarkdownExport.embeddingImages(page, folder: docs, openedRoot: nil, vault: nil) == page, "\(md)")
        }
    }

    /// GUARD: a page never grows past the limit; the picture that doesn't fit keeps its path.
    @Test func guardTheLimit() throws {
        let docs = try folder(); defer { try? FileManager.default.removeItem(at: docs.deletingLastPathComponent()) }
        let html = export("![A](a.png) ![A](a.png)", docs, limit: Self.png.count + 1)
        #expect(html.components(separatedBy: Self.embedded).count == 2)
        #expect(html.contains("src=\"a.png\""))
    }

    @Test func pathsAreKeptOnlyBesideTheDocument() {
        let docs = URL(fileURLWithPath: "/tmp/docs-\(UUID().uuidString)", isDirectory: true)
        #expect(MarkdownExport.keepsImagePaths(savedAt: docs.appendingPathComponent("a.html"), documentFolder: docs))
        #expect(!MarkdownExport.keepsImagePaths(savedAt: docs.appendingPathComponent("out/a.html"), documentFolder: docs))
        #expect(!MarkdownExport.keepsImagePaths(savedAt: URL(fileURLWithPath: "/tmp/a.html"), documentFolder: docs))
    }
}
