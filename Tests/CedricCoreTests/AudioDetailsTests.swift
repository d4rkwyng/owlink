import AudioToolbox
import Foundation
import Testing
@testable import CedricCore

/// The details beside the audio player: codec, sound format and tags.
@Suite struct AudioDetailsTests {
    /// 0.2 seconds of 16 kHz mono AAC, with a title, artist and album.
    static let taggedM4A = Data(base64Encoded: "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")!

    static func wav(rate: UInt32 = 44_100, channels: UInt32 = 2, bits: UInt32 = 24, float: Bool = false, frames: UInt32 = 4_410) -> Data {
        func le(_ n: UInt32, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
        let frame = channels * bits / 8, count = frame * frames
        var b = Array("RIFF".utf8) + le(36 + count, 4) + Array("WAVEfmt ".utf8) + le(16, 4) + le(float ? 3 : 1, 2) + le(channels, 2)
        b += le(rate, 4) + le(rate * frame, 4) + le(frame, 2) + le(bits, 2) + Array("data".utf8) + le(count, 4)
        return Data(b) + Data(count: Int(count))
    }

    private func read(_ data: Data, named name: String, as format: MediaFormat?) throws -> AudioDetails? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        let details = AudioDetails.read(url, format: format)
        #expect(try Data(contentsOf: url) == data, "never written")
        return details
    }

    @Test func aWAVsSoundFormat() throws {
        let d = try #require(try read(Self.wav(), named: "a.wav", as: .wav))
        #expect(d.codec == "Linear PCM")
        #expect(d.sampleRate == 44_100 && d.channels == 2 && d.bitsPerSample == 24 && !d.isFloat)
        #expect(d.bitRate == 2_116_800)
        #expect(abs((d.seconds ?? 0) - 0.1) < 0.001)
        #expect(d.title == nil)
        let f = try #require(try read(Self.wav(channels: 1, bits: 32, float: true), named: "f.wav", as: .wav))
        #expect(f.bitsPerSample == 32 && f.isFloat && f.channels == 1)
    }

    @Test func aTaggedM4A() throws {
        let d = try #require(try read(Self.taggedM4A, named: "song.m4a", as: .m4a))
        #expect(d.codec == "AAC" && d.sampleRate == 16_000 && d.channels == 1)
        #expect(d.bitsPerSample == nil, "a lossy codec has no bit depth")
        #expect(d.title == "Night Flight" && d.artist == "Samantha" && d.album == "Owl Songs")
    }

    /// 0.3 seconds of 48 kHz Opus in Ogg, with a title, artist and album.
    static let taggedOgg = Data(base64Encoded: "T2dnUwACAAAAAAAAAACoxZAiAAAAAL/Y0GsBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAKjFkCIBAAAAuCxmYAFqT3B1c1RhZ3MGAAAAZmZtcGVnBAAAABQAAABlbmNvZGVyPUxhdmMgbGlib3B1cxIAAAB0aXRsZT1OaWdodCBGbGlnaHQPAAAAYXJ0aXN0PVNhbWFudGhhDwAAAGFsYnVtPU93bCBTb25nc09nZ1MABHg5AAAAAAAAqMWQIgIAAABW4qirEEU7NTM2NzU1NS0rKS0zKRl4ggG3bEck6gJGb/q2A4yBNNboXgHrG7Fe78l4GPIKsyFBzNGmn+GKm4ada4HqBJ7rQIorR1AoCdBGUwB0TbafesP0APl4oz/3rJiFA1wmClefivKNPWyFTMAT6kG2Yed3+3cUzFh1rzUSx/cLIQV4W+FGeLL14n2PtXj6aSnTy3iboxJRRQCs41GYKji0g6hW6TB0nhrGexW2HAoZKujtxJrXed12QHbrRqVe3fXoK6godLAFeJujEbQcv1IodRnasCQMLFEmQ2wP/wSPUIAsnB2KMauCHPrG51DMyfcD9Bzo4W1ogm/ieJujX3Wc/Ekzv3P65HmswkZtC+G5ijyGzXMs1tqRKZT9RJlcs2YbPyMvNwi9gmkitvelotULeJujF0vdtpSalnz9Lc4B2vhEFDOGTc49/+LsjDBa2g5mhNSexN9XyY7mmozwlURY12/8KZjEEnibo191nPxF716U6zPZRgK54xuxbBfTYzcppDxow6zfJhRpyylKReeJ2e4u6VNgSNelKdPLeJujElOqSE6SnKNRNGbhEXhgkT3zUNq3KZvUPJJNdaq1m0vpi1i62KKuD8DVXEJaMUYBzst4m6MSVs4f6gbO0YGHBhyVtYyIZudP5XdiEBrMRrELlkefrhYkoFLshmFfKvX1TOUTCf6hxEibo191nPxJDsbmQmhXAVPObvzlaTeCKwFDVt2rzJxCqzv5jw3IxQXtjdC91kibKtJTqkS4GycbBl8gf99khHWQpOxy3lsxiW92TOUq0DjRmP0R2+gddCJImysfdZz8SUoi6hHv1IWbgC07UaZ7fmvigXOQ0GuyYd/OZ5HzAn02hEibKtJTqkhOfAILa7ZKKdmd7M7vbpn0I9F0CH4mtPaxiSzYDcQV8AM3Zj7iEEibKx91nPxJSQVVKqKdVTs1oSswcBxLm5X5QwqpuofesNFEKoL7KhFOr1cOwkgZHk8vsEibKx91nPxJM7LPWroTQ0jSx0gN6RPfz5AZx3LTZnv85RDv9VA/JVuASAXTNfAR540b+idUa9XjcO7UjMVmo0G2IA==")!

    @Test func anOggFile() throws {
        #expect(MediaFormat.detect(Self.taggedOgg) == .ogg)
        guard MediaFormat.ogg.isPlayable else { return }
        for name in ["song.ogg", "song.opus", "download"] {
            let d = try #require(try read(Self.taggedOgg, named: name, as: .ogg), "\(name)")
            #expect(d.codec == "Opus" && d.sampleRate == 48_000 && d.channels == 1 && d.bitsPerSample == nil, "\(name)")
            #expect(d.title == "Night Flight" && d.artist == "Samantha" && d.album == "Owl Songs", "\(name)")
        }
        #expect(AudioDetails.codecName(0x766F_7262) == "Vorbis")
    }

    @Test func theBytesCountNotTheName() throws {
        #expect(try read(Self.wav(), named: "download", as: .wav)?.codec == "Linear PCM")
        #expect(try read(Self.wav(), named: "wrong.mp3", as: .wav)?.codec == "Linear PCM")
        #expect(try read(Self.taggedM4A, named: "download", as: .m4a)?.title == "Night Flight")
    }

    @Test func aDamagedFileHasNoDetails() throws {
        #expect(try read(Data("ID3 junk".utf8), named: "a.mp3", as: .mp3) == nil)
        #expect(try read(Self.taggedM4A.prefix(300), named: "a.m4a", as: .m4a) == nil)
        #expect(try read(Data(), named: "a.wav", as: .wav) == nil)
        #expect(AudioDetails.read(URL(fileURLWithPath: "/nonexistent/a.wav"), format: .wav) == nil)
    }

    @Test func rowsLeaveOutWhatIsNotKnown() {
        var d = AudioDetails()
        #expect(d.rows(format: nil, seconds: nil, fileBytes: nil).isEmpty)
        #expect(d.rows(format: .mp3, seconds: 65, fileBytes: 2_400_000) == [.init("Format", "MP3"), .init("Length", "1:05"), .init("File size", "2.4 MB")])
        d.title = "Night Flight"
        d.artist = "Samantha"
        d.codec = "Linear PCM"
        d.sampleRate = 44_100
        d.channels = 2
        d.bitsPerSample = 24
        d.bitRate = 2_116_800
        #expect(d.rows(format: .wav, seconds: 3_725, fileBytes: nil) == [
            .init("Title", "Night Flight"), .init("Artist", "Samantha"), .init("Format", "WAV"), .init("Codec", "Linear PCM"),
            .init("Sample rate", "44.1 kHz"), .init("Channels", "Stereo"), .init("Bit depth", "24-bit"), .init("Bit rate", "2,117 kbps"),
            .init("Length", "1:02:05"),
        ])
    }

    @Test func onlySoundFormatsAreSoundOnly() {
        #expect(MediaFormat.allCases.filter(\.isSoundOnly) == [.mp3, .m4a, .aac, .wav, .aiff, .caf, .flac, .ogg])
    }

    @Test func numbersReadAsPeopleWriteThem() {
        #expect(AudioDetails.sampleRateText(22_050) == "22.05 kHz")
        #expect(AudioDetails.sampleRateText(48_000) == "48 kHz")
        #expect(AudioDetails.sampleRateText(0) == nil && AudioDetails.sampleRateText(.nan) == nil)
        #expect(AudioDetails.channelsText(1) == "Mono" && AudioDetails.channelsText(6) == "6 channels" && AudioDetails.channelsText(0) == nil)
        #expect(AudioDetails.bitRateText(191_998) == "192 kbps" && AudioDetails.bitRateText(0) == nil)
        #expect(AudioDetails.codecName(kAudioFormatMPEG4AAC_HE) == "HE-AAC")
        #expect(AudioDetails.codecName(0x7177_6572) == "qwer")
        #expect(AudioDetails.codecName(2) == "0x00000002")
    }
}
