import Foundation

/// Reading a file into a tab (open, reopen, Reload, an encoding reopen,
/// Follow File's catch-up): its bytes into memory of their own, decoded,
/// and the stamp of the file those bytes came from.
public enum DocumentRead {
    public enum LoadError: Error, LocalizedError {
        case unreadable(URL, Error)
        case notText(URL)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let u, let e): return String(localized: "Couldn’t open “\(u.lastPathComponent)”: \(e.localizedDescription)")
            case .notText(let u): return String(localized: "“\(u.lastPathComponent)” isn’t text in a supported encoding.")
            }
        }
    }

    /// Reads and decodes a file; returns the LF-normalised text and the
    /// file's stamp. The stamp comes from the descriptor the bytes are
    /// read from (`fstat` just before the read, TextCodec.snapshotStamped):
    /// taken from the path, a link pointed elsewhere or a file replaced in
    /// between gave the stamp of one file with the bytes of another, and
    /// ⌘S then trusted it. A file changed after the stamp, while it is
    /// read, still shows as a change at the next check.
    /// The bytes are always read into memory of their own (not mapped),
    /// so the file changing meanwhile changes nothing already read.
    /// `shareBytes`: a large ASCII file's text reads them in place
    /// (TextCodec.decode), for opening into a tab. `hooks`: tests only.
    /// `encoding`: the tab's (nil: detected); read as its base
    /// (TextEncoding.base), so whether there is a UTF-8 BOM is up to the
    /// bytes read now, never to the version the tab read before: open,
    /// Reload, Revert to Saved, an encoding reopen, a restored or reopened
    /// tab all read whichever version is on disk now.
    public static func read(_ url: URL, encoding: TextEncoding? = nil, shareBytes: Bool = false,
                            hooks: TextCodec.ReadHooks? = nil, forOpen: Bool = false,
                            progress: LoadProgress? = nil) throws -> (DecodedText, DiskStamp?) {
        if let kind = SpecialFile.kind(atPath: url.path) {
            throw LoadError.unreadable(url, NSError(domain: "Cedric", code: 2, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "It is \(kind), not a regular file.")]))
        }
        let read: (text: DecodedText?, stamp: DiskStamp)
        do {
            read = try TextCodec.readTextStamped(at: url, as: encoding?.base, shareBytes: shareBytes, hooks: hooks,
                                                 forOpen: forOpen && encoding == nil, hashing: true, progress: progress)
        } catch {
            // A cancel isn't a failure: nothing to say about it.
            if LoadProgress.isCancel(error) { throw error }
            throw LoadError.unreadable(url, error)
        }
        // A binary property list opens as its XML text (any encoding asked
        // for: its bytes aren't text in one), and is saved back as binary.
        // Decided from the file's own first bytes (`bplist00`), never from
        // the decoded text, whatever encoding was asked for: UTF-16 hides
        // the magic. Only the cases that can hide or not show it check the
        // file: binary-looking, undecodable, UTF-16, or text that still
        // starts with the magic (ASCII-compatible decodes keep it visible).
        let maybe = read.text.map { $0.looksBinary || $0.encoding.isUTF16 || $0.text.hasPrefix("bplist00") } ?? true
        if maybe, let plist = PlistFile.load(url) {
            return (DecodedText(text: plist.text, encoding: .utf8, lineEnding: .lf, mixedLineEndings: false,
                                binaryPlist: plist.data), plist.stamp)
        }
        guard var decoded = read.text else { throw LoadError.notText(url) }
        if maybe, !decoded.looksBinary, PlistFile.hasMagic(url) { decoded.looksBinary = true }
        return (decoded, read.stamp)
    }

    /// An encoding's family: what a rewrite can change without the
    /// user's text meaning something else. An 8-bit guess is one family
    /// (Latin-1 against Windows-1252 is a different guess, not a rewrite).
    enum EncodingFamily { case utf8, utf16, eightBit }

    static func family(of encoding: TextEncoding) -> EncodingFamily {
        switch encoding.base {
        case .utf8: return .utf8
        case .utf16LE, .utf16BE: return .utf16
        default: return .eightBit
        }
    }

    /// A tab's file read again for a reload, a revert or a clean restore.
    /// `formatChanged`: the bytes now on disk are another kind of file than
    /// the tab shows (another encoding family, or `looksBinary` flipped),
    /// which an automatic reload leaves to the user (the disk-changed bar).
    public struct Reread: Sendable {
        public var decoded: DecodedText
        public var stamp: DiskStamp?
        public var formatChanged: Bool
        public init(decoded: DecodedText, stamp: DiskStamp?, formatChanged: Bool) {
            self.decoded = decoded
            self.stamp = stamp
            self.formatChanged = formatChanged
        }
    }

    /// Reads `url` again for a tab that shows it as `encoding`.
    /// `chosen`: the user picked that encoding for the tab (Reopen with
    /// Encoding, Keep, a conversion): read as that, if it can be. Otherwise the
    /// encoding is detected again, as for a fresh open, because the file
    /// may have been rewritten by another program in another encoding
    /// (decoding new bytes in the old one gave mojibake shown as a clean
    /// tab, and the next save wrote it). A guess among the 8-bit
    /// encodings stays the tab's own while the file is still 8-bit.
    /// `wasBinary`: the tab shows a file that looked binary.
    /// `tries`: how often a file written between two reads is read again. `betweenReads`: tests only.
    public static func reread(_ url: URL, encoding: TextEncoding?, chosen: Bool, wasBinary: Bool = false,
                              shareBytes: Bool = false, tries: Int = 3,
                              betweenReads: (() -> Void)? = nil) throws -> Reread {
        guard let encoding else {
            let (d, stamp) = try read(url, encoding: nil, shareBytes: shareBytes)
            return Reread(decoded: d, stamp: stamp, formatChanged: false)
        }
        // The file is detected again either way: a picked encoding decides
        // how the text is read, not whether the file is still the kind of
        // file the tab shows.
        let (detected, stamp) = try read(url, encoding: nil, shareBytes: shareBytes)
        /// Looks at the file anew; one that is still being written is left to the person (the disk-changed bar).
        func again() throws -> Reread {
            guard tries > 1 else { return Reread(decoded: detected, stamp: stamp, formatChanged: true) }
            return try reread(url, encoding: encoding, chosen: chosen, wasBinary: wasBinary, shareBytes: shareBytes,
                              tries: tries - 1, betweenReads: betweenReads)
        }
        /// The file in the tab's own encoding, if it is still the one looked at above. Written meanwhile, nothing is
        /// known about the bytes it holds now (astra-735: they were shown in the old encoding). If the encoding can't
        /// decode the bytes (Windows-1252 has no 0x81, say), the file as a fresh open shows it: an error here made a
        /// restored window drop the tab.
        func asTab(formatChanged: Bool) throws -> Reread {
            betweenReads?()
            do {
                let (d, s) = try read(url, encoding: encoding, shareBytes: shareBytes)
                return s == stamp ? Reread(decoded: d, stamp: stamp, formatChanged: formatChanged) : try again()
            } catch LoadError.notText {
                return DiskStamp.of(url) == stamp ? Reread(decoded: detected, stamp: stamp, formatChanged: true) : try again()
            }
        }
        let sameFamily = family(of: detected.encoding) == family(of: encoding)
        let kindChanged = detected.looksBinary != wasBinary
        if chosen {
            if kindChanged || !pickStands(encoding, over: detected.encoding) { return Reread(decoded: detected, stamp: stamp, formatChanged: true) }
            return try asTab(formatChanged: false)
        }
        let changed = !sameFamily || kindChanged
        // Still 8-bit: keep the tab's guess (the file's own text may
        // have changed what a guess would pick).
        if sameFamily, family(of: encoding) == .eightBit { return try asTab(formatChanged: kindChanged) }
        return Reread(decoded: detected, stamp: stamp, formatChanged: changed)
    }

    /// Whether a file found to be `detected` can still be read in the encoding the user picked for it.
    static func pickStands(_ picked: TextEncoding, over detected: TextEncoding) -> Bool {
        let sameFamily = family(of: detected) == family(of: picked)
        // A picked 8-bit encoding over bytes that are also valid UTF-8
        // is the user's own choice (Reopen with Encoding), not a rewrite.
        let pickedOverUTF8 = family(of: picked) == .eightBit && family(of: detected) == .utf8
        // A picked UTF-16 byte order over a file whose BOM now names the
        // other one: read as the pick, every unit is swapped (astra-742).
        // A BOM-less guess is no evidence against the pick.
        let otherByteOrder = sameFamily && family(of: picked) == .utf16 && !detected.bom.isEmpty && detected.base != picked.base
        return !otherByteOrder && (sameFamily || pickedOverUTF8)
    }

    /// `data`, a file's new bytes found to be `detected`, in the encoding the user picked for the file before; nil when
    /// the pick no longer fits it. For a document that is given its bytes (iOS), by the rule `reread` has.
    public static func inPicked(_ picked: TextEncoding, _ data: Data, detected: DecodedText) -> DecodedText? {
        guard !detected.looksBinary, pickStands(picked, over: detected.encoding) else { return nil }
        return TextCodec.decode(data, as: picked.base)
    }

    /// Whether a restored tab keeps "the user picked this encoding".
    /// Compared by base: a file that gained or lost a UTF-8 BOM is read as
    /// it is now (`read`), and is still the encoding the user picked.
    public static func keepsPick(stored: TextEncoding, now: TextEncoding) -> Bool {
        stored.base == now.base
    }
}

/// The Changed on disk bar's text. A clean tab has no unsaved edits to
/// promise: its file became another kind (another encoding family, or
/// binary where it was text, or the reverse) and Reload takes it.
public enum DiskChangeNotice {
    public static func text(name: String, dirty: Bool, formatChanged: Bool) -> String {
        if !dirty, formatChanged {
            return String(localized: "“\(name)” changed on disk and is now a different kind of file.")
        }
        // The unsaved-edits sentence only where there are unsaved edits (a
        // clean tab whose file could not be read again has none).
        if !dirty { return String(localized: "“\(name)” changed on disk.") }
        return String(localized: "“\(name)” changed on disk. Your unsaved edits are still here.")
    }
}
