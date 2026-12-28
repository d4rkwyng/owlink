import Testing
import Foundation
@testable import CedricCore

@Suite struct DocumentRereadUndecodableTests {
    // Odd length rules out UTF-16. Mac Roman decodes 0x81 as Å.
    private let binary: [UInt8] = [0x00, 0x00, 0x81]

    private func temp(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reread-\(UUID().uuidString).txt")
        try Data(bytes).write(to: url)
        return url
    }

    @Test("An undecodable Windows-1252 guess keeps the binary tab")
    func guessedWindows1252() throws {
        let url = try temp(binary)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(String(data: Data(binary), encoding: .windowsCP1252) == nil)
        let r = try DocumentRead.reread(url, encoding: .windows1252, chosen: false, wasBinary: false)
        #expect(r.decoded.looksBinary)
        #expect(r.formatChanged)
        #expect(r.decoded.encoding == .macRoman)
        #expect(r.decoded.text.data(using: .macOSRoman) == Data(binary))
    }

    @Test("A binary tab falls back when its chosen Windows-1252 encoding fails")
    func chosenWindows1252() throws {
        let url = try temp(binary)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .windows1252, chosen: true, wasBinary: true)
        #expect(r.decoded.looksBinary)
        #expect(r.decoded.encoding == .macRoman)
        #expect(r.formatChanged)
    }

    @Test("UTF-8 and Windows-1252 tabs agree after a binary rewrite")
    func binaryRewrite() throws {
        let url = try temp(binary)
        defer { try? FileManager.default.removeItem(at: url) }
        // UTF-8 already returns detection directly. Only the 8-bit tab retries its guess.
        let utf8 = try DocumentRead.reread(url, encoding: .utf8, chosen: false)
        #expect(utf8.decoded.looksBinary)
        #expect(utf8.formatChanged)
        let other = try DocumentRead.reread(url, encoding: .windows1252, chosen: false, wasBinary: true)
        #expect(other.decoded.encoding == utf8.decoded.encoding)
        #expect(other.decoded.text == utf8.decoded.text)
        #expect(other.formatChanged)
    }

    @Test("A Windows-1252 guess still reads Latin-1 text")
    func decodableWindows1252() throws {
        let url = try temp(Array("caf".utf8) + [0xE9, 0x0A])
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .windows1252, chosen: false)
        #expect(r.decoded.text == "café\n")
        #expect(r.decoded.encoding == .windows1252)
        #expect(!r.formatChanged)
    }

    @Test("Chosen UTF-8 still reads ASCII text")
    func chosenUTF8() throws {
        let text = "plain text\n"
        let url = try temp(Array(text.utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .utf8, chosen: true)
        #expect(r.decoded.text == text)
        #expect(!r.formatChanged)
    }

    @Test("Bytes that arrive between the two reads and can't be decoded are looked at again")
    func rewrittenBetweenTheReads() throws {
        let url = try temp(Array("caf".utf8) + [0xE9, 0x0A])
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try DocumentRead.reread(url, encoding: .windows1252, chosen: false, betweenReads: {
            if (try? Data(contentsOf: url)) != Data(binary) { try? Data(binary).write(to: url) }
        })
        #expect(r.decoded.looksBinary && r.formatChanged)
        #expect(r.decoded.text.data(using: .macOSRoman) == Data(binary))
    }
}
