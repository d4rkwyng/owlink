import CryptoKit
import Foundation

/// Replace in Files: a preview (`ReplacePlan`, computed from the files the
/// search found, off the main thread), then the writes, then an undo.
///
/// Data safety, in order:
/// - a file is planned only if its bytes decode and re-encode to exactly
///   the same bytes (encoding, BOM, line endings), so the write changes
///   nothing but the replaced spans; mixed line endings are skipped;
/// - a file changed since the search (date, size) is skipped at preview,
///   and one changed since the preview (date, size, SHA-256) at the write;
/// - every target's original bytes are copied to the undo store before
///   the first write;
/// - writes are atomic (a temp file in the same folder, renamed over the
///   file) and keep the file's mode, ACL and extended attributes; the
///   file gets a new modification date; symbolic links, hard-linked files,
///   read-only files, anything inside a .git folder (or a .git file) and
///   files outside the searched folder are refused;
/// - a file whose encoding is a guess at an 8-bit one (Latin-1,
///   Windows-1252, Mac Roman) is skipped when the replacement has
///   non-ASCII text or the bytes hold UTF-8 sequences: it may be UTF-8
///   with a stray byte, and the write would mix encodings;
/// - files open in a tab are not written at all: the app edits their
///   buffer (one ⌘Z there), from the tab's own text.
public struct ReplaceQuery: Sendable, Equatable, Codable {
    public var query: String
    public var template: String
    public var regex: Bool
    public var caseSensitive: Bool

    public init(query: String, template: String, regex: Bool = false, caseSensitive: Bool = false) {
        self.query = query
        self.template = template
        self.regex = regex
        self.caseSensitive = caseSensitive
    }

    public var findOptions: FindOptions { FindOptions(regex: regex, caseSensitive: caseSensitive) }
}

/// One replacement in a file's (LF-normalised) text.
public struct ReplaceEdit: Sendable, Equatable {
    public var range: NSRange
    public var replacement: String
    /// 1-based.
    public var line: Int
    /// The line before the edit, cut to 400 characters around the match.
    public var lineText: String
    /// The match within `lineText`.
    public var lineRange: NSRange
    /// Line breaks inside the match: how many lines after the first the
    /// edit deletes (a multiline match; 0 for a match on one line).
    public var removedLineBreaks: Int = 0
    /// The whole matched text, cut to `removedPreviewLimit` UTF-16 units.
    public var removedText: String = ""
    /// The match is longer than `removedText`.
    public var removedCut: Bool = false
    /// The text after the match on the line where the match ends, cut to
    /// 200 units (a multiline match only; "" otherwise).
    public var tailText: String = ""

    public static let removedPreviewLimit = 400

    /// What the preview strikes through: the whole match, a line break
    /// shown as "⏎" (as in the replacement), with a marker when it was cut.
    /// The replace deletes all of the match, so the preview names all of it.
    public var struckDisplay: String {
        var s = removedText.replacingOccurrences(of: "\n", with: "⏎")
        if removedCut { s += "… (" + String(localized: "match continues") + ")" }
        return s
    }

    /// The preview row in words: on screen only color and a line through the text tell old from new (astra-722).
    public var spoken: String {
        let text = lineText as NSString
        let at = min(lineRange.location, text.length)
        let old = removedLineBreaks > 0 ? struckDisplay
            : text.substring(with: NSRange(location: at, length: min(lineRange.length, text.length - at)))
        let new = replacement.replacingOccurrences(of: "\n", with: "⏎")
        let whole = lineText.trimmingCharacters(in: .whitespaces)
        if new.isEmpty { return String(localized: "Line \(line): delete “\(old)” from “\(whole)”") }
        return String(localized: "Line \(line): replace “\(old)” with “\(new)” in “\(whole)”")
    }
}

/// Why a file is left out of a replace.
public enum ReplaceSkip: String, Sendable, Codable, CaseIterable {
    case binary, tooLarge, mixedLineEndings, notRoundTrip, cannotEncode
    case changedSinceSearch, changedSincePreview, changedSinceReplace
    case unreadable, unwritable, outsideFolder, symbolicLink, hardLinked, readOnlyTab
    case readOnly, encodingUncertain, insideGit
    /// An open tab at the file's path holds another file's text: the file
    /// there now isn't the one the tab read or saved (a sync client or a
    /// restore put another in its place), or it is gone.
    case tabOutOfDate
    /// Undo: the backup copy of the original couldn't be read, or isn't
    /// what was backed up. The operation stays open for another try.
    case backupUnreadable
    /// The file is open in a read-only viewer tab (PDF, image, Office /
    /// iWork, certificate): never written, whatever its bytes (astra-518).
    case openInViewer
    /// More matches than one preview can show (`FindEngine.findBarMatchCap` in a file, `replaceAllMatchCap` in all).
    case tooManyMatches
    /// The search took longer than a Replace All may.
    case searchTooSlow

    public var summary: String {
        switch self {
        case .binary: return String(localized: "binary")
        case .tooLarge: return String(localized: "over 20 MB")
        case .mixedLineEndings: return String(localized: "mixed line endings (open it to replace there)")
        case .notRoundTrip: return String(localized: "encoding wouldn’t round-trip")
        case .cannotEncode: return String(localized: "replacement not encodable")
        case .changedSinceSearch: return String(localized: "changed since search")
        case .changedSincePreview: return String(localized: "changed since preview")
        case .changedSinceReplace: return String(localized: "changed since the replace")
        case .unreadable: return String(localized: "unreadable")
        case .unwritable: return String(localized: "couldn’t write")
        case .outsideFolder: return String(localized: "outside the folder")
        case .symbolicLink: return String(localized: "symbolic link")
        case .hardLinked: return String(localized: "hard-linked")
        case .readOnlyTab: return String(localized: "read-only tab")
        case .readOnly: return String(localized: "read-only")
        case .encodingUncertain: return String(localized: "encoding uncertain")
        case .insideGit: return String(localized: "inside .git")
        case .tabOutOfDate: return String(localized: "open tab out of date with the file")
        case .backupUnreadable: return String(localized: "backup copy unreadable")
        case .openInViewer: return String(localized: "open in a viewer tab")
        case .tooManyMatches: return String(localized: "too many matches (open it to replace there)")
        case .searchTooSlow: return String(localized: "the search took too long")
        }
    }
}

public struct SkippedFile: Sendable, Equatable {
    public var url: URL
    public var relativePath: String
    public var reason: ReplaceSkip
    /// Why, when the reason alone doesn't say (the error behind
    /// `backupUnreadable`).
    public var detail: String?

    public init(url: URL, relativePath: String, reason: ReplaceSkip, detail: String? = nil) {
        self.url = url
        self.relativePath = relativePath
        self.reason = reason
        self.detail = detail
    }

    /// "backup copy unreadable: permission denied", or the reason alone.
    public var why: String { detail.map { "\(reason.summary): \($0)" } ?? reason.summary }
}

/// What a planned file looked like on disk at preview time.
public struct DiskSource: Sendable, Equatable {
    public var stamp: DiskStamp
    public var sha256: Data
    public var encoding: TextEncoding
    public var lineEnding: LineEnding
}

public struct ReplaceFile: Sendable {
    public var url: URL
    public var relativePath: String
    /// The text the edits apply to: the decoded file, or the open tab's.
    public var sourceText: String
    public var edits: [ReplaceEdit]
    /// Nil when planned against an open tab's text.
    public var disk: DiskSource?
    /// Which file the edits were planned for (device and inode): the
    /// file the open tab read or saved, or the file read from disk.
    public var fileID: DiskStamp.FileID? = nil
}

/// An open tab's text, for planning, and the identity of the file the tab
/// last read or saved (its DiskStamp), not a fresh look at its path.
public struct OpenBuffer: Sendable, Equatable {
    public var text: String
    public var fileID: DiskStamp.FileID?

    public init(text: String, fileID: DiskStamp.FileID?) {
        self.text = text
        self.fileID = fileID
    }
}

public struct ReplacePlan: Sendable {
    public var query: ReplaceQuery
    public var root: URL
    public var files: [ReplaceFile]
    public var skipped: [SkippedFile]
    public var cancelled = false

    public var replacementCount: Int { files.reduce(0) { $0 + $1.edits.count } }

    public func skippedCount(_ r: ReplaceSkip) -> Int { skipped.filter { $0.reason == r }.count }
}

public struct ReplaceReport: Sendable {
    public var written: [URL] = []
    public var replacements = 0
    public var skipped: [SkippedFile] = []
    /// The undo store operation, if anything was written.
    public var operation: UUID?

    public init() {}
}

/// How far `FileReplace.apply` has got: each file checked again, the
/// originals backed up, each file written. `total` is the number of files
/// in that stage.
public struct ReplaceProgress: Sendable, Equatable {
    public enum Stage: Sendable, Equatable { case checking, backingUp, writing, restoring }
    public var stage: Stage
    public var done: Int
    public var total: Int

    public init(stage: Stage, done: Int, total: Int) {
        self.stage = stage
        self.done = done
        self.total = total
    }
}

public enum FileReplace {
    // MARK: Pure

    /// Every non-empty match of `regex` in `text` and its replacement, as
    /// the find bar's Replace All makes them (`FindEngine.replacement`).
    public static func edits(in text: String, regex: NSRegularExpression, query: ReplaceQuery) -> [ReplaceEdit] {
        edits(FindEngine.matches(regex, in: text as NSString), in: text, regex: regex, query: query, isCancelled: { false }) ?? []
    }

    /// The same for a plan, which shows every edit: at most `cap` of them, within the time a Replace All gets, and
    /// stopped by Cancel even in the middle of a file (astra-730). Throws `FindEngine.FindError`.
    static func boundedEdits(in text: String, regex: NSRegularExpression, query: ReplaceQuery, cap: Int, timeLimit: TimeInterval? = nil,
                             isCancelled: @Sendable () -> Bool) throws -> [ReplaceEdit] {
        let limit = timeLimit ?? FindEngine.timeLimit(forLength: text.utf16.count, interactive: false)
        let found = try FindEngine.boundedMatches(regex, in: text, timeLimit: limit, maxMatches: cap, isCancelled: isCancelled)
        guard let all = edits(found, in: text, regex: regex, query: query, isCancelled: isCancelled) else { throw FindEngine.FindError.cancelled }
        return all
    }

    /// nil: cancelled.
    private static func edits(_ found: [NSTextCheckingResult], in text: String, regex: NSRegularExpression, query: ReplaceQuery,
                              isCancelled: () -> Bool) -> [ReplaceEdit]? {
        guard !found.isEmpty else { return [] }
        let ns = text as NSString
        let index = LineIndex(ns)
        var out: [ReplaceEdit] = []
        out.reserveCapacity(found.count)
        for (i, m) in found.enumerated() {
            if i & 1023 == 1023, isCancelled() { return nil }
            let rep = FindEngine.replacement(for: m, in: ns, template: query.template, regex: regex, options: query.findOptions)
            let line = index.line(containing: m.range.location)
            let content = index.contentRange(ofLine: line)
            var loc = m.range.location - content.location
            let len = min(m.range.length, max(0, content.length - loc))
            // Only the part shown is copied: a file that is one long line would be copied whole for every match.
            var shown = content
            if content.length > 400 {
                let shift = max(0, min(loc - 100, content.length - 400))
                shown = NSRange(location: content.location + shift, length: 400)
                loc -= shift
            }
            let lineText = ns.substring(with: shown)
            let lr = NSRange(location: loc, length: min(len, max(0, (lineText as NSString).length - loc)))
            var edit = ReplaceEdit(range: m.range, replacement: rep, line: line + 1, lineText: lineText, lineRange: lr)
            let matched = ns.substring(with: m.range)
            var breaks = 0
            for u in matched.utf16 where u == 10 { breaks += 1 }
            edit.removedLineBreaks = breaks
            let cut = m.range.length > ReplaceEdit.removedPreviewLimit
            edit.removedCut = cut
            edit.removedText = cut ? ns.substring(with: NSRange(location: m.range.location, length: ReplaceEdit.removedPreviewLimit)) : matched
            if breaks > 0 {
                // The rest of the line the match ends on (the line holding the first kept character).
                let endLine = index.line(containing: min(NSMaxRange(m.range), max(0, ns.length - 1)))
                let endContent = index.contentRange(ofLine: endLine)
                let from = min(NSMaxRange(m.range), NSMaxRange(endContent))
                let rest = NSRange(location: from, length: max(0, NSMaxRange(endContent) - from))
                edit.tailText = ns.substring(with: NSRange(location: rest.location, length: min(rest.length, 200)))
            }
            out.append(edit)
        }
        return out
    }

    /// `text` with `edits` (sorted, non-overlapping) applied.
    public static func applying(_ edits: [ReplaceEdit], to text: String) -> String {
        let out = NSMutableString(string: text)
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) {
            out.replaceCharacters(in: e.range, with: e.replacement)
        }
        return out as String
    }

    /// The span covering every edit and its new text, for one undoable
    /// buffer change.
    public static func span(_ edits: [ReplaceEdit], in text: String) -> (NSRange, String)? {
        let sorted = edits.sorted { $0.range.location < $1.range.location }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        let span = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let ns = text as NSString
        guard NSMaxRange(span) <= ns.length else { return nil }
        let shifted = sorted.map { e -> ReplaceEdit in
            var e = e
            e.range.location -= span.location
            return e
        }
        return (span, applying(shifted, to: ns.substring(with: span)))
    }

    /// Whether `text` is exactly `source`, UTF-16 unit for UTF-16 unit.
    /// The planned ranges are UTF-16 offsets into `source`, so only the
    /// same units make them land on the same characters. Swift's `==` is
    /// canonical equivalence: "\u{E9}ab" equals "e\u{301}ab", one unit
    /// longer, where the range planned for "b" covers "a" (Sol's 21v-3).
    public static func sameSource(_ text: String, _ source: String) -> Bool {
        text.utf16.count == source.utf16.count && text.utf16.elementsEqual(source.utf16)
    }

    /// Why an open tab's buffer may not take `file`'s planned edits now,
    /// or nil. Same file only by identity, never by path alone: the file
    /// at the planned path now (`fileIDNow`) must be the one the tab read
    /// or saved (`tabFileID`, its recorded DiskStamp), else the tab is out
    /// of date with it (a sync client or a restore replaced the file at
    /// the same spelling, or it is gone; Sol 21v-3); and the one the plan
    /// was made for (`file.fileID`), else the file changed since the
    /// preview. The file the tab's own URL leads to now
    /// (`tabURLFileIDNow`) must be that same file too: a tab found through
    /// a hard link whose own name now leads to another file is out of date
    /// (Astra batch 23v). Then its text must be exactly the text the edits
    /// were planned against (`sameSource`).
    public static func tabRefusal(_ file: ReplaceFile, tabText: String, tabFileID: DiskStamp.FileID?,
                                  tabURLFileIDNow: DiskStamp.FileID?, fileIDNow: DiskStamp.FileID?) -> ReplaceSkip? {
        guard let now = fileIDNow, let tabID = tabFileID, tabID == now, tabURLFileIDNow == now else { return .tabOutOfDate }
        guard file.fileID == now else { return .changedSincePreview }
        return sameSource(tabText, file.sourceText) ? nil : .changedSincePreview
    }

    public static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    /// Same date (within DiskStamp's tolerance) and same size.
    static func same(_ a: DiskStamp, _ b: DiskStamp) -> Bool {
        !DiskStamp.changed(known: a, current: b) && a.size == b.size && (a.modified == nil) == (b.modified == nil)
    }

    /// Whether the file at `url` is still the one whose bytes were hashed
    /// (`checked`: its stamp from before they were read, with their
    /// digest). An edit in place that kept the size and put the date back
    /// is not (astra-593); a file that only got a tag or a chmod is.
    static func unchanged(_ url: URL, since checked: DiskStamp) -> Bool {
        let check = DiskCheck.run(known: checked, at: url, for: .save)
        return check.status == .same && check.current.map { same(checked, $0) } == true
    }

    // MARK: Plan

    private struct EditsRefused: Error { var why: ReplaceSkip }

    /// One file the search found.
    public struct Candidate: Sendable {
        public var url: URL
        public var relativePath: String
        /// The file's stamp when it was searched (nil: don't compare).
        public var searchStamp: DiskStamp?

        public init(url: URL, relativePath: String, searchStamp: DiskStamp?) {
            self.url = url
            self.relativePath = relativePath
            self.searchStamp = searchStamp
        }
    }

    /// Plans the replace. `buffers`: the text of files open in a tab, by
    /// standardized path; those are planned against that text, not disk,
    /// when the tab's recorded file is the file at that path now (else
    /// skipped as `tabOutOfDate`, neither the tab nor the disk planned).
    /// Reads files; call it off the main thread.
    /// `viewerFiles`: files open in a read-only viewer tab, skipped as
    /// `openInViewer` (astra-518).
    public static func plan(_ query: ReplaceQuery, root: URL, candidates: [Candidate], buffers: [String: OpenBuffer] = [:],
                            viewerFiles: [URL] = [],
                            maxFileSize: Int = 20 * 1024 * 1024, maxEditsPerFile: Int = FindEngine.findBarMatchCap,
                            maxEdits: Int = FindEngine.replaceAllMatchCap, isCancelled: @Sendable () -> Bool = { false }) throws -> ReplacePlan {
        let re = try FindEngine.regex(query.query, query.findOptions)
        if query.regex, let why = FindEngine.templateError(query.template, groupCount: re.numberOfCaptureGroups) { throw FindEngine.FindError.badTemplate(why) }
        var plan = ReplacePlan(query: query, root: root, files: [], skipped: [])
        var room = maxEdits
        /// The file's edits, or why it is left out; nil: cancelled.
        func editsNow(in text: String) -> Result<[ReplaceEdit], EditsRefused>? {
            do {
                return .success(try boundedEdits(in: text, regex: re, query: query, cap: min(room, maxEditsPerFile), isCancelled: isCancelled))
            } catch FindEngine.FindError.cancelled {
                return nil
            } catch FindEngine.FindError.tooManyMatches {
                return .failure(EditsRefused(why: .tooManyMatches))
            } catch {
                return .failure(EditsRefused(why: .searchTooSlow))
            }
        }
        for c in candidates {
            if isCancelled() { plan.cancelled = true; break }
            func skip(_ r: ReplaceSkip) { plan.skipped.append(SkippedFile(url: c.url, relativePath: c.relativePath, reason: r)) }
            let key = c.url.standardizedFileURL.path
            if isViewerFile(c.url, viewerFiles) { skip(.openInViewer); continue }
            if let buffer = buffers[key] {
                // The tab's text is this file's only if the tab read or saved the file there now.
                guard let id = buffer.fileID, DiskStamp.of(c.url)?.identity == id else { skip(.tabOutOfDate); continue }
                let text = buffer.text
                guard let made = editsNow(in: text) else { plan.cancelled = true; break }
                guard case .success(let edits) = made else {
                    if case .failure(let e) = made { skip(e.why) }
                    continue
                }
                if !edits.isEmpty {
                    // A PDF of plain characters open as text: skipped, as it is with its tab closed.
                    if hasBinaryMagic(Data(text.utf8)) { skip(.binary); continue }
                    room -= edits.count
                    plan.files.append(ReplaceFile(url: c.url, relativePath: c.relativePath, sourceText: text, edits: edits, disk: nil, fileID: id))
                }
                continue
            }
            if let refusal = refusal(c.url, root: root) { skip(refusal); continue }
            guard let stamp = DiskStamp.of(c.url) else { skip(.unreadable); continue }
            if let s = c.searchStamp, !same(s, stamp) {
                skip(.changedSinceSearch); continue
            }
            if (stamp.size ?? 0) > maxFileSize { skip(.tooLarge); continue }
            guard let data = try? Data(contentsOf: c.url) else { skip(.unreadable); continue }
            if skipsAsBinary(data) { skip(.binary); continue }
            guard let decoded = TextCodec.decode(data) else { skip(.binary); continue }
            // looksBinary only inspects the first 8 KB; a binary file with a long
            // ASCII preamble can still hold NUL bytes later (astra-172).
            if !decoded.encoding.isUTF16 && data.contains(0) { skip(.binary); continue }
            if decoded.mixedLineEndings { skip(.mixedLineEndings); continue }
            guard TextCodec.encode(decoded.text, encoding: decoded.encoding, lineEnding: decoded.lineEnding) == data else {
                skip(.notRoundTrip); continue
            }
            guard let made = editsNow(in: decoded.text) else { plan.cancelled = true; break }
            guard case .success(let edits) = made else {
                if case .failure(let e) = made { skip(e.why) }
                continue
            }
            guard !edits.isEmpty else { continue }
            room -= edits.count
            let replacements = edits.map(\.replacement).joined()
            if !TextCodec.canEncode(replacements, as: decoded.encoding) { skip(.cannotEncode); continue }
            if encodingUncertain(decoded, data: data, replacements: replacements, edits: edits) {
                skip(.encodingUncertain); continue
            }
            plan.files.append(ReplaceFile(url: c.url, relativePath: c.relativePath, sourceText: decoded.text, edits: edits,
                                          disk: DiskSource(stamp: stamp, sha256: sha256(data), encoding: decoded.encoding,
                                                           lineEnding: decoded.lineEnding),
                                          fileID: stamp.identity))
        }
        return plan
    }

    /// Whether `url` is one of `viewers`: the same standardized path, the
    /// same path with links resolved, or the same file by identity (a hard
    /// link, or another spelling).
    public static func isViewerFile(_ url: URL, _ viewers: [URL]) -> Bool {
        guard !viewers.isEmpty else { return false }
        let std = url.standardizedFileURL.path
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        let id = DiskStamp.of(url)?.identity
        for v in viewers {
            if v.standardizedFileURL.path == std { return true }
            if v.standardizedFileURL.resolvingSymlinksInPath().path == resolved { return true }
            if let id, let vid = DiskStamp.of(v)?.identity, vid == id { return true }
        }
        return false
    }

    /// Candidates for open tabs whose files the disk search may not have
    /// listed: a match that exists only in an unsaved tab's text is not on
    /// disk, so the search never reports its file (astra-181). The files
    /// of `openTabs` that the search visits (same folder, filters and
    /// .gitignore rules) and that aren't candidates yet. The stamp is nil:
    /// they are planned from the tab's text.
    public static func openTabCandidates(_ openTabs: [URL], options: FileSearchOptions,
                                         existing: [Candidate]) -> [Candidate] {
        var seen = Set(existing.map { $0.url.standardizedFileURL.path })
        // The same file under another name (an alias, a hard link) is a candidate already.
        var seenIDs = existing.compactMap { DiskStamp.of($0.url)?.identity }
        var out: [Candidate] = []
        for u in openTabs {
            let key = u.standardizedFileURL.path
            let id = DiskStamp.of(u)?.identity
            guard !seen.contains(key), !seenIDs.contains(where: { $0 == id }), let v = FileSearch.visits(u, options: options) else { continue }
            guard v.size <= options.maxFileSize else { continue }
            seen.insert(key)
            if let id { seenIDs.append(id) }
            out.append(Candidate(url: u, relativePath: v.relativePath, searchStamp: nil))
        }
        return out
    }

    /// Binary by the first bytes: control bytes or a NUL (the editor's rule), or a binary format's magic, which can start
    /// with text-like bytes (a binary plist, a PDF). Find in Files skips by it too, so it lists no hits Replace would
    /// skip. Replace also skips a NUL past those bytes (astra-172); the editor opens such a file as text, so Find reads it.
    static func skipsAsBinary(_ data: Data) -> Bool {
        FileSearch.looksBinary(data) || TextCodec.looksBinary(data)
            || PlistFile.isBinaryPlist(data.prefix(8)) || hasBinaryMagic(data)
    }

    /// Whether `data` starts with the magic of a file format that is not
    /// text, though its first bytes can read as text: PDF (`%PDF-`), an
    /// image (PNG, GIF, JPEG, and the others `ImageFormat` knows), a zip
    /// (`PK`, which also holds Office and iWork files), a binary plist.
    /// Replacing in such a file changes its length and breaks its offsets.
    static func hasBinaryMagic(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(DocumentKind.prefixLength))
        if DocumentKind.hasPDFHeader(head)
            || ImageFormat.detect(head, fileSize: data.count) != nil
            || MediaFormat.detect(head) != nil
            || PlistFile.isBinaryPlist(head.prefix(8))
            || head.starts(with: OfficeFormat.oleMagic) {
            return true
        }
        // Non-byte-0 signatures (astra-172):
        // - PDF (ISO 32000-1 Appendix H): %PDF-N.M followed by CR/LF within the first 1024 bytes.
        // - PNG after a short preamble/BOM within the first 1024 bytes.
        // - Prepended/SFX ZIP local/EOCD/spanned headers within the first 8192 bytes,
        //   or a structurally valid ZIP End-of-Central-Directory record at the tail.
        let window1K = data.prefix(1024)
        if hasNonByteZeroPDFHeader(window1K) || containsBytes(window1K, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return true
        }
        let window8K = data.prefix(8192)
        if containsBytes(window8K, [0x50, 0x4B, 0x03, 0x04])
            || containsBytes(window8K, [0x50, 0x4B, 0x05, 0x06])
            || containsBytes(window8K, [0x50, 0x4B, 0x07, 0x08])
            || hasZipEOCD(data) {
            return true
        }
        return false
    }

    /// Whether window contains a real PDF header (%PDF-N.M followed by CR, LF, or EOF)
    /// anywhere in the first 1024 bytes (ISO 32000-1 Appendix H). Requiring the version and
    /// line break avoids false positives on source code or prose that merely mention %PDF-.
    private static func hasNonByteZeroPDFHeader(_ window: Data) -> Bool {
        let magic = DocumentKind.pdfMagic // "%PDF-"
        guard window.count >= magic.count + 3 else { return false }
        return window.withUnsafeBytes { raw -> Bool in
            let b = raw.bindMemory(to: UInt8.self)
            let limit = b.count - (magic.count + 3)
            var i = 0
            while i <= limit {
                if b[i] == magic[0], b[i + 1] == magic[1], b[i + 2] == magic[2], b[i + 3] == magic[3], b[i + 4] == magic[4] {
                    let major = b[i + 5], dot = b[i + 6], minor = b[i + 7]
                    if major >= 0x30, major <= 0x39, dot == 0x2E, minor >= 0x30, minor <= 0x39 {
                        let next = i + 8
                        if next == b.count || b[next] == 0x0A || b[next] == 0x0D {
                            return true
                        }
                    }
                }
                i += 1
            }
            return false
        }
    }

    private static func containsBytes(_ haystack: Data, _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBytes { raw -> Bool in
            let b = raw.bindMemory(to: UInt8.self)
            let last = b.count - needle.count
            let first = needle[0]
            var i = 0
            while i <= last {
                if b[i] == first {
                    var match = true
                    for j in 1..<needle.count where b[i + j] != needle[j] {
                        match = false; break
                    }
                    if match { return true }
                }
                i += 1
            }
            return false
        }
    }

    /// Structurally valid ZIP End of Central Directory record (PK 05 06) in the last 65,557 bytes.
    private static func hasZipEOCD(_ data: Data) -> Bool {
        guard data.count >= 22 else { return false }
        let tailLen = min(data.count, 65_557)
        let tail = data.suffix(tailLen)
        return tail.withUnsafeBytes { raw -> Bool in
            let b = raw.bindMemory(to: UInt8.self)
            var i = b.count - 22
            while i >= 0 {
                if b[i] == 0x50, b[i + 1] == 0x4B, b[i + 2] == 0x05, b[i + 3] == 0x06 {
                    let commentLen = Int(b[i + 20]) | (Int(b[i + 21]) << 8)
                    if i + 22 + commentLen == b.count { return true }
                }
                i -= 1
            }
            return false
        }
    }

    /// Whether an 8-bit `encoding` (a guess: no BOM, not valid UTF-8) is
    /// too uncertain to write: the replacement has non-ASCII text, or the
    /// bytes hold well-formed UTF-8 multibyte sequences (UTF-8 with a stray
    /// byte, which would end up with two encodings in one file).
    static func encodingUncertain(_ encoding: TextEncoding, data: Data, replacements: String) -> Bool {
        switch encoding {
        case .latin1, .windows1252, .macRoman:
            return !replacements.unicodeScalars.allSatisfy(\.isASCII) || containsUTF8Multibyte(data)
        case .utf8, .utf8BOM, .utf16LE, .utf16LENoBOM, .utf16BE, .utf16BENoBOM:
            return false
        }
    }

    /// A Western encoding can round-trip a Shift-JIS pair while exposing its trail byte as ASCII.
    /// The pair check applies only when the file shows positive Shift-JIS evidence (`hasShiftJISEvidence`):
    /// a lead-byte range alone is not evidence, since cp1252 accented letters (0xE9) and smart quotes
    /// or dashes (0x91-0x97) live there. Any other Western-guessed file gets no extra refusal. Known limits:
    /// a Shift-JIS file with fewer than two full-width kana (kanji only, half-width katakana only, one kana) or
    /// with more invalid sequences than the tolerance of `hasShiftJISEvidence` has no evidence and is not refused.
    private static func encodingUncertain(_ decoded: DecodedText, data: Data, replacements: String, edits: [ReplaceEdit]) -> Bool {
        if encodingUncertain(decoded.encoding, data: data, replacements: replacements) { return true }
        guard decoded.encodingGuessed else { return false }
        let text = decoded.text as NSString
        var evidence: Bool?
        return edits.contains { edit in
            var start = edit.range.location
            let end = NSMaxRange(edit.range)
            for unit in edit.replacement.utf16 {
                guard start < end, text.character(at: start) == unit else { break }
                start += 1
            }
            guard start < end else { return false }
            // Either byte can overlap the part of the match after the common prefix.
            for lead in max(0, start - 1)..<end {
                guard text.character(at: lead) >= 0x80, lead + 1 < text.length,
                      (0x40...0x7E).contains(text.character(at: lead + 1)) else { continue }
                let character = text.substring(with: NSRange(location: lead, length: 1))
                guard let byte = character.data(using: decoded.encoding.foundation)?.first else { continue }
                guard (0x81...0x9F).contains(byte) || (0xE0...0xFC).contains(byte) else { continue }
                if evidence == nil { evidence = hasShiftJISEvidence(data) }
                if evidence == true { return true }
            }
            return false
        }
    }

    /// Whether `data` is Shift-JIS with at least two full-width kana in it (Hiragana U+3040-309F or Katakana
    /// U+30A0-30FF). Kanji alone and half-width katakana alone are NOT evidence: Latin-1 ä ö ü followed by a
    /// letter (0xE4 0xF6 0xFC are Shift-JIS lead bytes) read as kanji, and Ä Ö Ü ß (0xC4 0xD6 0xDC 0xDF) are
    /// half-width katakana, so ordinary German, Spanish or Portuguese text decodes as Shift-JIS with both.
    /// Two ways in:
    /// 1. All of it decodes as Shift-JIS (Foundation gives nil for invalid input; a U+FFFD in the result is
    ///    refused too) and the text holds at least two full-width kana scalars.
    /// 2. (astra-686-l2) A damaged file: it does not decode as a whole, but a tolerant scan finds at least two
    ///    full-width kana AND few invalid sequences. Bytes are read as ASCII, half-width katakana (0xA1-0xDF), a valid
    ///    two-byte pair (lead 0x81-0x9F or 0xE0-0xFC, checked by Foundation), or else ONE invalid sequence: one byte,
    ///    or a lead plus a byte that can never be a trail or a character of its own (0x80, 0xA0, 0xFD-0xFF), and the
    ///    scan resumes after it. Evidence needs invalid sequences <= max(1, bytes / 100) AND at least 3 valid non-ASCII
    ///    units per invalid one. The ratio keeps a cp1252 file with a few kana-like pairs apart from a Japanese one:
    ///    "f\u{192}x and g\u{192}y \u{20AC}5" is two katakana pairs beside one invalid byte (2:1), while one stray byte in a
    ///    real Japanese file sits among many characters.
    static func hasShiftJISEvidence(_ data: Data) -> Bool {
        if let s = String(data: data, encoding: .shiftJIS) {
            return !s.unicodeScalars.contains("\u{FFFD}") && fullWidthKanaCount(s.unicodeScalars) >= 2
        }
        let bytes = [UInt8](data)
        let maxInvalid = max(1, bytes.count / 100)
        var invalid = 0, valid = 0, kana = 0
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b < 0x80 { i += 1; continue }
            if (0xA1...0xDF).contains(b) { valid += 1; i += 1; continue }
            if (0x81...0x9F).contains(b) || (0xE0...0xFC).contains(b), i + 1 < bytes.count {
                if let pair = String(data: Data([b, bytes[i + 1]]), encoding: .shiftJIS), !pair.unicodeScalars.contains("\u{FFFD}") {
                    valid += 1
                    kana += fullWidthKanaCount(pair.unicodeScalars)
                    i += 2
                    continue
                }
                let next = bytes[i + 1]
                if next == 0x80 || next == 0xA0 || next >= 0xFD { i += 1 }   // the damaged pair is one invalid sequence
            }
            invalid += 1
            if invalid > maxInvalid { return false }
            i += 1
        }
        return kana >= 2 && valid >= 3 * invalid
    }

    private static func fullWidthKanaCount(_ scalars: String.UnicodeScalarView) -> Int {
        scalars.reduce(0) { $0 + ((0x3040...0x30FF).contains($1.value) ? 1 : 0) }
    }

    /// Whether `data` holds at least one well-formed UTF-8 multibyte sequence.
    static func containsUTF8Multibyte(_ data: Data) -> Bool {
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Bool in
            let n = b.count
            var i = 0
            func cont(_ k: Int, _ lo: UInt8 = 0x80, _ hi: UInt8 = 0xBF) -> Bool { k < n && b[k] >= lo && b[k] <= hi }
            while i < n {
                let c = b[i]
                if c < 0x80 { i += 1; continue }
                switch c {
                case 0xC2...0xDF: if cont(i + 1) { return true }
                case 0xE0: if cont(i + 1, 0xA0) && cont(i + 2) { return true }
                case 0xE1...0xEC, 0xEE, 0xEF: if cont(i + 1) && cont(i + 2) { return true }
                case 0xED: if cont(i + 1, 0x80, 0x9F) && cont(i + 2) { return true }
                case 0xF0: if cont(i + 1, 0x90) && cont(i + 2) && cont(i + 3) { return true }
                case 0xF1...0xF3: if cont(i + 1) && cont(i + 2) && cont(i + 3) { return true }
                case 0xF4: if cont(i + 1, 0x80, 0x8F) && cont(i + 2) && cont(i + 3) { return true }
                default: break
                }
                i += 1
            }
            return false
        }
    }

    /// Whether `url` is a .git file or inside a .git folder (anywhere on
    /// its path): never written, whatever the Exclude field says.
    static func isInsideGit(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains(".git")
    }

    /// Why `url` may not be written: a symbolic link, hard-linked, not a
    /// regular file, inside .git, (links resolved) outside `root`, or
    /// read-only.
    static func refusal(_ url: URL, root: URL) -> ReplaceSkip? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return .unreadable }
        if st.st_mode & S_IFMT == S_IFLNK { return .symbolicLink }
        guard st.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        if st.st_nlink > 1 { return .hardLinked }
        if isInsideGit(url) { return .insideGit }
        guard SafePaths.isInside(url, root) else { return .outsideFolder }
        // The rename needs only a writable folder: honour the file's own permission.
        if access(url.path, W_OK) != 0 { return .readOnly }
        return nil
    }

    // MARK: Apply (disk)

    /// Writes the planned disk files (`files` with `disk` set and only the
    /// edits to make). Each is checked again (date, size, SHA-256) first;
    /// every original goes to `store` before the first write. Files open
    /// in a tab (`disk == nil`) are ignored here: the app edits those.
    /// Reads, hashes and writes files: the app calls it off the main
    /// thread, one at a time, and shows `progress` (called on the calling
    /// thread after each file of each stage).
    ///
    /// `betweenWriteAndRename` is a test seam: it runs for each file after
    /// its temp file is written and just before the last stamp check and the
    /// rename, so a test can put an outside save in that gap.
    public static func apply(_ files: [ReplaceFile], query: ReplaceQuery, root: URL, store: ReplaceUndoStore,
                             progress: (ReplaceProgress) -> Void = { _ in },
                             betweenWriteAndRename: ((URL) -> Void)? = nil) -> ReplaceReport {
        var report = ReplaceReport()
        // A template the pattern can't fill is refused before any file is touched.
        if FindEngine.templateError(query.template, pattern: query.query, options: query.findOptions) != nil { return report }
        struct Prepared { var file: ReplaceFile; var checked: DiskStamp; var original: Data; var new: Data; var mode: mode_t; var count: Int }
        var ready: [Prepared] = []
        let targets = files.filter { $0.disk != nil && !$0.edits.isEmpty }
        for (n, f) in targets.enumerated() {
            defer { progress(ReplaceProgress(stage: .checking, done: n + 1, total: targets.count)) }
            guard let disk = f.disk, !f.edits.isEmpty else { continue }
            func skip(_ r: ReplaceSkip) { report.skipped.append(SkippedFile(url: f.url, relativePath: f.relativePath, reason: r)) }
            if let refusal = refusal(f.url, root: root) { skip(refusal); continue }
            // The bytes and their stamp from one descriptor.
            guard let (data, read) = try? TextCodec.snapshotStamped(of: f.url) else { skip(.unreadable); continue }
            var now = read
            guard same(disk.stamp, now), sha256(data) == disk.sha256 else { skip(.changedSincePreview); continue }
            now.digest = disk.sha256
            guard let new = TextCodec.encode(applying(f.edits, to: f.sourceText), encoding: disk.encoding, lineEnding: disk.lineEnding) else {
                skip(.cannotEncode); continue
            }
            var st = stat()
            guard stat(f.url.path, &st) == 0 else { skip(.unreadable); continue }
            ready.append(Prepared(file: f, checked: now, original: data, new: new, mode: st.st_mode & 0o7777, count: f.edits.count))
        }
        guard !ready.isEmpty else { return report }
        sweepTempFiles(for: ready.map(\.file.url))

        // The originals, all of them, before the first write.
        let op: ReplaceUndoStore.Operation
        do {
            op = try store.begin(query: query, root: root)
            for (k, p) in ready.enumerated() {
                try op.backup(p.original, index: k, for: p.file.url, written: p.new, mode: p.mode)
                progress(ReplaceProgress(stage: .backingUp, done: k + 1, total: ready.count))
            }
            try op.save()
        } catch {
            for p in ready { report.skipped.append(SkippedFile(url: p.file.url, relativePath: p.file.relativePath, reason: .unwritable)) }
            return report
        }

        for (k, p) in ready.enumerated() {
            defer { progress(ReplaceProgress(stage: .writing, done: k + 1, total: ready.count)) }
            // Last look just before the rename.
            guard unchanged(p.file.url, since: p.checked) else {
                op.drop(index: k)
                report.skipped.append(SkippedFile(url: p.file.url, relativePath: p.file.relativePath, reason: .changedSincePreview))
                continue
            }
            do {
                let url = p.file.url
                // The stamp check above was before the temp file was written (big
                // files take a while): look again right before the rename, so a
                // save made in between is skipped, not overwritten.
                try atomicWrite(p.new, to: url, mode: p.mode, root: root, expecting: p.checked) { betweenWriteAndRename?(url) }
                op.noteWritten(index: k, stamp: DiskStamp.of(p.file.url))
                report.written.append(p.file.url)
                report.replacements += p.count
            } catch is TreeWrite.ChangedBeforeRename {
                op.drop(index: k)
                report.skipped.append(SkippedFile(url: p.file.url, relativePath: p.file.relativePath, reason: .changedSincePreview))
            } catch {
                op.drop(index: k)
                // Made read-only after the checks: said as at the preview.
                let reason: ReplaceSkip = error is TreeWrite.ReadOnly ? .readOnly : .unwritable
                report.skipped.append(SkippedFile(url: p.file.url, relativePath: p.file.relativePath, reason: reason))
            }
        }
        try? op.save()
        report.operation = report.written.isEmpty ? nil : op.id
        return report
    }

    /// The suffix of `atomicWrite`'s temp files: `.<name>.owlink-XXXXXX`.
    static let tempMarker = ".owlink-"

    /// The owner record: an extended attribute `atomicWrite` puts on its temp
    /// file as soon as it is made and takes off just before the rename (so a
    /// written file never carries it). The sweep removes only files with it.
    static let ownerAttribute = "com.owlink.replace-temp"

    static func hasOwnerRecord(_ path: String) -> Bool {
        var buf = [UInt8](repeating: 0, count: 8)
        let n = getxattr(path, ownerAttribute, &buf, buf.count, 0, XATTR_NOFOLLOW)
        return n == 1 && buf[0] == 0x31
    }

    /// Removes temp files a crashed or killed write left next to `urls`
    /// (`.<name>.owlink-XXXXXX` for one of those names, a regular file
    /// owned by this user, over a minute old). One listing per folder.
    static func sweepTempFiles(for urls: [URL], now: Date = Date()) {
        var byDir: [String: Set<String>] = [:]
        for u in urls { byDir[u.deletingLastPathComponent().path, default: []].insert(u.lastPathComponent) }
        let fm = FileManager.default
        for (dir, names) in byDir {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasPrefix(".") {
                guard let r = item.range(of: tempMarker, options: .backwards) else { continue }
                let suffix = item[r.upperBound...]
                // The marker at index 0 is a hidden file of its own (`.owlink-settings`), not a temp file.
                guard r.lowerBound > item.startIndex, suffix.count == 6,
                      suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { continue }
                let name = String(item[item.index(after: item.startIndex)..<r.lowerBound])
                guard names.contains(name) else { continue }
                let path = dir + "/" + item
                var st = stat()
                guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
                      now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) > 60 else { continue }
                // The name alone is not proof: a user's own `.<name>.owlink-backup` has the same
                // shape. Only a file carrying the owner record `atomicWrite` set is ours.
                guard hasOwnerRecord(path) else { continue }
                unlink(path)
            }
        }
    }

    /// Replaces `url`'s contents atomically: a temp file in the same folder
    /// (so the rename can't cross volumes) gets the bytes, then the file's
    /// ACL and extended attributes (copyfile) and exactly its mode, then is
    /// renamed over it. Not its dates: the new contents get a new
    /// modification date, so rsync, make and other editors see the change.
    ///
    /// With `root`, the folders from `root` down to the file are opened one
    /// at a time without following symbolic links, and the temp file, the
    /// checks and the rename all happen relative to that open folder: a
    /// folder on the way swapped for a link after the checks (to send the
    /// write outside `root`) makes the write fail instead (security review
    /// 0.2.1). Without `root`, only the file's own folder is opened.
    ///
    /// `beforeRename` runs after the temp file is complete and just before
    /// the rename; if it throws, the temp file is removed and the file is
    /// left as it was. `expecting`: after that, the file in the open folder
    /// must still be the one this stamp describes, bytes included when its
    /// change time moved (DiskContent.holds), or ChangedBeforeRename.
    public static func atomicWrite(_ data: Data, to url: URL, mode: mode_t, root: URL? = nil, expecting: DiskStamp? = nil,
                                   beforeRename: (() throws -> Void)? = nil) throws {
        let dirfd: Int32
        if let root {
            guard let rel = TreeWrite.relativeDirectories(of: url, under: root) else { throw CocoaError(.fileWriteNoPermission) }
            dirfd = TreeWrite.openDirectory(root: root.standardizedFileURL.path, components: rel)
        } else {
            dirfd = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard dirfd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(dirfd) }
        try TreeWrite.replace(data, name: url.lastPathComponent, in: dirfd, mode: mode, expecting: expecting, beforeRename: beforeRename)
    }
}

/// When the Find in Files Folder field may be changed from outside the panel.
public enum ReplaceFolderPolicy {
    /// Not while a replace preview is being prepared, is up or its write
    /// runs: the plan's root is the folder it was made from, and Replace All
    /// writes there (astra-180; while preparing, astra-665).
    public static func mayChangeFolder(previewing: Bool, planning: Bool, replacing: Bool) -> Bool {
        !previewing && !planning && !replacing
    }
}

/// File writes relative to an open folder (openat/renameat), for Replace
/// in Files and its undo.
enum TreeWrite {
    /// The file isn't writable (read-only now) at the last check before
    /// the rename; nothing was changed.
    struct ReadOnly: Error {}

    /// The file changed on disk after the last check and before the
    /// rename (an outside save); nothing was changed.
    struct ChangedBeforeRename: Error {}

    /// The folder names from `root` down to `url`'s folder (empty when the
    /// file is directly in `root`); nil when `url` isn't under `root` as
    /// written (or under `root` with its own links resolved).
    static func relativeDirectories(of url: URL, under root: URL) -> [String]? {
        let file = url.standardizedFileURL.pathComponents
        for base in [root.standardizedFileURL.pathComponents, root.standardizedFileURL.resolvingSymlinksInPath().pathComponents] {
            guard file.count > base.count, Array(file.prefix(base.count)) == base else { continue }
            let dirs = Array(file.dropFirst(base.count).dropLast())
            guard !dirs.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else { return nil }
            return dirs
        }
        return nil
    }

    /// `root` (its own path may hold links: the folder the user chose),
    /// then each of `components` with O_NOFOLLOW: a link anywhere below
    /// `root` fails the open. Returns the last folder's descriptor, or -1.
    static func openDirectory(root: String, components: [String]) -> Int32 {
        var fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return -1 }
        for c in components {
            let next = openat(fd, c, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { return -1 }
            fd = next
        }
        return fd
    }

    /// Writes `data` over `name` in the open folder `dirfd`: `name` must be
    /// a regular file with one link (checked here, on the folder, right
    /// before the write); temp file made with O_EXCL | O_NOFOLLOW; ACL and
    /// extended attributes copied from the file (fcopyfile); exact mode;
    /// then renameat. The temp file is removed on any failure.
    ///
    /// renameat replaces a read-only file as long as its folder is
    /// writable, so the file's own write permission is checked again right
    /// before it (faccessat, not following a link): a file made read-only
    /// since the earlier checks throws `ReadOnly` and is left alone
    /// (release review 0.2.1 M2).
    static func replace(_ data: Data, name: String, in dirfd: Int32, mode: mode_t, expecting: DiskStamp? = nil,
                        beforeRename: (() throws -> Void)? = nil, afterLastLook: (() -> Void)? = nil) throws {
        // One name, by the bytes openat and renameat get: a NUL would cut it
        // short and a slash before a combining mark would make it a path
        // (Astra batch 6 must-fix 1).
        guard Beneath.isName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        var st = stat()
        guard fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let src = openat(dirfd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard src >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(src) }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var tmp = ""
        var fd: Int32 = -1
        for _ in 0..<64 {
            tmp = "." + name + FileReplace.tempMarker + String((0..<6).map { _ in alphabet.randomElement()! })
            fd = openat(dirfd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd >= 0 || errno != EEXIST { break }
        }
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        func markOwned() { _ = fsetxattr(fd, FileReplace.ownerAttribute, "1", 1, 0, 0) }
        markOwned()
        var ok = data.withUnsafeBytes { buf -> Bool in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n < 0 { if errno == EINTR { continue }; return false }
                off += n
            }
            return true
        }
        if ok { ok = fsync(fd) == 0 }
        if ok {
            // ACL and xattrs from the file being replaced (not COPYFILE_STAT:
            // that copies the old dates too); then the mode exactly.
            _ = fcopyfile(src, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
            DocumentWrite.keepDateAndFlags(of: st, on: fd)
            markOwned()
            ok = fchmod(fd, mode) == 0
        }
        // The fd stays open until the owner record is off, just before the rename.
        if ok, let beforeRename {
            do { try beforeRename() } catch { close(fd); unlinkat(dirfd, tmp, 0); throw error }
        }
        if ok, faccessat(dirfd, name, W_OK, AT_SYMLINK_NOFOLLOW) != 0 {
            close(fd)
            unlinkat(dirfd, tmp, 0)
            throw ReadOnly()
        }
        // Its permissions as they are now: they may have changed since `mode` was read (astra-687).
        var latest = stat()
        if ok, fstatat(dirfd, name, &latest, AT_SYMLINK_NOFOLLOW) == 0, latest.st_mode & S_IFMT == S_IFREG, latest.st_mode & 0o7777 != mode {
            ok = fchmod(fd, latest.st_mode & 0o7777) == 0
        }
        if ok { fremovexattr(fd, FileReplace.ownerAttribute, 0) }
        // The last look, through the folder the rename uses: the path may lead elsewhere by now.
        if ok, let expecting, DiskContent.holds(expecting, name: name, in: dirfd, trusted: DiskContent.trustsChangeTime(dirfd)) != true {
            close(fd)
            unlinkat(dirfd, tmp, 0)
            throw ChangedBeforeRename()
        }
        close(fd)
        guard ok, latest.st_ino != 0 else {
            unlinkat(dirfd, tmp, 0)
            throw CocoaError(.fileWriteUnknown)
        }
        afterLastLook?()
        var tempIsTheirs = false
        let placed = Result { try DocumentWrite.putInPlace(tmp, over: name, in: dirfd, checked: latest, url: URL(fileURLWithPath: name), tempIsTheirs: &tempIsTheirs) }
        if case .success(true) = placed { return }
        if !tempIsTheirs { unlinkat(dirfd, tmp, 0) }
        if case .success(false) = placed { throw ChangedBeforeRename() }
        throw CocoaError(.fileWriteUnknown)
    }
}

// MARK: - Undo store

/// The originals of each Replace in Files operation, so Undo Replace in
/// Files can put them back: `<root>/<uuid>/` (owner-only, 0700) holds
/// `manifest.json` and one backup file per written file. Kept for the
/// last 5 operations or 7 days.
public final class ReplaceUndoStore: @unchecked Sendable {
    public let root: URL

    /// ~/Library/Application Support/Cedric/ReplaceUndo
    public static var defaultRoot: URL { PrivateDirectory.supportRoot.appendingPathComponent("ReplaceUndo", isDirectory: true) }

    public init(root: URL = ReplaceUndoStore.defaultRoot) { self.root = root }

    public struct Entry: Codable, Sendable, Equatable {
        public var path: String
        public var backup: String
        public var originalSHA256: String
        public var writtenSHA256: String
        public var mode: UInt16
        public var originalSize: Int
        public var writtenModified: Date?
        /// Saved once the writes are done: a crash before that leaves it
        /// false for files that were written, so undo goes by the bytes
        /// (SHA-256) and the backup's mode (`Manifest.marksBackups`) too.
        public var written: Bool
        public var restored = false
        /// Not written (changed since the preview, or the write failed).
        /// Optional: manifests from before 0.2.0's review have no such key.
        public var dropped: Bool?
    }

    public struct Manifest: Codable, Sendable {
        public var id: UUID
        public var date: Date
        public var query: ReplaceQuery
        public var entries: [Entry]
        public var undone = false
        /// The searched folder: undo writes relative to it, links refused
        /// on the way (as the replace did). Optional: older manifests.
        public var root: String?
        /// Each backup says by its mode whether its file was written (`Operation.noteWritten`). Nil: an older
        /// version's operation, which has only the `written` flags of the last save.
        public var marksBackups: Bool?
    }

    /// The mode of a backup whose file the replace wrote (owner execute added; the others stay 0600).
    static let writtenBackupMode: mode_t = 0o700

    public final class Operation: @unchecked Sendable {
        public let id: UUID
        let dir: URL
        var manifest: Manifest

        init(dir: URL, manifest: Manifest) {
            self.dir = dir
            self.manifest = manifest
            id = manifest.id
        }

        func backup(_ original: Data, index: Int, for url: URL, written: Data, mode: mode_t) throws {
            let name = "\(index).orig"
            try PrivateDirectory.writePrivateFile(original, to: dir.appendingPathComponent(name))
            manifest.entries.append(Entry(path: url.standardizedFileURL.path, backup: name,
                                          originalSHA256: FileReplace.sha256(original).sha256Hex,
                                          writtenSHA256: FileReplace.sha256(written).sha256Hex, mode: UInt16(mode),
                                          originalSize: original.count, writtenModified: nil, written: false))
        }

        /// Said at once on the backup itself, by its mode: that takes no space on a full disk and no rewrite of
        /// the manifest for each file, and holds if the last `save` fails or the app dies before it.
        func noteWritten(index: Int, stamp: DiskStamp?) {
            _ = chmod(dir.appendingPathComponent(manifest.entries[index].backup).path, ReplaceUndoStore.writtenBackupMode)
            manifest.entries[index].written = true
            manifest.entries[index].writtenModified = stamp?.modified
        }

        func drop(index: Int) {
            manifest.entries[index].written = false
            manifest.entries[index].dropped = true
        }

        func save() throws {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            try PrivateDirectory.writePrivateFile(try enc.encode(manifest), to: dir.appendingPathComponent("manifest.json"))
        }
    }

    func begin(query: ReplaceQuery, root folder: URL? = nil, now: Date = Date()) throws -> Operation {
        let id = UUID()
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try PrivateDirectory.make(dir, root: root)
        // The originals of replaced files: kept 7 days for Undo, not backed up.
        PrivateDirectory.excludeFromBackup(root)
        let op = Operation(dir: dir, manifest: Manifest(id: id, date: now, query: query, entries: [],
                                                        root: folder?.standardizedFileURL.path, marksBackups: true))
        try op.save()
        // After the new folder exists, so the 5 kept include it.
        prune(now: now, keeping: id)
        return op
    }

    public func manifest(_ id: UUID) -> Manifest? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let d = try? Data(contentsOf: root.appendingPathComponent(id.uuidString).appendingPathComponent("manifest.json")) else { return nil }
        return try? dec.decode(Manifest.self, from: d)
    }

    public struct UndoReport: Sendable {
        public var restored: [URL] = []
        public var skipped: [SkippedFile] = []
        /// Files left to restore that a later undo may still put back
        /// (read-only now, the write failed, or the backup copy couldn't
        /// be read): the operation stays
        /// undoable. False when everything was decided.
        public var remaining = false
    }

    /// Puts back every backed-up file whose bytes are exactly what the
    /// replace wrote, decided from its SHA-256, and which the replace is
    /// known to have written (the manifest's flag, or the backup's mode when
    /// that was never saved): the same bytes in a file it skipped or never
    /// got to are somebody else's. A file still holding
    /// the original needs nothing; one changed since is skipped and
    /// reported, as is one now read-only or whose backup copy can't be
    /// read (both left to a later undo, with the reason). The
    /// operation is marked undone only when nothing is left to retry.
    /// Reads, hashes and writes files: call it off the main thread;
    /// `progress(done, total)` after each file.
    ///
    /// `betweenWriteAndRename` is a test seam, as in `FileReplace.apply`: it
    /// runs for each file after the restore's temp file is written and just
    /// before the last look at the destination and the rename.
    public func undo(_ id: UUID, progress: (Int, Int) -> Void = { _, _ in },
                     betweenWriteAndRename: ((URL) -> Void)? = nil) -> UndoReport {
        var report = UndoReport()
        guard var m = manifest(id), !m.undone else { return report }
        let dir = root.appendingPathComponent(id.uuidString)
        let todo = m.entries.indices.filter { !m.entries[$0].restored }
        for (n, k) in todo.enumerated() {
            defer { progress(n + 1, todo.count) }
            let e = m.entries[k]
            let url = URL(fileURLWithPath: e.path)
            func skip(_ r: ReplaceSkip) { report.skipped.append(SkippedFile(url: url, relativePath: url.lastPathComponent, reason: r)) }
            // Never written as far as the manifest knows, and not ours now: nothing to say.
            let quiet = e.dropped == true && !e.written
            // Skipped by the replace (changed before the rename, the write failed):
            // the file was never ours, whatever its bytes are now. A later save of
            // exactly the planned output must not be overwritten with the backup.
            if quiet { m.entries[k].restored = true; continue }
            var st = stat()
            guard lstat(e.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  let (current, read) = try? TextCodec.snapshotStamped(of: url) else {
                if !quiet { skip(.changedSinceReplace) }
                m.entries[k].restored = true
                continue
            }
            var checked = read
            checked.digest = FileReplace.sha256(current)
            let sha = FileReplace.sha256(current).sha256Hex
            if sha == e.originalSHA256 { m.entries[k].restored = true; continue }
            guard sha == e.writtenSHA256, e.written || m.marksBackups != true || Self.saysWritten(dir.appendingPathComponent(e.backup)) else {
                if !quiet { skip(.changedSinceReplace) }
                m.entries[k].restored = true
                continue
            }
            if access(e.path, W_OK) != 0 { skip(.readOnly); report.remaining = true; continue }
            // The copy of the original: if it can't be read (moved, permissions,
            // a disk error) or isn't what was backed up, the file stays as the
            // replace left it, and so does the operation, for another try.
            let original: Data
            switch Self.readBackup(dir.appendingPathComponent(e.backup), sha256: e.originalSHA256) {
            case .success(let d): original = d
            case .failure(let why):
                report.skipped.append(SkippedFile(url: url, relativePath: url.lastPathComponent, reason: .backupUnreadable, detail: why.text))
                report.remaining = true
                continue
            }
            do {
                // The hash above was taken before the temp file was written: look
                // again right before the rename, so a save made in between is
                // reported and left alone, not overwritten (fail closed).
                // `expecting`: through the open folder too, as the path can
                // lead to a copy once the folder was moved.
                try FileReplace.atomicWrite(original, to: url, mode: st.st_mode & 0o7777,
                                            root: m.root.map { URL(fileURLWithPath: $0, isDirectory: true) }, expecting: checked) {
                    betweenWriteAndRename?(url)
                    var now = stat()
                    guard lstat(e.path, &now) == 0, now.st_mode & S_IFMT == S_IFREG, now.st_nlink == 1,
                          let bytes = try? Data(contentsOf: url),
                          FileReplace.sha256(bytes).sha256Hex == e.writtenSHA256 else { throw TreeWrite.ChangedBeforeRename() }
                }
                m.entries[k].restored = true
                report.restored.append(url)
            } catch is TreeWrite.ChangedBeforeRename {
                // Decided, like the check above: not ours any more. (Back to the
                // original by itself: nothing to say.)
                if let now = try? Data(contentsOf: url), FileReplace.sha256(now).sha256Hex == e.originalSHA256 {
                    m.entries[k].restored = true
                } else {
                    skip(.changedSinceReplace)
                    m.entries[k].restored = true
                }
            } catch {
                // Made read-only after the check above: the same report as there.
                skip(error is TreeWrite.ReadOnly ? .readOnly : .unwritable)
                report.remaining = true
            }
        }
        m.undone = !report.remaining
        let op = Operation(dir: dir, manifest: m)
        try? op.save()
        return report
    }

    /// Whether the backup is marked as a written file's (or is gone: reading it then says so).
    private static func saysWritten(_ backup: URL) -> Bool {
        var st = stat()
        guard lstat(backup.path, &st) == 0 else { return true }
        return st.st_mode & 0o777 == writtenBackupMode
    }

    struct BackupError: Error { var text: String }

    /// The backup copy at `url`, if it reads and matches `sha256`; or why not.
    static func readBackup(_ url: URL, sha256: String) -> Result<Data, BackupError> {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            let ns = error as NSError
            let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? Int32($0.code) : nil }
            switch posix ?? (ns.code == NSFileReadNoSuchFileError ? ENOENT : ns.code == NSFileReadNoPermissionError ? EACCES : 0) {
            case ENOENT: return .failure(BackupError(text: String(localized: "missing")))
            case EACCES, EPERM: return .failure(BackupError(text: String(localized: "permission denied")))
            case 0: return .failure(BackupError(text: ns.localizedDescription))
            case let code: return .failure(BackupError(text: String(cString: strerror(code)).lowercased()))
            }
        }
        guard FileReplace.sha256(data).sha256Hex == sha256 else {
            return .failure(BackupError(text: String(localized: "doesn’t match the original")))
        }
        return .success(data)
    }

    /// At launch (the app runs it off the main thread, after the first
    /// frame): drops the copies past 7 days or past the newest 5, so they
    /// go even when no replace follows.
    public func pruneAtLaunch(now: Date = Date()) {
        prune(now: now)
    }

    /// Keeps the newest `keep` operations younger than `maxAge` (and
    /// always `keeping`, the operation being made).
    public func prune(keep: Int = 5, maxAge: TimeInterval = 7 * 24 * 3600, now: Date = Date(), keeping: UUID? = nil) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        var ops: [(URL, Date)] = []
        for d in dirs {
            guard let id = UUID(uuidString: d.lastPathComponent) else { continue }
            let date = manifest(id)?.date ?? ((try? fm.attributesOfItem(atPath: d.path)[.modificationDate]) as? Date) ?? .distantPast
            ops.append((d, date))
        }
        ops.sort { $0.1 > $1.1 }
        for (k, (d, date)) in ops.enumerated() where k >= keep || now.timeIntervalSince(date) > maxAge {
            if let keeping, d.lastPathComponent == keeping.uuidString { continue }
            try? fm.removeItem(at: d)
        }
    }
}

extension Data {
    var sha256Hex: String { map { String(format: "%02x", $0) }.joined() }
}

// MARK: - Summary lines

/// The count lines of Replace in Files, one place for the panel's preview
/// summary and the finished-replace message, so the singular and the plural
/// are chosen the same way in both.
public enum ReplaceSummary {
    /// "N replacements in M files." for the preview.
    public static func preview(replacements n: Int, files: Int) -> String {
        switch (n == 1, files == 1) {
        case (true, true): return String(localized: "1 replacement in 1 file.")
        case (true, false): return String(localized: "1 replacement in \(files) files.")
        case (false, true): return String(localized: "\(n) replacements in 1 file.")
        case (false, false): return String(localized: "\(n) replacements in \(files) files.")
        }
    }

    /// "Replaced N matches in M files." once the replace has run.
    public static func done(matches n: Int, files: Int) -> String {
        switch (n == 1, files == 1) {
        case (true, true): return String(localized: "Replaced 1 match in 1 file.")
        case (true, false): return String(localized: "Replaced 1 match in \(files) files.")
        case (false, true): return String(localized: "Replaced \(n) matches in 1 file.")
        case (false, false): return String(localized: "Replaced \(n) matches in \(files) files.")
        }
    }
}
