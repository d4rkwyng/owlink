import Foundation

/// An audio or video format Apple's player opens, told by its signature
/// (the first bytes), for the read-only player tabs. Containers it can't
/// open (Matroska, WebM, Ogg, AVI) aren't here: they open as before.
public enum MediaFormat: String, CaseIterable, Sendable {
    case mp3, m4a, aac, wav, aiff, caf, flac, mp4, m4v, quickTime, threeGPP, mpeg

    /// The name the status bar shows.
    public var displayName: String {
        switch self {
        case .mp3: "MP3"
        case .m4a: "M4A"
        case .aac: "AAC"
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .caf: "CAF"
        case .flac: "FLAC"
        case .mp4: "MP4"
        case .m4v: "M4V"
        case .quickTime: "QuickTime"
        case .threeGPP: "3GPP"
        case .mpeg: "MPEG"
        }
    }

    /// For the player, which otherwise goes by the file's extension.
    public var mimeType: String {
        switch self {
        case .mp3: "audio/mpeg"
        case .m4a: "audio/mp4"
        case .aac: "audio/aac"
        case .wav: "audio/wav"
        case .aiff: "audio/aiff"
        case .caf: "audio/x-caf"
        case .flac: "audio/flac"
        case .mp4: "video/mp4"
        case .m4v: "video/x-m4v"
        case .quickTime: "video/quicktime"
        case .threeGPP: "video/3gpp"
        case .mpeg: "video/mpeg"
        }
    }

    /// `.ts` is TypeScript and `.m3u8` is a text playlist: neither is here.
    static let extensions: [String: MediaFormat] = [
        "mp3": .mp3, "m4a": .m4a, "m4b": .m4a, "m4r": .m4a, "aac": .aac, "wav": .wav, "wave": .wav, "bwf": .wav,
        "aif": .aiff, "aiff": .aiff, "aifc": .aiff, "caf": .caf, "flac": .flac,
        "mp4": .mp4, "m4v": .m4v, "mov": .quickTime, "qt": .quickTime, "3gp": .threeGPP, "3g2": .threeGPP,
        "mpg": .mpeg, "mpeg": .mpeg,
    ]

    /// By extension alone (an MP3 with no tag, an old movie).
    public static func forExtension(_ fileName: String) -> MediaFormat? {
        extensions[(fileName as NSString).pathExtension.lowercased()]
    }

    /// The format from a file's first bytes, or nil when they aren't a
    /// media signature. The size and version bytes beside each signature
    /// are checked too, so prose such as "ID3 tags" stays text.
    public static func detect<D: Collection>(_ prefix: D) -> MediaFormat? where D.Element == UInt8 {
        let b = Array(prefix.prefix(12))
        func ascii(_ s: String, at o: Int = 0) -> Bool {
            let m = Array(s.utf8)
            return b.count >= o + m.count && Array(b[o..<(o + m.count)]) == m
        }
        // ID3v2: a version from 2 to 4, then a size of 7-bit bytes.
        if ascii("ID3"), b.count >= 10, (2...4).contains(b[3]), b[6..<10].allSatisfy({ $0 < 0x80 }) { return .mp3 }
        if ascii("RIFF"), ascii("WAVE", at: 8) { return isText(prefix.prefix(32)) ? nil : .wav }
        if ascii("FORM"), ascii("AIFF", at: 8) || ascii("AIFC", at: 8) { return isText(prefix.prefix(32)) ? nil : .aiff }
        if ascii("caff"), b.count >= 6, b[4] == 0, b[5] == 1 { return .caf }
        // The first block is always STREAMINFO, 34 bytes long.
        if ascii("fLaC"), b.count >= 8, b[4] & 0x7F == 0, b[5] == 0, b[6] == 0, b[7] == 34 { return .flac }
        // ISO base media: size, "ftyp", then the major brand. Only movie and
        // sound brands: photos (HEIF, Canon raw) use the same box.
        if ascii("ftyp", at: 4), b.count >= 12, b[0] == 0, let brand = String(bytes: b[8..<12], encoding: .ascii) {
            switch brand {
            case "qt  ": return .quickTime
            case "M4A ", "M4B ", "M4P ": return .m4a
            case "M4V ", "M4VH", "M4VP": return .m4v
            case "mp41", "mp42", "mp71", "avc1", "dash", "MSNV", "XAVC", "f4v ", "F4V ", "NDSC", "NDSH", "NDSM", "NDSP", "NDSS": return .mp4
            default:
                if brand.hasPrefix("iso") { return .mp4 }
                return brand.hasPrefix("3gp") || brand.hasPrefix("3g2") ? .threeGPP : nil
            }
        }
        return nil
    }

    /// Whether a file is for the player: its signature, or its name when
    /// the first bytes aren't text. (A text file named `.mp3` stays
    /// editable; an empty file is text.)
    public static func isMedia<D: Collection>(prefix: D, fileName: String) -> Bool where D.Element == UInt8 {
        detect(prefix) != nil || (forExtension(fileName) != nil && !isText(prefix))
    }

    /// Typed text: a UTF-16 mark, or no control bytes but tabs and line breaks.
    private static func isText<D: Collection>(_ bytes: D) -> Bool where D.Element == UInt8 {
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) { return true }
        return bytes.allSatisfy { ($0 >= 0x20 && $0 != 0x7F) || [0x09, 0x0A, 0x0C, 0x0D].contains($0) }
    }
}

/// A player tab: where playback was, so it comes back there (paused).
public struct MediaTabState: Codable, Equatable, Sendable {
    /// Seconds from the start; nil at the start.
    public var time: Double?

    public init(time: Double? = nil) {
        self.time = time.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    private enum CodingKeys: String, CodingKey { case time }

    public init(from decoder: Decoder) throws {
        self.init(time: try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Double.self, forKey: .time))
    }
}

public enum MediaInfoText {
    /// `65` → "1:05", `3725` → "1:02:05"; nil when it isn't known (a live or damaged file).
    public static func duration(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return nil }
        let s = Int(seconds.rounded(.down))
        let tail = String(format: "%02d", s % 60)
        return s >= 3600 ? "\(s / 3600):" + String(format: "%02d", s / 60 % 60) + ":" + tail : "\(s / 60):" + tail
    }
}
