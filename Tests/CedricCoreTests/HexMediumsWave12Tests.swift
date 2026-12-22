import Foundation
import Testing
@testable import CedricCore

/// Mediums wave 12, hex viewer: a hex source follows its file's rename
/// (astra-375), Find searches a hex file's bytes (astra-377).
@Suite struct HexMediumsWave12Tests {
    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hex12-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func write(_ data: Data, _ url: URL) throws { try data.write(to: url) }

    // MARK: astra-375

    @Test func retargetFollowsARenamedFile() throws {
        let dir = try Self.tempDir()
        let old = dir.appendingPathComponent("a.bin")
        let new = dir.appendingPathComponent("b.bin")
        try Self.write(Data("ORIGINAL".utf8), old)
        let source = try HexSource(url: old)
        #expect(source.bytes(offset: 0, count: 8) == Array("ORIGINAL".utf8))
        try FileManager.default.moveItem(at: old, to: new)
        // Another file takes the old name.
        try Self.write(Data("OTHER!!!".utf8), old)
        #expect(source.retarget(new) == 8)
        #expect(source.url == new)
        #expect(source.bytes(offset: 0, count: 8) == Array("ORIGINAL".utf8))
        // A later reload (the file changed on disk) reopens the new path.
        _ = try source.reopen()
        #expect(source.bytes(offset: 0, count: 8) == Array("ORIGINAL".utf8))
        #expect(source.hexString(of: 0..<8) == "4F 52 49 47 49 4E 41 4C")
    }

    @Test func retargetWithoutRenameKeepsReadingTheOldDescriptor() throws {
        let dir = try Self.tempDir()
        let old = dir.appendingPathComponent("a.bin")
        try Self.write(Data("ORIGINAL".utf8), old)
        let source = try HexSource(url: old)
        try FileManager.default.moveItem(at: old, to: dir.appendingPathComponent("b.bin"))
        try Self.write(Data("OTHER!!!".utf8), old)
        // Not retargeted: the old path's new file is what a reopen reads (the bug).
        _ = try source.reopen()
        #expect(source.bytes(offset: 0, count: 8) == Array("OTHER!!!".utf8))
    }

    @Test func retargetToADifferentFileOpensItAndDropsTheCache() throws {
        let dir = try Self.tempDir()
        let a = dir.appendingPathComponent("a.bin")
        let b = dir.appendingPathComponent("b.bin")
        try Self.write(Data("AAAAAAAA".utf8), a)
        try Self.write(Data("BBBB".utf8), b)
        let source = try HexSource(url: a)
        #expect(source.bytes(offset: 0, count: 8) == Array("AAAAAAAA".utf8))
        #expect(source.retarget(b) == 4)
        #expect(source.length == 4)
        #expect(source.bytes(offset: 0, count: 8) == Array("BBBB".utf8))
    }

    @Test func retargetToAMissingFileKeepsTheOldOne() throws {
        let dir = try Self.tempDir()
        let a = dir.appendingPathComponent("a.bin")
        try Self.write(Data("AAAAAAAA".utf8), a)
        let source = try HexSource(url: a)
        #expect(source.retarget(dir.appendingPathComponent("missing.bin")) == nil)
        #expect(source.url == a)
        #expect(source.bytes(offset: 0, count: 8) == Array("AAAAAAAA".utf8))
    }

    @Test func viewportSelectsARangeAndRevealsIt() {
        var v = HexViewport(length: 10_000, visibleRows: 10)
        v.select(3200..<3210)
        #expect(v.selection == 3200..<3210)
        #expect(v.topRow <= 200 && 200 < v.topRow + 10)
        v.select(5..<5)
        #expect(v.selection == 3200..<3210)
    }

    // MARK: astra-377

    static func source(_ bytes: [UInt8]) throws -> HexSource {
        let url = try tempDir().appendingPathComponent("s.bin")
        try Data(bytes).write(to: url)
        return try HexSource(url: url)
    }

    @Test func findsAsciiTextIgnoringCase() throws {
        let s = try Self.source(Array([0, 1] + Array("Hello".utf8) + [0xff] + Array("HELLO!".utf8) + [0]))
        let r = try HexFind.find("hello", options: FindOptions(), in: s)
        #expect(r.matches == [2..<7, 8..<13])
        let c = try HexFind.find("Hello", options: FindOptions(caseSensitive: true), in: s)
        #expect(c.matches == [2..<7])
    }

    @Test func findsHexByteQueries() throws {
        let s = try Self.source([0x00, 0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0xDE, 0xAD])
        #expect(try HexFind.find("dead", options: FindOptions(), in: s).matches == [1..<3, 6..<8])
        #expect(try HexFind.find("DE AD BE EF", options: FindOptions(), in: s).matches == [1..<5])
        #expect(HexFind.hexBytes("abc") == nil)
        #expect(HexFind.hexBytes("zz") == nil)
        #expect(HexFind.hexBytes("0a FF") == [0x0A, 0xFF])
    }

    @Test func wholeWordAndNoMatch() throws {
        let s = try Self.source(Array("cat catalog cat.".utf8))
        #expect(try HexFind.find("cat", options: FindOptions(wholeWord: true), in: s).matches == [0..<3, 12..<15])
        #expect(try HexFind.find("zzz", options: FindOptions(), in: s).matches == [])
        #expect(try HexFind.find("", options: FindOptions(), in: s).matches == [])
    }

    @Test func findsAcrossChunkBoundaries() throws {
        var bytes = [UInt8](repeating: 0x2E, count: HexFind.chunkSize + 100)
        let at = HexFind.chunkSize - 2
        bytes.replaceSubrange(at..<(at + 5), with: Array("NEEDL".utf8))
        bytes.replaceSubrange(10..<15, with: Array("NEEDL".utf8))
        let s = try Self.source(bytes)
        let r = try HexFind.find("needl", options: FindOptions(), in: s)
        #expect(r.matches == [10..<15, Int64(at)..<Int64(at + 5)])
    }

    @Test func regexOverBytes() throws {
        let s = try Self.source([0x50, 0x4B, 0x03, 0x04, 0x00, 0x50, 0x4B, 0x05])
        let r = try HexFind.find(#"PK\x03"#, options: FindOptions(regex: true), in: s)
        #expect(r.matches == [0..<3])
        #expect(throws: HexFind.Failure.invalidPattern) {
            try HexFind.find("(", options: FindOptions(regex: true), in: s)
        }
    }

    @Test func capsManyMatches() throws {
        let s = try Self.source([UInt8](repeating: 0x41, count: 50))
        let r = try HexFind.find("A", options: FindOptions(), in: s, maxMatches: 10)
        #expect(r.matches.count == 10 && r.capped)
    }

    @Test func stepsWrapAround() {
        let m: [Range<Int64>] = [4..<6, 10..<12, 20..<22]
        #expect(HexFind.step(m, from: 6, backwards: false) == 10..<12)
        #expect(HexFind.step(m, from: 22, backwards: false) == 4..<6)
        #expect(HexFind.step(m, from: 10, backwards: true) == 4..<6)
        #expect(HexFind.step(m, from: 4, backwards: true) == 20..<22)
        #expect(HexFind.step([], from: 0, backwards: false) == nil)
    }

    // MARK: astra-377, review of PR 295

    /// Hex bytes are exact: 41 is not 61, whatever Match Case says.
    @Test func aHexQueryNeverIgnoresCase_FIX() throws {
        let s = try Self.source([0x00, 0x61, 0x00, 0x41, 0x00])
        #expect(try HexFind.find("41", options: FindOptions(), in: s).matches == [3..<4])
    }

    /// Whole Word is about text: it never drops a hex byte match.
    @Test func wholeWordLeavesHexMatchesAlone_FIX() throws {
        let s = try Self.source([0x61, 0xDE, 0xAD, 0x62])
        #expect(try HexFind.find("DE AD", options: FindOptions(wholeWord: true), in: s).matches == [1..<3])
    }

    /// A match over a chunk's end is not found again, shifted, in the next chunk.
    @Test func matchesNeverOverlapAcrossChunks_FIX() throws {
        let s = try Self.source([UInt8](repeating: 0x61, count: HexFind.chunkSize + 7))
        let r = try HexFind.find("aaa", options: FindOptions(), in: s, maxMatches: .max - 1)
        #expect(zip(r.matches, r.matches.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
        #expect(r.matches.count == (HexFind.chunkSize + 7) / 3)
    }

    /// Exactly the cap is every match, not "more than" it.
    @Test func exactlyTheCapIsNotCapped_FIX() throws {
        let s = try Self.source([UInt8](repeating: 0x41, count: 10))
        for regex in [false, true] {
            let r = try HexFind.find("A", options: FindOptions(regex: regex), in: s, maxMatches: 10)
            #expect(r.matches.count == 10 && !r.capped, "regex \(regex)")
        }
    }

    /// A stopped search throws; it never hands back part of the matches.
    @Test func aCancelledSearchThrows_FIX() throws {
        let s = try Self.source([UInt8](repeating: 0x41, count: 100))
        for regex in [false, true] {
            #expect(throws: FindEngine.FindError.cancelled) {
                try HexFind.find("A", options: FindOptions(regex: regex), in: s, isCancelled: { true })
            }
        }
    }

    /// Find Next and Previous reach the matches past a capped list, and wrap over all of them.
    @Test(arguments: [false, true]) func stepsReachPastACappedList_FIX(regex: Bool) throws {
        let s = try Self.source(Array("a.a.a.a.a".utf8))   // 0, 2, 4, 6, 8
        let o = FindOptions(regex: regex)
        let found = try HexFind.find("a", options: o, in: s, maxMatches: 2)
        #expect(found.matches == [0..<1, 2..<3] && found.capped)
        func step(_ from: Int64, _ back: Bool) throws -> Range<Int64>? { try HexFind.step("a", options: o, in: s, found: found, from: from, backwards: back) }
        #expect(try step(1, false) == 2..<3)
        #expect(try step(3, false) == 4..<5)
        #expect(try step(7, false) == 8..<9)
        #expect(try step(9, false) == 0..<1)
        #expect(try step(0, true) == 8..<9)
        #expect(try step(8, true) == 6..<7)
        #expect(try step(4, true) == 2..<3)
        #expect(try step(2, true) == 0..<1)
    }

    /// Whole Word looks at the bytes on both sides of a chunk's end.
    @Test func wholeWordAcrossAChunkBoundary() throws {
        for (offset, before, after, hit) in [(0, 0x2E, 0x2E, true), (0, 0x61, 0x2E, false), (-3, 0x2E, 0x61, false), (-3, 0x2E, 0x2E, true)] as [(Int, UInt8, UInt8, Bool)] {
            var bytes = [UInt8](repeating: 0x2E, count: HexFind.chunkSize + 100)
            let at = HexFind.chunkSize + offset
            bytes.replaceSubrange((at - 1)..<(at + 4), with: [before] + Array("cat".utf8) + [after])
            let r = try HexFind.find("cat", options: FindOptions(wholeWord: true), in: try Self.source(bytes))
            #expect(r.matches == (hit ? [Int64(at)..<Int64(at + 3)] : []), "\(offset) \(before) \(after)")
        }
    }

    @Test func regexWholeWordAndHighBytes() throws {
        let s = try Self.source([0xE9, 0x63, 0x61, 0x74, 0x20, 0x63, 0x61, 0x74, 0xFF, 0x0D, 0x0A, 0x63, 0x61, 0x74])
        #expect(try HexFind.find("c.t", options: FindOptions(regex: true, wholeWord: true), in: s).matches == [11..<14])
        #expect(try HexFind.find(#"\xFF\r\n"#, options: FindOptions(regex: true), in: s).matches == [8..<11])
        #expect(throws: HexFind.Failure.invalidPattern) { try HexFind.find("a)(b", options: FindOptions(regex: true, wholeWord: true), in: s) }
    }

    /// The search reads the file the view has open, not another one now at its path.
    @Test func aReaderKeepsTheOpenFile_FIX() throws {
        let dir = try Self.tempDir()
        let url = dir.appendingPathComponent("a.bin")
        try Self.write(Data("ORIGINAL".utf8), url)
        let source = try HexSource(url: url)
        try FileManager.default.moveItem(at: url, to: dir.appendingPathComponent("b.bin"))
        try Self.write(Data("OTHER!!!".utf8), url)
        let reader = try #require(source.reader())
        #expect(try HexFind.find("ORIGINAL", options: FindOptions(), in: reader).matches == [0..<8])
    }

    /// 32 MB, text and hex needles, no match: scaled CPU, so a busy runner
    /// doesn't fail it. About 0.5 s in a debug build on an M4 Pro.
    @Test(.offPool) func searchingABigFileIsQuick() throws {
        var bytes = [UInt8](repeating: 0, count: 32 << 20)
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 8) }
        let s = try Self.source(bytes)
        var n = -1
        let r = Timing.best(of: 2) { n = (try? HexFind.find("dead beef 00 11 22 33", options: FindOptions(), in: s).matches.count) ?? -1 }
        print("hex-find: 32 MB \(r.description)")
        #expect(n == 0)
        #expect(r.scaled < 5, "\(r.description)")
        #expect(r.wall < 60)
    }
}
