import Foundation
import Testing
@testable import CedricCore

/// astra-376: UTF-16 without a byte order mark was recognized only when most of it was ASCII, so a
/// Japanese or Russian file was taken for a binary file (and could not be reopened as UTF-16 on iOS).
@Suite struct UTF16WithoutBOMTests {
    static let texts = ["あいう\n", "日本語のファイルです。\r\n二行目、ＡＢＣ「引用」\r\n", "Привет, мир!\nВторая строка — «да»\n",
                        "Καλημέρα κόσμε\n", "שלום עולם\n", "مرحبا بالعالم\n", "안녕하세요 세계\n", "你好，世界！\n第二行 😀 end\n", "สวัสดี ชาวโลก\n"]

    static func bytes(_ s: String, bigEndian: Bool) -> Data {
        Data(s.utf16.flatMap { bigEndian ? [UInt8($0 >> 8), UInt8($0 & 0xFF)] : [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
    }

    @Test(arguments: texts, [false, true])
    func fixOtherScriptsAreText(_ text: String, bigEndian: Bool) throws {
        let data = Self.bytes(text, bigEndian: bigEndian)
        #expect(!TextCodec.looksBinary(data))
        let read = try #require(TextCodec.decode(data))
        #expect(read.encoding == (bigEndian ? .utf16BENoBOM : .utf16LENoBOM))
        #expect(!read.looksBinary)
        #expect(read.text.replacingOccurrences(of: "\r\n", with: "\n") == text.replacingOccurrences(of: "\r\n", with: "\n"))
        // Byte for byte: what is read is written back the same.
        #expect(TextCodec.encode(read.text, encoding: read.encoding, lineEnding: read.lineEnding) == data)
    }

    /// A character of two units cut in half by the 4 KB the guess reads.
    @Test func fixAPairCutByTheSample() {
        let text = "あ\n" + String(repeating: "い", count: 2045) + "😀\n" + String(repeating: "う\n", count: 3000)
        #expect(TextCodec.guessUTF16(Self.bytes(text, bigEndian: false)) == .utf16LENoBOM)
    }

    /// GUARD: binary data stays binary.
    @Test func guardBinaryDataStaysBinary() {
        func le16(_ v: [Int]) -> Data { Data(v.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }) }
        var seed: UInt64 = 7
        func random() -> UInt8 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: seed >> 33) }
        let binary: [(String, Data)] = [
            ("random", Data((0..<8192).map { _ in random() } + [0, 0])),
            ("sound", le16((0..<4000).map { Int(9000 * sin(Double($0) / 9)) })),
            ("rising numbers", le16((0..<4000).map { $0 * 3 })),
            ("32-bit numbers", Data((0..<2000).flatMap { [UInt8($0 % 90 + 33), 0, 0, 0] })),
            ("UTF-32 without a mark", Data("あいう\n".unicodeScalars.flatMap { [UInt8($0.value & 0xFF), UInt8($0.value >> 8), 0, 0] })),
            ("half a pair", le16([0x3042, 0xD83D, 0x3044, 0x0A])),
            ("too short", le16([0x3042, 0x0A])),
            ("mixed scripts", le16([0x3042, 0x0416, 0x05D0, 0x0394, 0x0A, 0x0E01])),
            ("PNG", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52])),
        ]
        for (name, data) in binary { #expect(TextCodec.looksBinary(data), "\(name)") }
    }

    /// GUARD: without a NUL byte nothing changes, UTF-8 above all.
    @Test func guardOtherTextIsReadAsBefore() {
        #expect(TextCodec.decode(Data("あいう\nПривет\n".utf8))?.encoding == .utf8)
        #expect(TextCodec.guessUTF16(Self.bytes("あいうえお", bigEndian: false)) == nil)
        #expect(TextCodec.guessUTF16(Self.bytes("plain text\n", bigEndian: true)) == .utf16BENoBOM)
    }
}
