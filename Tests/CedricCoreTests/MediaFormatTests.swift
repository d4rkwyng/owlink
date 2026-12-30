import Foundation
import Testing
@testable import CedricCore

/// Audio and video files open in the player, by their first bytes or their
/// name; text is never taken away from the editor.
@Suite struct MediaFormatTests {
    static func ftyp(_ brand: String) -> [UInt8] { [0, 0, 0, 24] + Array("ftyp\(brand)".utf8) + [0, 0, 2, 0] }

    /// An Ogg file's first page: a 27-byte header, one length, then the codec's name.
    static func ogg(_ codec: [UInt8]) -> [UInt8] {
        // Step by step: Swift 6.1 takes too long over one long sum.
        var page = Array("OggS".utf8)
        page += [0, 2]
        page += [UInt8](repeating: 0, count: 20)
        page += [1, 30]
        page += codec
        page += [0, 0]
        return page
    }

    @Test func mediaByItsSignatureWhateverTheName() {
        let cases: [([UInt8], MediaFormat)] = [
            (Self.ftyp("isom"), .mp4), (Self.ftyp("mp42"), .mp4), (Self.ftyp("avc1"), .mp4), (Self.ftyp("iso5"), .mp4),
            (Self.ftyp("qt  "), .quickTime), (Self.ftyp("M4A "), .m4a), (Self.ftyp("M4B "), .m4a), (Self.ftyp("M4V "), .m4v),
            (Self.ftyp("3gp5"), .threeGPP), (Self.ftyp("3g2a"), .threeGPP),
            (Array("ID3".utf8) + [3, 0, 0, 0, 0, 0x1F, 0x76], .mp3),
            (Array("RIFF".utf8) + [0x24, 0, 0, 0] + Array("WAVEfmt ".utf8), .wav),
            (Array("FORM".utf8) + [0, 0, 1, 0] + Array("AIFFCOMM".utf8), .aiff),
            (Array("FORM".utf8) + [0, 0, 1, 0] + Array("AIFCFVER".utf8), .aiff),
            (Array("caff".utf8) + [0, 1, 0, 0] + Array("desc".utf8), .caf),
            (Array("fLaC".utf8) + [0, 0, 0, 34], .flac),
            (Self.ogg([1] + Array("vorbis".utf8)), .ogg), (Self.ogg(Array("OpusHead".utf8)), .ogg),
        ]
        for (bytes, format) in cases {
            #expect(MediaFormat.detect(bytes) == format, "\(format)")
            #expect(DocumentKind.detect(prefix: bytes, fileName: "download") == .media, "\(format) with no extension")
            #expect(DocumentKind.detect(prefix: bytes, fileName: "notes.txt") == .media, "\(format) named .txt")
        }
    }

    @Test func mediaByItsNameWhenTheBytesAreNotText() {
        // An MP3 without an ID3 tag starts with a frame; an old movie with "moov" or "wide".
        let frame: [UInt8] = [0xFF, 0xFB, 0x90, 0x64, 0, 0, 0, 0]
        #expect(DocumentKind.detect(prefix: frame, fileName: "song.MP3") == .media)
        #expect(DocumentKind.detect(prefix: [0, 0, 0, 8] + Array("wide".utf8), fileName: "old.mov") == .media)
        #expect(DocumentKind.detect(prefix: [0xFF, 0xF1, 0x50, 0x80, 0, 0x1F], fileName: "a.aac") == .media)
        // The bytes alone aren't enough: FF FE is also UTF-16's mark.
        #expect(DocumentKind.detect(prefix: frame, fileName: "download") == .text)
        #expect(DocumentKind.detect(prefix: [0xFF, 0xFE, 0x68, 0], fileName: "download") == .text)
    }

    @Test func textStaysInTheEditor() {
        // A media name on a text file must not lock the text in a player.
        for name in ["notes.mp3", "lyrics.wav", "clip.mov", "todo.mp4"] {
            #expect(DocumentKind.detect(prefix: Array("Buy milk\nand eggs\n".utf8), fileName: name) == .text, "\(name)")
            #expect(DocumentKind.detect(prefix: Array("Café, naïve\n".utf8), fileName: name) == .text, "\(name)")
            #expect(DocumentKind.detect(prefix: [UInt8](), fileName: name) == .text, "\(name), empty")
            #expect(DocumentKind.detect(prefix: [0xFF, 0xFE, 0x68, 0, 0x69, 0], fileName: name) == .text, "\(name), UTF-16")
            #expect(DocumentKind.detect(prefix: [0xFE, 0xFF, 0, 0x68, 0, 0x69], fileName: name) == .text, "\(name), UTF-16 BE")
        }
        // Prose that begins like a signature, playlists, and TypeScript (.ts is not MPEG here).
        for s in ["ID3 tags explained\n", "RIFF is a container; WAVE is one\n", "FORM 1040 AIFF\n", "caffeine\n", "fLaC", "the ftypisom box\n", "the ftypqt   \n"] {
            #expect(DocumentKind.detect(prefix: Array(s.utf8), fileName: "a.txt") == .text, "\(s)")
        }
        #expect(DocumentKind.detect(prefix: Array("#EXTM3U\n".utf8), fileName: "list.m3u8") == .text)
        #expect(DocumentKind.detect(prefix: Array("export {}\n".utf8), fileName: "index.ts") == .text)
        #expect(DocumentKind.detect(prefix: [0x47, 0x40, 0, 0x10], fileName: "index.ts") == .text)
    }

    @Test func otherKindsKeepTheirViewers() {
        for brand in ["heic", "mif1", "avif"] {
            #expect(DocumentKind.detect(prefix: Self.ftyp(brand), fileName: "a.mov") == .image, "\(brand)")
        }
        // A Canon raw photo is an ftyp file too, but not a movie.
        #expect(DocumentKind.detect(prefix: Self.ftyp("crx "), fileName: "photo.cr3") == .text)
        #expect(DocumentKind.detect(prefix: Array("RIFF".utf8) + [0x24, 0, 0, 0] + Array("WEBPVP8 ".utf8), fileName: "a.wav") == .image)
        #expect(DocumentKind.detect(prefix: Array("%PDF-1.7".utf8), fileName: "a.mp3") == .pdf)
        // Containers Apple's player can't open stay as they were: Ogg with
        // FLAC, Theora or Speex, whatever its name.
        let others: [[UInt8]] = [Array("\u{7F}FLAC".utf8), [0x80] + Array("theora".utf8), Array("Speex   ".utf8)]
        for codec in others {
            #expect(DocumentKind.detect(prefix: Self.ogg(codec), fileName: "a.ogg") == .text)
        }
        #expect(DocumentKind.detect(prefix: Array("OggS is a pattern, and this is prose".utf8), fileName: "a.ogg") == .text)
        #expect(DocumentKind.detect(prefix: Array("OggS".utf8) + [0, 2, 0, 0], fileName: "a.ogg") == .text)
        #expect(DocumentKind.detect(prefix: [0x1A, 0x45, 0xDF, 0xA3], fileName: "a.mkv") == .text)
    }

    @Test func iOSPlaysMediaInQuickLook() {
        let plan = ViewerPlan.plan(kind: .media, office: nil, prefix: Self.ftyp("isom"))
        #expect(plan.primary == .quickLook && !plan.canOpenAsText && plan.canTranscribe)
        #expect(!ViewerPlan.plan(kind: .image, office: nil, prefix: [UInt8]()).canTranscribe)
    }

    @Test func mediaIsNeverReplacedInAsText() {
        #expect(FileReplace.hasBinaryMagic(Data(Array("RIFF".utf8) + [0x24, 1, 1, 1] + Array("WAVEfmt ".utf8))))
    }

    @Test func durationsReadAsAClock() {
        #expect(MediaInfoText.duration(0) == "0:00")
        #expect(MediaInfoText.duration(65.4) == "1:05")
        #expect(MediaInfoText.duration(3_725) == "1:02:05")
        #expect(MediaInfoText.duration(.nan) == nil)
        #expect(MediaInfoText.duration(.infinity) == nil)
        #expect(MediaInfoText.duration(1e300) == nil)
    }
}

@Suite struct MediaSessionTests {
    @Test func mediaTabRoundTrips() throws {
        let tab = SessionTab(path: "/tmp/talk.m4a", media: MediaTabState(time: 12.5))
        let back = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(tab))
        #expect(back == tab && back.isViewer && back.media?.time == 12.5)
        #expect(!String(decoding: try JSONEncoder().encode(SessionTab(path: "/tmp/a.txt")), as: UTF8.self).contains("\"media\""))
    }

    @Test func badTimesDecodeSafely() throws {
        func decode(_ j: String) throws -> MediaTabState { try JSONDecoder().decode(MediaTabState.self, from: Data(j.utf8)) }
        #expect(try decode("{}") == MediaTabState())
        #expect(try decode(#"{"time":-3}"#) == MediaTabState())
        #expect(MediaTabState(time: .nan) == MediaTabState())
    }
}
