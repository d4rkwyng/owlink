import CoreMedia
import Foundation
import ImageIO

/// One line of the details beside a file in a viewer: "Codec", "AAC".
public struct FileDetailRow: Equatable, Sendable {
    public var label: String
    public var value: String

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

extension [FileDetailRow] {
    /// Leaves out what isn't known.
    mutating func add(_ label: String, _ value: String?) {
        if let value, !value.isEmpty { append(FileDetailRow(label, value)) }
    }
}

/// What a movie holds, from the player's own tracks.
public struct VideoDetails: Equatable, Sendable {
    public var width = 0
    public var height = 0
    public var codec: String?
    public var frameRate: Double?
    public var bitRate: Int?
    public var audioCodec: String?
    public var sampleRate: Double?
    public var channels: Int?

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// The first picture track.
    public mutating func setPicture(_ format: CMFormatDescription?, frameRate: Double, bitRate: Double) {
        codec = format.map { Self.codecName(CMFormatDescriptionGetMediaSubType($0)) }
        if frameRate.isFinite, frameRate > 0 { self.frameRate = frameRate }
        if bitRate.isFinite, bitRate > 0, bitRate < 1e12 { self.bitRate = Int(bitRate) }
    }

    /// The first sound track.
    public mutating func setSound(_ format: CMFormatDescription?) {
        guard let format else { return }
        audioCodec = AudioDetails.codecName(CMFormatDescriptionGetMediaSubType(format))
        guard let sound = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return }
        if sound.mSampleRate > 0 { sampleRate = sound.mSampleRate }
        if sound.mChannelsPerFrame > 0 { channels = Int(sound.mChannelsPerFrame) }
    }

    public func rows(format: MediaFormat?, seconds: Double?, fileBytes: Int64?) -> [FileDetailRow] {
        var rows: [FileDetailRow] = []
        rows.add(String(localized: "Format"), format?.displayName)
        if width > 0, height > 0 { rows.add(String(localized: "Dimensions"), "\(width) × \(height)") }
        rows.add(String(localized: "Video codec"), codec)
        rows.add(String(localized: "Frame rate"), frameRate.map(Self.frameRateText))
        rows.add(String(localized: "Video bit rate"), bitRate.flatMap(AudioDetails.bitRateText))
        rows.add(String(localized: "Audio codec"), audioCodec)
        rows.add(String(localized: "Sample rate"), sampleRate.flatMap(AudioDetails.sampleRateText))
        rows.add(String(localized: "Channels"), channels.flatMap(AudioDetails.channelsText))
        rows.add(String(localized: "Length"), seconds.flatMap(MediaInfoText.duration))
        rows.add(String(localized: "File size"), fileBytes.map(ImageInfoText.fileSize))
        return rows
    }

    /// 29.97002 → "29.97 fps".
    static func frameRateText(_ fps: Double) -> String {
        fps.formatted(.number.precision(.fractionLength(0...2))) + " fps"
    }

    static func codecName(_ id: FourCharCode) -> String {
        switch id {
        case kCMVideoCodecType_H264, 0x6176_6333: return "H.264" // avc1, avc3
        case kCMVideoCodecType_HEVC, 0x6865_7631: return "HEVC (H.265)" // hvc1, hev1
        case kCMVideoCodecType_HEVCWithAlpha: return "HEVC (H.265) with alpha"
        case kCMVideoCodecType_DolbyVisionHEVC: return "Dolby Vision (HEVC)"
        case kCMVideoCodecType_AV1: return "AV1"
        case kCMVideoCodecType_VP9: return "VP9"
        case kCMVideoCodecType_MPEG4Video: return "MPEG-4 Video"
        case kCMVideoCodecType_MPEG2Video: return "MPEG-2"
        case kCMVideoCodecType_MPEG1Video: return "MPEG-1"
        case kCMVideoCodecType_H263: return "H.263"
        case kCMVideoCodecType_JPEG: return "Motion JPEG"
        case kCMVideoCodecType_AppleProRes4444XQ: return "Apple ProRes 4444 XQ"
        case kCMVideoCodecType_AppleProRes4444: return "Apple ProRes 4444"
        case kCMVideoCodecType_AppleProRes422HQ: return "Apple ProRes 422 HQ"
        case kCMVideoCodecType_AppleProRes422: return "Apple ProRes 422"
        case kCMVideoCodecType_AppleProRes422LT: return "Apple ProRes 422 LT"
        case kCMVideoCodecType_AppleProRes422Proxy: return "Apple ProRes 422 Proxy"
        default: return AudioDetails.codecName(id)
        }
    }
}

/// What an image says about itself: its size and, for a photo, the camera's
/// settings. Never its place, which is a surprise to see on a shared screen.
public enum ImageDetails {
    public static func rows(width: Int, height: Int, format: String, colorSpace: String?, frames: Int, fileBytes: Int64?,
                            properties: [CFString: Any]) -> [FileDetailRow] {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func number(_ d: [CFString: Any], _ key: CFString) -> Double? {
            (d[key] as? NSNumber)?.doubleValue.nonZero
        }
        func text(_ d: [CFString: Any], _ key: CFString) -> String? {
            (d[key] as? String).map { String($0.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces).prefix(100)) }
        }
        var rows: [FileDetailRow] = []
        rows.add(String(localized: "Format"), format)
        if width > 0, height > 0 { rows.add(String(localized: "Dimensions"), "\(width) × \(height)") }
        rows.add(String(localized: "Color space"), colorSpace)
        rows.add(String(localized: "Bit depth"), number(properties, kCGImagePropertyDepth).map { String(localized: "\(Int($0))-bit") })
        rows.add(String(localized: "Resolution"), number(properties, kCGImagePropertyDPIWidth).map { "\(Int($0.rounded())) dpi" })
        if frames > 1 { rows.add(String(localized: "Frames"), frames.formatted()) }
        rows.add(String(localized: "File size"), fileBytes.map(ImageInfoText.fileSize))
        rows.add(String(localized: "Taken"), text(exif, kCGImagePropertyExifDateTimeOriginal).flatMap(dateText))
        rows.add(String(localized: "Camera"), camera(make: text(tiff, kCGImagePropertyTIFFMake), model: text(tiff, kCGImagePropertyTIFFModel)))
        rows.add(String(localized: "Lens"), text(exif, kCGImagePropertyExifLensModel))
        rows.add(String(localized: "Exposure"), number(exif, kCGImagePropertyExifExposureTime).map(exposureText))
        rows.add(String(localized: "Aperture"), number(exif, kCGImagePropertyExifFNumber).map { "ƒ/" + $0.formatted(.number.precision(.fractionLength(0...1))) })
        rows.add(String(localized: "ISO"), (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first.map { "\($0.intValue)" })
        rows.add(String(localized: "Focal length"), number(exif, kCGImagePropertyExifFocalLength).map { $0.formatted(.number.precision(.fractionLength(0...1))) + " mm" })
        return rows
    }

    /// The header only: nothing is decoded. Nil when ImageIO can't read it.
    public static func read(_ url: URL) -> [FileDetailRow]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        var w = p[kCGImagePropertyPixelWidth] as? Int ?? 0, h = p[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let o = p[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) { swap(&w, &h) }
        let handle = try? FileHandle(forReadingFrom: url)
        let prefix = Array((try? handle?.read(upToCount: 32)) ?? Data())
        try? handle?.close()
        let space = ImageInfoText.colorSpaceName(profile: p[kCGImagePropertyProfileName] as? String, model: p[kCGImagePropertyColorModel] as? String)
        return rows(width: w, height: h, format: (ImageFormat.detect(prefix) ?? ImageFormat.forExtension(url.lastPathComponent))?.displayName ?? "",
                    colorSpace: space, frames: CGImageSourceGetCount(source),
                    fileBytes: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init), properties: p)
    }

    /// "Canon" and "Canon EOS R5" → "Canon EOS R5"; "Apple" and "iPhone 17" → "Apple iPhone 17".
    static func camera(make: String?, model: String?) -> String? {
        guard let model, !model.isEmpty else { return make }
        guard let make, !make.isEmpty, !model.lowercased().hasPrefix(make.lowercased()) else { return model }
        return make + " " + model
    }

    static func exposureText(_ seconds: Double) -> String {
        if seconds < 0.3, (1 / seconds).isFinite, 1 / seconds < 1e6 { return "1/\(Int((1 / seconds).rounded())) s" }
        return seconds.formatted(.number.precision(.fractionLength(0...1))) + " s"
    }

    /// EXIF's "2026:06:01 14:05:09", as the camera's clock had it.
    static func dateText(_ exif: String) -> String? {
        let read = DateFormatter()
        read.locale = Locale(identifier: "en_US_POSIX")
        read.timeZone = TimeZone(identifier: "UTC")
        read.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = read.date(from: exif) else { return nil }
        let write = DateFormatter()
        write.timeZone = read.timeZone
        write.dateStyle = .medium
        write.timeStyle = .short
        return write.string(from: date)
    }
}

private extension Double {
    var nonZero: Double? { isFinite && self > 0 ? self : nil }
}

extension ModelText {
    public static func rows(_ m: ModelMesh, format: ModelFormat, fileBytes: Int64?) -> [FileDetailRow] {
        var rows: [FileDetailRow] = []
        rows.add(String(localized: "Format"), format.detailName)
        rows.add(String(localized: "Size"), size(m))
        rows.add(String(localized: "Triangles"), m.triangleCount.formatted())
        if m.missingTriangles > 0 { rows.add(String(localized: "Not read"), triangles(m.missingTriangles)) }
        rows.add(String(localized: "File size"), fileBytes.map(ImageInfoText.fileSize))
        return rows
    }
}

extension ModelFormat {
    var detailName: String {
        switch self {
        case .stlText: String(localized: "STL (text)")
        case .threeMF: "3MF"
        default: String(localized: "STL (binary)")
        }
    }
}
