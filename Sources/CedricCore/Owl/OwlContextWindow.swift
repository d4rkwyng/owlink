import Foundation

/// Builds the `OwlContext` a provider sees: the visible lines plus about 40
/// lines either side, whole lines only, capped at 8 KB (8,192 UTF-16 code
/// units). A document that fits in the cap is sent whole.
///
/// Coordinates: in an `OwlContext` built here, `visibleRange`, `selection`
/// and every `OwlHint.range` a provider returns are UTF-16 offsets into
/// `context.text`, not into the document. `context.textStart` (= `offset`)
/// is where that text starts in the document. The coordinator converts a
/// hint's range to `range.location + textStart`, drops the hint if that
/// range is out of bounds or the document's edit generation moved, and
/// Apply also checks the text there is still what the provider saw. The
/// rules provider follows the same convention: its ranges are relative to
/// `context.text` too (they equal document ranges only when textStart = 0).
public struct OwlContextWindow: Sendable {
    public static let byteCap = 8192
    /// Wider cap for offline deterministic rules and Check Document (no AI
    /// token budget; keeps small and medium files whole-document while staying
    /// fast).
    public static let offlineByteCap = 32_768
    public static let marginLines = 40

    public let context: OwlContext
    /// Where `context.text` starts in the document (= `context.textStart`).
    public let offset: Int
    /// The whole document is in `context.text`.
    public let isWholeDocument: Bool

    public init(text full: NSString, visible: NSRange, selection: NSRange?, fileName: String?, language: String,
                documentID: UUID, editGeneration: Int, cap: Int = OwlContextWindow.byteCap, margin: Int = OwlContextWindow.marginLines,
                maxUTF8: Int? = nil) {
        let length = full.length
        var range: NSRange
        // `maxUTF8`: what is sent to an AI is limited in bytes. Cut to it here, around the visible text; a cut made
        // later kept the start of the window, which in a Japanese file can be far from what is on screen (astra-467).
        func fits(_ start: Int, _ end: Int) -> Bool {
            end - start <= cap && maxUTF8.map { Self.utf8Length(full, start, end) <= $0 } ?? true
        }
        if fits(0, length) {
            range = NSRange(location: 0, length: length)
        } else {
            let vis = NSIntersectionRange(visible, NSRange(location: 0, length: length))
            var start = full.lineRange(for: NSRange(location: vis.location, length: 0)).location
            var end = NSMaxRange(full.lineRange(for: NSRange(location: max(vis.location, NSMaxRange(vis) - (vis.length > 0 ? 1 : 0)), length: 0)))
            for _ in 0..<margin {
                if start > 0 { start = full.lineRange(for: NSRange(location: start - 1, length: 0)).location }
                if end < length { end = NSMaxRange(full.lineRange(for: NSRange(location: end, length: 0))) }
            }
            // Over the cap: drop margin lines from the larger side.
            while !fits(start, end) {
                let top = vis.location - start, bottom = end - NSMaxRange(vis)
                if top <= 0 && bottom <= 0 {
                    (start, end) = Self.cut(full, from: start, to: end, caret: selection.map { NSRange(location: $0.location, length: 0) },
                                            visible: vis, cap: cap, maxUTF8: maxUTF8)
                    break
                }
                if top >= bottom {
                    start = min(NSMaxRange(full.lineRange(for: NSRange(location: start, length: 0))), vis.location)
                } else {
                    end = max(full.lineRange(for: NSRange(location: end - 1, length: 0)).location, NSMaxRange(vis))
                }
            }
            range = NSRange(location: start, length: end - start)
        }
        // Never split a surrogate pair at the cap.
        if NSMaxRange(range) < length, range.length > 0,
           CFStringIsSurrogateHighCharacter(full.character(at: NSMaxRange(range) - 1)) {
            range.length -= 1
        }
        func local(_ r: NSRange) -> NSRange {
            let s = min(max(r.location - range.location, 0), range.length)
            let e = min(max(NSMaxRange(r) - range.location, 0), range.length)
            return NSRange(location: s, length: e - s)
        }
        offset = range.location
        isWholeDocument = range.location == 0 && range.length == length
        context = OwlContext(fileName: fileName, language: language, text: full.substring(with: range), textStart: range.location,
                             visibleRange: local(visible), selection: selection.map(local),
                             documentID: documentID, editGeneration: editGeneration, isWholeDocument: isWholeDocument)
    }

    /// The visible text alone is over the cap: the whole lines of it that fit, from its top, or up to the caret's line
    /// when that is further down. Only a line that is itself over the cap is cut in the middle, around the caret
    /// (or where the visible text starts), so what is looked at is what is asked about (astra-729, astra-777).
    private static func cut(_ full: NSString, from start: Int, to end: Int, caret: NSRange?, visible: NSRange,
                            cap: Int, maxUTF8: Int?) -> (Int, Int) {
        func upTo(_ from: Int) -> Int {
            let stop = min(end, from + cap)
            return maxUTF8.map { Self.end(full, from: from, to: stop, maxUTF8: $0) } ?? stop
        }
        var at = visible.location
        if let caret, caret.location >= start, caret.location <= end { at = caret.location }
        at = min(max(at, start), end)
        let line = full.lineRange(for: NSRange(location: at, length: 0))
        var from = start
        if NSMaxRange(line) > upTo(start) {
            // Up from the caret's line, while it still fits.
            from = line.location
            while from > start {
                let above = full.lineRange(for: NSRange(location: from - 1, length: 0)).location
                guard above >= start, upTo(above) >= NSMaxRange(line) else { break }
                from = above
            }
        }
        let stop = upTo(from)
        if stop == end || stop == full.length { return (from, stop) }
        let lastLine = full.lineRange(for: NSRange(location: stop, length: 0)).location
        if lastLine > from { return (from, lastLine) }
        // One line, over the cap.
        let lineEnd = min(NSMaxRange(line), end)
        func fits(_ a: Int, _ b: Int) -> Bool {
            guard b - a <= cap else { return false }
            guard let maxUTF8 else { return true }
            return utf8Length(full, a, b) <= maxUTF8
        }
        /// The text before the caret takes at most half the room.
        func isHalf(_ a: Int) -> Bool {
            guard let maxUTF8 else { return true }
            return utf8Length(full, a, at) <= maxUTF8 / 2
        }
        var low = max(line.location, at - cap / 2)
        while low < at, !fits(low, at) || !isHalf(low) { low += max(1, (at - low) / 8) }
        if upTo(low) >= lineEnd {
            // Near the line's end: use all there is room for.
            var step = cap
            while step > 0 {
                while low - step >= line.location, fits(low - step, lineEnd) { low -= step }
                step /= 2
            }
        }
        if low > line.location, low < full.length {
            let whole = full.rangeOfComposedCharacterSequence(at: low)
            if whole.location < low { low = NSMaxRange(whole) <= at ? NSMaxRange(whole) : whole.location }
        }
        return (low, min(upTo(low), lineEnd))
    }

    private static func utf8Units(_ u: unichar) -> Int {
        // Half of a surrogate pair is half of its four bytes.
        u < 0x80 ? 1 : u < 0x800 || (0xD800...0xDFFF).contains(u) ? 2 : 3
    }

    private static func units(_ text: NSString, _ start: Int, _ end: Int) -> [unichar] {
        var out = [unichar](repeating: 0, count: max(0, end - start))
        if end > start { text.getCharacters(&out, range: NSRange(location: start, length: end - start)) }
        return out
    }

    static func utf8Length(_ text: NSString, _ start: Int, _ end: Int) -> Int {
        units(text, start, end).reduce(0) { $0 + utf8Units($1) }
    }

    /// The last end up to `end` with at most `maxUTF8` bytes from `start`, between whole characters.
    private static func end(_ text: NSString, from start: Int, to end: Int, maxUTF8: Int) -> Int {
        var at = start, bytes = 0
        for u in units(text, start, end) {
            bytes += utf8Units(u)
            if bytes > maxUTF8 { break }
            at += 1
        }
        guard at < text.length else { return at }
        let whole = text.rangeOfComposedCharacterSequence(at: at).location
        return whole > start ? whole : at
    }
}

/// What the app knows about a document beyond its text, for the rules that
/// need it (reload, unsaved for hours, CRLF).
public struct OwlDocumentFacts: Sendable, Equatable {
    public var isWholeDocument: Bool
    public var changedOnDisk: Bool
    /// When the document last went from saved to unsaved (nil: saved).
    public var unsavedSince: Date?
    public var lineEnding: LineEnding
    /// The file had more than one kind of line ending when it was read.
    public var mixedLineEndings: Bool
    /// The language was picked from the menu: the owl doesn't second-guess it.
    public var languageIsManual: Bool
    /// The time rules that depend on it (certificate expiry) use; nil: now.
    public var now: Date?
    /// Settings › "Style tips in code": the style rules run too. Off by
    /// default; the correctness rules always run.
    public var styleTips: Bool
    /// Whether a path relative to the document's folder exists (Markdown's
    /// relative links). Nil: the document has no folder (untitled) and the
    /// rule is skipped. The probe answers nil while it doesn't know yet:
    /// the app checks off the main thread and the next query has the answer.
    public var fileExists: OwlFileProbe?
    /// A script that came from the internet (it has the
    /// com.apple.quarantine attribute) and hasn't had the offer to check it
    /// yet: the owl offers Check Script for Risks, once per file.
    public var isQuarantined: Bool
    /// The `.editorconfig` values for this file (nil: none, or not read
    /// yet). The whitespace rules follow them: `false` turns the matching
    /// rule off, and indent_style picks the side mixed indentation goes to.
    public var editorConfig: EditorConfig.Values?
    /// Settings › Style Check (filler words, redundancies, clichés in
    /// prose): its language, extra phrases and exceptions. nil: off (the
    /// default).
    public var styleCheck: StyleCheck.Settings?
    /// The file was decoded as UTF-8 with a leading byte-order mark (EF BB BF).
    public var hasUTF8BOM: Bool
    /// For a window starting past offset 0 of a Markdown document: the fence
    /// open at textStart (from FenceIndex.openFence), if any.
    public var openFence: String?
    /// For a window starting past offset 0 of a Markdown document: how many
    /// leading UTF-16 units of the window are still YAML front matter.
    public var frontMatterPrefix: Int

    public init(isWholeDocument: Bool = true, changedOnDisk: Bool = false, unsavedSince: Date? = nil, lineEnding: LineEnding = .lf,
                mixedLineEndings: Bool = false, languageIsManual: Bool = false, now: Date? = nil, styleTips: Bool = false,
                fileExists: OwlFileProbe? = nil, isQuarantined: Bool = false, editorConfig: EditorConfig.Values? = nil,
                styleCheck: StyleCheck.Settings? = nil, hasUTF8BOM: Bool = false, openFence: String? = nil, frontMatterPrefix: Int = 0) {
        self.styleCheck = styleCheck
        self.hasUTF8BOM = hasUTF8BOM
        self.openFence = openFence
        self.frontMatterPrefix = frontMatterPrefix
        self.editorConfig = editorConfig
        self.fileExists = fileExists
        self.isQuarantined = isQuarantined
        self.now = now
        self.styleTips = styleTips
        self.isWholeDocument = isWholeDocument
        self.changedOnDisk = changedOnDisk
        self.unsavedSince = unsavedSince
        self.lineEnding = lineEnding
        self.mixedLineEndings = mixedLineEndings
        self.languageIsManual = languageIsManual
    }
}

/// Answers "does this relative path exist?" for the rules (see
/// `OwlDocumentFacts.fileExists`): true, false, or nil for not known yet.
/// Two probes are equal when they are the same probe (`id`).
public struct OwlFileProbe: Sendable, Equatable {
    public let id: UUID
    public let exists: @Sendable (String) -> Bool?
    /// The Markdown and image files under the document's folder, as paths
    /// relative to it (at most `OwlFileProbe.scanLimit` entries looked at),
    /// for a broken link's nearest-file Fix it. It answers nil while it
    /// doesn't know yet (the app lists the folder off the main thread and
    /// the next query has it); no closure: no list, no nearest-file fix.
    public let files: (@Sendable () -> [String]?)?

    public init(id: UUID = UUID(), exists: @escaping @Sendable (String) -> Bool?, files: (@Sendable () -> [String]?)? = nil) {
        self.id = id
        self.exists = exists
        self.files = files
    }

    /// How many folder entries the app's scan looks at, at most.
    public static let scanLimit = 2000
    /// How deep below the document's folder it looks.
    public static let scanDepth = 6
    /// The files a nearest-file match can be: Markdown and images.
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdx", "mdown", "mkd"]
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "svg", "webp", "avif", "heic", "tif", "tiff", "bmp", "ico", "pdf"]

    /// Lists the Markdown and image files under `folder` (relative paths),
    /// skipping hidden files, packages and installed copies, looking at no
    /// more than `scanLimit` entries. Disk I/O: call it off the main thread.
    public static func scan(folder: URL) -> [String] {
        let base = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = [], seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > scanLimit { break }
            let name = url.lastPathComponent
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if installedCopyFolders.contains(name) || walker.level >= scanDepth { walker.skipDescendants() }
                continue
            }
            let ext = (name as NSString).pathExtension.lowercased()
            guard markdownExtensions.contains(ext) || imageExtensions.contains(ext) else { continue }
            // Its place under `base` by the path bytes (FolderTree.relativePath):
            // a text prefix test fused "base/" with a folder name starting
            // with a combining mark and dropped its files. As enumerated;
            // only if that's missing or empty, resolved (resolving every
            // entry costs a symlink walk per file).
            var rel = FolderTree.relativePath(of: url, in: base)
            if rel?.isEmpty ?? true { rel = FolderTree.relativePath(of: url.resolvingSymlinksInPath(), in: base) }
            if let rel, !rel.isEmpty { out.append(rel) }
        }
        return out
    }

    /// Folders whose Markdown is an installed or vendored copy of a
    /// package (node_modules, PlatformIO libraries, site-packages…): the
    /// files its links point to were left out on purpose. No probe there.
    public static let installedCopyFolders: Set<String> = ["node_modules", "libdeps", "site-packages", "dist-packages", "vendor", "Pods",
                                                           "Carthage", ".build", "DerivedData", "bower_components", "jspm_packages", ".venv", "venv"]

    public static func probes(folder: URL) -> Bool {
        !folder.pathComponents.contains(where: installedCopyFolders.contains)
    }

    /// A fixed set of existing paths (tests).
    public static func set(_ paths: Set<String>) -> OwlFileProbe {
        OwlFileProbe(exists: { p in paths.contains((p as NSString).standardizingPath) || paths.contains(p) },
                     files: { paths.filter { !$0.hasPrefix("..") && !$0.hasSuffix("/") }.sorted() })
    }

    public static func == (a: OwlFileProbe, b: OwlFileProbe) -> Bool { a.id == b.id }
}

/// A provider that also wants the document facts. The coordinator calls
/// this instead of `hints(for:)` when a provider adopts it.
public protocol OwlFactsAwareProvider: OwlHintProvider {
    func hints(for context: OwlContext, facts: OwlDocumentFacts) async -> [OwlHint]
}

/// Turns a replacement of `range` in `old` into the smallest equivalent
/// edit (common prefix and suffix dropped), so applying a hint moves as
/// little text, and as little of the selection, as possible.
public enum OwlEdit {
    public static func minimal(in old: NSString, range: NSRange, replacement: String) -> (range: NSRange, replacement: String) {
        let a = old.substring(with: range) as NSString
        let b = replacement as NSString
        var p = 0
        let maxP = min(a.length, b.length)
        while p < maxP, a.character(at: p) == b.character(at: p) { p += 1 }
        var s = 0
        while s < maxP - p, a.character(at: a.length - 1 - s) == b.character(at: b.length - 1 - s) { s += 1 }
        // Keep surrogate pairs whole.
        if p > 0, CFStringIsSurrogateHighCharacter(a.character(at: p - 1)) { p -= 1 }
        if s > 0, CFStringIsSurrogateLowCharacter(a.character(at: a.length - s)) { s -= 1 }
        let r = NSRange(location: range.location + p, length: a.length - p - s)
        return (r, b.substring(with: NSRange(location: p, length: b.length - p - s)))
    }
}
