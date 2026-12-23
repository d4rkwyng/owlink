import Foundation
import Testing
@testable import CedricCore

/// The zip reader on zips in general (Office's use of it: OfficeLimitsTests).
@Suite struct ZipArchiveTests {
    /// Compresses, but not to nothing: several chunks either way.
    static let big: Data = {
        var x: UInt32 = 1
        return Data((0..<1_500_000).map { i in
            x = x &* 1_664_525 &+ 1_013_904_223
            return i % 3 == 0 ? UInt8(x >> 24) : 0x61
        })
    }()

    static func streamed(_ zip: ZipArchive, _ e: ZipArchive.Entry) throws -> Data {
        var out = Data()
        try zip.stream(e) { out.append(contentsOf: $0) }
        return out
    }

    func file(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zip-test-\(UUID().uuidString).zip")
        try data.write(to: url)
        return url
    }

    @Test func streamsStoredAndDeflatedEntriesWhole() throws {
        let data = MiniZip.build([.init(name: "s", data: Self.big), .init(name: "d", data: Self.big, deflate: true), .init(name: "empty", data: Data(), deflate: true)])
        let url = try file(data)
        defer { try? FileManager.default.removeItem(at: url) }
        for zip in [try ZipArchive(data: data), try ZipArchive(url: url)] {
            #expect(try Self.streamed(zip, zip.entries[0]) == Self.big)
            #expect(try Self.streamed(zip, zip.entries[1]) == Self.big)
            #expect(try Self.streamed(zip, zip.entries[2]).isEmpty)
            #expect(try zip.contents(of: "d") == Self.big)
        }
    }

    @Test func streamChecksTheCRC() throws {
        let zip = try ZipArchive(data: MiniZip.build([
            .init(name: "s", data: Data("hello".utf8), crc: 1), .init(name: "d", data: Self.big, deflate: true, crc: 1)]))
        for e in zip.entries { #expect(throws: ZipArchive.ZipError.damaged) { try Self.streamed(zip, e) } }
    }

    @Test func streamStopsAtTheDeclaredSize() throws {
        let zip = try ZipArchive(data: MiniZip.build([.init(name: "bomb", data: Data(count: 50 << 20), deflate: true, declaredSize: 1000)]))
        var got = 0
        #expect(throws: OfficeLimitError.tooLarge(.inflatedSize)) { try zip.stream(zip.entries[0]) { got += $0.count } }
        #expect(got <= 1000)
    }

    @Test func streamCanBeCancelled() throws {
        let zip = try ZipArchive(data: MiniZip.build([.init(name: "s", data: Self.big), .init(name: "d", data: Self.big, deflate: true)]))
        for e in zip.entries {
            var got = 0
            #expect(throws: CancellationError.self) { try zip.stream(e, isCancelled: { got > 0 }) { got += $0.count } }
            #expect(got > 0 && got < Self.big.count)
        }
    }

    /// fable-18. (A mapped file read as if nothing had happened.)
    @Test func aFileCutShortWhileOpenIsDamaged() throws {
        let url = try file(MiniZip.build([.init(name: "s", data: Self.big), .init(name: "d", data: Self.big, deflate: true)]))
        defer { try? FileManager.default.removeItem(at: url) }
        let zip = try ZipArchive(url: url)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 100)
        try h.close()
        for e in zip.entries {
            #expect(throws: ZipArchive.ZipError.damaged) { try zip.contents(of: e) }
            #expect(throws: ZipArchive.ZipError.damaged) { try Self.streamed(zip, e) }
        }
    }

    @Test func aTruncatedZipIsRefused() throws {
        let whole = MiniZip.build([MiniZip.part("a.txt", "one"), MiniZip.part("b.txt", String(repeating: "two", count: 90), deflate: true)])
        for n in 0..<whole.count { #expect(throws: (any Error).self, "\(n) bytes") { try ZipArchive(data: whole.prefix(n)) } }
    }

    /// Any byte changed: an error or an answer, never a trap.
    @Test func corruptBytesNeverCrash() throws {
        let whole = MiniZip.build([MiniZip.part("a.txt", "one"), .init(name: "b", data: Data("two two two".utf8), deflate: true, zip64: true)], zip64: true)
        for i in whole.indices {
            for v: UInt8 in [0, 0x7F, 0xFF] {
                var bad = whole
                bad[i] = v
                guard let zip = try? ZipArchive(data: bad) else { continue }
                try? zip.checkLimits()
                for e in zip.entries {
                    _ = e.modified
                    _ = try? zip.contents(of: e)
                    try? zip.stream(e) { _ in }
                }
            }
        }
    }

    @Test func readsZip64() throws {
        let zip = try ZipArchive(data: MiniZip.build([
            .init(name: "a", data: Data("one".utf8), zip64: true), .init(name: "b", data: Self.big, deflate: true, zip64: true)], zip64: true))
        #expect(zip.entries.map(\.size) == [3, Self.big.count])
        #expect(try Self.streamed(zip, zip.entries[0]) == Data("one".utf8))
        #expect(try Self.streamed(zip, zip.entries[1]) == Self.big)
    }

    @Test func anEmptyZipHasNoEntries() throws {
        #expect(try ZipArchive(data: MiniZip.build([])).entries.isEmpty)
    }

    @Test func tellsDirectoriesLinksAndEncryptedEntries() throws {
        let zip = try ZipArchive(data: MiniZip.build([
            .init(name: "dir/", data: Data()), .init(name: "dir2", data: Data(), mode: 0o040755),
            .init(name: "link", data: Data("/etc/passwd".utf8), mode: 0o120777),
            .init(name: "secret", data: Data("x".utf8), flags: 1), .init(name: "run.sh", data: Data("x".utf8), mode: 0o100755)]))
        #expect(zip.entries.map(\.isDirectory) == [true, true, false, false, false])
        #expect(zip.entries.map(\.isSymbolicLink) == [false, false, true, false, false])
        #expect(zip.entries.map(\.isEncrypted) == [false, false, false, true, false])
        #expect(zip.entries[4].unixMode == 0o100755)
        #expect(throws: ZipArchive.ZipError.encrypted) { try zip.contents(of: "secret") }
        #expect(throws: ZipArchive.ZipError.encrypted) { try Self.streamed(zip, zip.entries[3]) }
    }

    @Test func readsDates() throws {
        let stamp: [UInt8] = [0x55, 0x54, 5, 0, 1, 0x00, 0xE1, 0xF5, 0x05] // 100,000,000
        let zip = try ZipArchive(data: MiniZip.build([
            .init(name: "dos", data: Data(), dosDate: (2026 - 1980) << 9 | 12 << 5 | 23, dosTime: 15 << 11 | 56 << 5 | 10),
            .init(name: "unix", data: Data(), extra: stamp), .init(name: "none", data: Data(), dosDate: 0)]))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        #expect(zip.entries[0].modified == calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 15, minute: 56, second: 20)))
        #expect(zip.entries[1].modified == Date(timeIntervalSince1970: 100_000_000))
        #expect(zip.entries[2].modified == nil)
    }

    @Test func namesThatAreNotUTF8AreCodePage437() throws {
        let zip = try ZipArchive(data: MiniZip.build([.init(name: "", data: Data(), rawName: [0x63, 0x61, 0x66, 0x82]), .init(name: "café", data: Data())]))
        #expect(zip.entries.map(\.name) == ["café", "café"])
    }

    @Test func aNamedPipeIsRefusedAtOnce() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("zip-pipe-\(UUID().uuidString)").path
        #expect(mkfifo(path, 0o600) == 0)
        defer { unlink(path) }
        #expect(throws: ZipArchive.ZipError.notAZip) { try ZipArchive(url: URL(fileURLWithPath: path)) }
    }
}
