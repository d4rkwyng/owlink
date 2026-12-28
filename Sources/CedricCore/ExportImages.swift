import Foundation

/// The pictures inside an exported HTML page. The page points at them by a
/// path relative to the document, which is right only beside it: saved in
/// another folder on the Mac, or shared from iOS, every picture was missing
/// (astra-36).
extension MarkdownExport {
    /// How many bytes of pictures one page may hold. A picture that would
    /// pass it keeps its path.
    public static let embeddedImageLimit = 100 << 20

    /// `html` with each `<img>`'s local picture as a `data:` URL. Only files
    /// the preview would show are read (`PreviewFolder.file`: images below
    /// the document's folder, the opened folder or the vault, no dotfiles).
    /// Web pictures, and files that are missing or too large, stay as they are.
    /// Reads files: call it off the main thread.
    public static func embeddingImages(_ html: String, folder: URL, openedRoot: URL?, vault: WikiVault?,
                                       limit: Int = embeddedImageLimit) -> String {
        guard let page = PreviewFolder.pageURL(for: folder) else { return html }
        let units = Array(html.utf16)
        var out: [UInt16] = []
        var copied = 0, used = 0
        for tag in HTMLScrub.startTags(in: html) where tag.name == "img" {
            var source: HTMLScrub.AttributeSpan?
            _ = HTMLScrub.scanAttributes(units, from: tag.range.location + 1 + tag.name.utf16.count) { a in
                // The first `src` counts, as in a browser.
                guard source == nil, HTMLScrub.asciiLowercased(String(decoding: units[a.nameStart..<a.nameEnd], as: UTF16.self)) == "src" else { return }
                source = a
            }
            guard let source, source.valueEnd > source.valueStart else { continue }
            let value = HTMLScrub.decodeCharacterReferences(String(decoding: units[source.valueStart..<source.valueEnd], as: UTF16.self))
            guard let url = URL(string: encoded(value.trimmingCharacters(in: .whitespacesAndNewlines)), relativeTo: page)?.absoluteURL,
                  url.scheme == PreviewFolder.scheme, url.host == page.host,
                  let file = PreviewFolder.file(for: url, in: folder, openedRoot: openedRoot, vaultRoot: vault?.root, scriptOn: true, vault: vault),
                  let mime = PreviewScheme.mimeType(forExtension: file.pathExtension), mime.hasPrefix("image/"),
                  let info = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
                  let size = info.fileSize, size > 0, size <= limit - used,
                  let data = try? Data(contentsOf: file), data.count <= limit - used else { continue }
            used += data.count
            out += units[copied..<source.valueStart]
            // Base64 has no quote, space or `>`: right in any kind of attribute value.
            out += "data:\(mime);base64,\(data.base64EncodedString())".utf16
            copied = source.valueEnd
        }
        guard copied > 0 else { return html }
        out += units[copied...]
        return String(decoding: out, as: UTF16.self)
    }

    /// `reference` with only what a URL can't hold percent-encoded, as a browser
    /// does it: `my%20images/é.png` keeps its `%20` (Foundation makes it `%2520`).
    static func encoded(_ reference: String) -> String {
        let u = Array(reference.utf8)
        func isHex(_ k: Int) -> Bool { k < u.count && (UInt8(ascii: "0")...UInt8(ascii: "9") ~= u[k] || UInt8(ascii: "a")...UInt8(ascii: "f") ~= u[k] | 0x20) }
        var out = ""
        for (k, b) in u.enumerated() {
            let keep = b == UInt8(ascii: "%") ? isHex(k + 1) && isHex(k + 2)
                : b > 0x20 && b < 0x7F && !"\"<>\\^`{|}[]".utf8.contains(b)
            out += keep ? String(UnicodeScalar(b)) : String(format: "%%%02X", b)
        }
        return out
    }

    /// Whether a page saved at `url` still finds the pictures of a document in `folder` by their paths.
    public static func keepsImagePaths(savedAt url: URL, documentFolder folder: URL) -> Bool {
        PreviewFolder.resolved(url.deletingLastPathComponent().standardizedFileURL).path
            == PreviewFolder.resolved(folder.standardizedFileURL).path
    }
}
