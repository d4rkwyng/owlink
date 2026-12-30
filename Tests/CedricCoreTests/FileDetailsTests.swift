import CoreMedia
import Foundation
import ImageIO
import Testing
@testable import CedricCore

/// The details beside a movie, an image and a 3D model.
@Suite struct FileDetailsTests {
    @Test func aMoviesTracks() throws {
        var picture: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: 1920, height: 1080, extensions: nil, formatDescriptionOut: &picture)
        var asbd = AudioStreamBasicDescription()
        asbd.mFormatID = kAudioFormatMPEG4AAC
        asbd.mSampleRate = 48_000
        asbd.mChannelsPerFrame = 2
        var sound: CMFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &sound)
        var d = VideoDetails(width: 1920, height: 1080)
        d.setPicture(try #require(picture), frameRate: 29.97002, bitRate: 8_000_400)
        d.setSound(try #require(sound))
        #expect(d.rows(format: .quickTime, seconds: 65, fileBytes: 2_400_000) == [
            .init("Format", "QuickTime"), .init("Dimensions", "1920 × 1080"), .init("Video codec", "HEVC (H.265)"), .init("Frame rate", "29.97 fps"),
            .init("Video bit rate", "8,000 kbps"), .init("Audio codec", "AAC"), .init("Sample rate", "48 kHz"), .init("Channels", "Stereo"),
            .init("Length", "1:05"), .init("File size", "2.4 MB"),
        ])
    }

    @Test func aSilentOrOddMovieLeavesThingsOut() {
        var d = VideoDetails(width: 64, height: 48)
        d.setPicture(nil, frameRate: .nan, bitRate: .infinity)
        d.setSound(nil)
        #expect(d.rows(format: nil, seconds: .nan, fileBytes: nil) == [.init("Dimensions", "64 × 48")])
        #expect(VideoDetails.frameRateText(60) == "60 fps")
        #expect(VideoDetails.codecName(0x6176_6331) == "H.264")
    }

    @Test func aPhotosCamera() {
        let p: [CFString: Any] = [
            kCGImagePropertyDepth: 8, kCGImagePropertyDPIWidth: 72.0,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17"] as [CFString: Any],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "back camera 6.8mm", kCGImagePropertyExifExposureTime: 0.004, kCGImagePropertyExifFNumber: 1.78,
                kCGImagePropertyExifISOSpeedRatings: [64], kCGImagePropertyExifFocalLength: 6.8,
            ] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5] as [CFString: Any],
        ]
        let rows = ImageDetails.rows(width: 4032, height: 3024, format: "HEIC", colorSpace: "Display P3", frames: 1, fileBytes: 2_400_000, properties: p)
        #expect(rows == [
            .init("Format", "HEIC"), .init("Dimensions", "4032 × 3024"), .init("Color space", "Display P3"), .init("Bit depth", "8-bit"),
            .init("Resolution", "72 dpi"), .init("File size", "2.4 MB"), .init("Camera", "Apple iPhone 17"), .init("Lens", "back camera 6.8mm"),
            .init("Exposure", "1/250 s"), .init("Aperture", "ƒ/1.8"), .init("ISO", "64"), .init("Focal length", "6.8 mm"),
        ], "and never where it was taken")
    }

    @Test func cameraWords() {
        #expect(ImageDetails.camera(make: "Canon", model: "Canon EOS R5") == "Canon EOS R5")
        #expect(ImageDetails.camera(make: nil, model: nil) == nil && ImageDetails.camera(make: "Leica", model: "") == "Leica")
        #expect(ImageDetails.exposureText(2) == "2 s" && ImageDetails.exposureText(0.5) == "0.5 s" && ImageDetails.exposureText(1.0 / 60) == "1/60 s")
        #expect(ImageDetails.dateText("2026:06:01 14:05:09")?.contains("2026") == true && ImageDetails.dateText("0000:00:00 00:00:00") == nil)
        #expect(ImageDetails.dateText("yesterday") == nil)
    }

    @Test func anImageThatCannotBeReadHasNone() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data("not an image".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ImageDetails.read(url) == nil)
    }

    @Test func aModel() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stl")
        try Data("solid a\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 10 0 0\nvertex 0 20 0\nendloop\nendfacet\nendsolid a\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let mesh = try ModelMesh.load(url: url, format: .stlText, isCancelled: { false })
        #expect(ModelText.rows(mesh, format: .stlText, fileBytes: 113) == [
            .init("Format", "STL (text)"), .init("Size", "10 × 20 × 0"), .init("Triangles", "1"), .init("File size", "113 bytes"),
        ])
    }
}
