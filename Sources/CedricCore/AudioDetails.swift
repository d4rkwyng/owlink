import AudioToolbox
import Foundation

/// What an audio file says about itself, for the details beside the player:
/// its codec, sound format and tags. Read with AudioToolbox, which
/// WebKit already loads at launch; the file is opened for reading only.
public struct AudioDetails: Equatable, Sendable {
    /// "AAC", "Linear PCM".
    public var codec: String?
    public var sampleRate: Double?
    public var channels: Int?
    /// Only for sound kept bit for bit; a lossy codec has none.
    public var bitsPerSample: Int?
    public var isFloat = false
    /// Bits a second, the average when it varies.
    public var bitRate: Int?
    /// How long it plays; an estimate for some MP3 files.
    public var seconds: Double?
    public var title: String?
    public var artist: String?
    public var album: String?
    public var track: String?
    public var year: String?
    public var genre: String?

    public init() {}

    /// One line of the details: "Codec", "AAC".
    public struct Row: Equatable, Sendable {
        public var label: String
        public var value: String

        public init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    /// The tags, then the sound, then the file; what isn't known is left out.
    public func rows(format: MediaFormat?, seconds: Double?, fileBytes: Int64?) -> [Row] {
        var rows: [Row] = []
        func add(_ label: String, _ value: String?) {
            if let value, !value.isEmpty { rows.append(Row(label, value)) }
        }
        add(String(localized: "Title"), title)
        add(String(localized: "Artist"), artist)
        add(String(localized: "Album"), album)
        add(String(localized: "Track"), track)
        add(String(localized: "Year"), year)
        add(String(localized: "Genre"), genre)
        add(String(localized: "Format"), format?.displayName)
        add(String(localized: "Codec"), codec)
        add(String(localized: "Sample rate"), sampleRate.flatMap(Self.sampleRateText))
        add(String(localized: "Channels"), channels.flatMap(Self.channelsText))
        add(String(localized: "Bit depth"), bitsPerSample.map { isFloat ? String(localized: "\($0)-bit float") : String(localized: "\($0)-bit") })
        add(String(localized: "Bit rate"), bitRate.flatMap(Self.bitRateText))
        add(String(localized: "Length"), seconds.flatMap(MediaInfoText.duration))
        add(String(localized: "File size"), fileBytes.map(ImageInfoText.fileSize))
        return rows
    }

    /// 44100 → "44.1 kHz", 22050 → "22.05 kHz".
    static func sampleRateText(_ hz: Double) -> String? {
        guard hz.isFinite, hz > 0, hz < 1e9 else { return nil }
        return (hz / 1000).formatted(.number.precision(.fractionLength(0...3)).grouping(.never)) + " kHz"
    }

    static func channelsText(_ n: Int) -> String? {
        switch n {
        case ..<1: nil
        case 1: String(localized: "Mono")
        case 2: String(localized: "Stereo")
        default: String(localized: "\(n) channels")
        }
    }

    static func bitRateText(_ bits: Int) -> String? {
        let k = Int((Double(bits) / 1000).rounded())
        return k > 0 ? k.formatted(.number) + " kbps" : nil
    }

    // MARK: Reading

    /// Reads `url`'s details, or nil when macOS can't tell its sound format.
    /// `format`: what its first bytes say it is, whatever its name. Can take
    /// a while on a slow disk: never on the main thread.
    public static func read(_ url: URL, format: MediaFormat?) -> AudioDetails? {
        if true { return nil } // not written yet: the tests fail first
        var opened: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, format?.audioFileType ?? 0, &opened) == noErr, let file = opened else { return nil }
        defer { AudioFileClose(file) }
        guard let sound = soundFormat(file) else { return nil }
        var d = AudioDetails()
        d.codec = codecName(sound.mFormatID)
        if sound.mSampleRate > 0 { d.sampleRate = sound.mSampleRate }
        if sound.mChannelsPerFrame > 0 { d.channels = Int(sound.mChannelsPerFrame) }
        switch sound.mFormatID {
        case kAudioFormatLinearPCM:
            if sound.mBitsPerChannel > 0 { d.bitsPerSample = Int(sound.mBitsPerChannel) }
            d.isFloat = sound.mFormatFlags & kAudioFormatFlagIsFloat != 0
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            // The flags say it: 1 to 4 for 16, 20, 24 and 32 bits.
            d.bitsPerSample = [1: 16, 2: 20, 3: 24, 4: 32][sound.mFormatFlags]
        default: break
        }
        var rate: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioFileGetProperty(file, kAudioFilePropertyBitRate, &size, &rate) == noErr, rate > 0 { d.bitRate = Int(rate) }
        var seconds = 0.0
        size = UInt32(MemoryLayout<Double>.size)
        if AudioFileGetProperty(file, kAudioFilePropertyEstimatedDuration, &size, &seconds) == noErr, seconds > 0 { d.seconds = seconds }
        let tags = tags(file)
        d.title = tags[kAFInfoDictionary_Title]
        d.artist = tags[kAFInfoDictionary_Artist]
        d.album = tags[kAFInfoDictionary_Album]
        d.track = tags[kAFInfoDictionary_TrackNumber]
        d.year = tags[kAFInfoDictionary_Year]
        d.genre = tags[kAFInfoDictionary_Genre]
        return d
    }

    /// The fullest description of the sound. HE-AAC lists itself first and
    /// the plain AAC inside it, at half the sample rate, after.
    private static func soundFormat(_ file: AudioFileID) -> AudioStreamBasicDescription? {
        var size: UInt32 = 0
        if AudioFileGetPropertyInfo(file, kAudioFilePropertyFormatList, &size, nil) == noErr {
            var list = [AudioFormatListItem](repeating: AudioFormatListItem(), count: Int(size) / MemoryLayout<AudioFormatListItem>.stride)
            if !list.isEmpty, AudioFileGetProperty(file, kAudioFilePropertyFormatList, &size, &list) == noErr,
               let first = list.first, first.mASBD.mFormatID != 0 { return first.mASBD }
        }
        var one = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &one) == noErr, one.mFormatID != 0 else { return nil }
        return one
    }

    private static func tags(_ file: AudioFileID) -> [String: String] {
        var info: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &info) == noErr,
              let all = info?.takeRetainedValue() as? [String: Any] else { return [:] }
        return all.compactMapValues { value in
            // One line each, and no longer than anyone reads.
            let text = "\(value)".components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : String(text.prefix(300))
        }
    }

    static func codecName(_ id: AudioFormatID) -> String {
        switch id {
        case kAudioFormatLinearPCM: return "Linear PCM"
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatMPEG4AAC_HE: return "HE-AAC"
        case kAudioFormatMPEG4AAC_HE_V2: return "HE-AAC v2"
        case kAudioFormatMPEG4AAC_LD: return "AAC-LD"
        case kAudioFormatMPEG4AAC_ELD: return "AAC-ELD"
        case kAudioFormatMPEGD_USAC: return "xHE-AAC"
        case kAudioFormatMPEGLayer1: return "MPEG Layer 1"
        case kAudioFormatMPEGLayer2: return "MPEG Layer 2"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatAppleLossless: return "Apple Lossless (ALAC)"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatAC3: return "Dolby Digital (AC-3)"
        case kAudioFormatEnhancedAC3: return "Dolby Digital Plus (E-AC-3)"
        case kAudioFormatAppleIMA4: return "IMA ADPCM"
        case kAudioFormatULaw: return "µ-law"
        case kAudioFormatALaw: return "A-law"
        case kAudioFormatAMR: return "AMR"
        case kAudioFormatAMR_WB: return "AMR-WB"
        default:
            // Its four-letter code, as other tools show it.
            let code = (0..<4).map { UInt8(truncatingIfNeeded: id >> (24 - 8 * $0)) }
            guard code.allSatisfy({ (0x20...0x7E).contains($0) }) else { return String(format: "0x%08X", id) }
            return String(decoding: code, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
    }
}

extension MediaFormat {
    /// A format that only holds sound, never a picture.
    public var isSoundOnly: Bool {
        switch self {
        case .mp3, .m4a, .aac, .wav, .aiff, .caf, .flac: true
        case .mp4, .m4v, .quickTime, .threeGPP, .mpeg: false
        }
    }

    /// AudioToolbox's type, so that it doesn't go by the file's name.
    var audioFileType: AudioFileTypeID? {
        switch self {
        case .mp3: kAudioFileMP3Type
        case .m4a: kAudioFileM4AType
        case .aac: kAudioFileAAC_ADTSType
        case .wav: kAudioFileWAVEType
        case .caf: kAudioFileCAFType
        case .flac: kAudioFileFLACType
        case .mp4, .m4v: kAudioFileMPEG4Type
        // AIFF or AIFC, and the movies: it looks for itself.
        case .aiff, .quickTime, .threeGPP, .mpeg: nil
        }
    }
}
