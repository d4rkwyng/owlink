import Foundation
import Testing
@testable import CedricCore

/// The hex view's data side (HexSource, HexViewport) and the open path that
/// keeps a binary file from being read whole. Real files in a temp folder.
@Suite struct HexSourceTests {
    static func tempFile(_ data: Data, name: String = "t.bin") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    static func pattern(_ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ ($0 >> 8)) }) }

    /// astra-581, astra-374: Copy after the file was cut short put the bytes
    /// that were left, or nothing, over what the clipboard held.
    @Test func aCopyOfBytesThatAreGoneIsRefused() throws {
        let url = try Self.tempFile(Self.pattern(100))
        let src = try HexSource(url: url)
        #expect(truncate(url.path, 40) == 0)
        #expect(src.copyString(of: 32..<64, ascii: false) == .failure(.shrunk))
        #expect(src.copyString(of: 50..<60, ascii: true) == .failure(.shrunk))
        #expect(src.hexString(of: 50..<60) == nil)
        #expect(src.copyString(of: 0..<4, ascii: false) == .success("00 07 0E 15"))
        #expect(src.copyString(of: 0..<0, ascii: false) == .success(""))
    }

    @Test func readsRowsAcrossPageBoundaries() throws {
        let data = Self.pattern(HexSource.pageSize * 3 + 123)
        let url = try Self.tempFile(data)
        let src = try HexSource(url: url)
        #expect(src.length == Int64(data.count))
        #expect(src.rowCount == Int64((data.count + 15) / 16))
        for off in [0, 15, 16, HexSource.pageSize - 8, HexSource.pageSize - 1, HexSource.pageSize, HexSource.pageSize * 2 + 5, data.count - 16, data.count - 3] {
            let got = src.bytes(offset: Int64(off), count: 16)
            #expect(got == Array(data[off..<min(data.count, off + 16)]), "offset \(off)")
        }
        #expect(src.bytes(offset: Int64(data.count), count: 16).isEmpty)
        #expect(src.bytes(offset: -1, count: 16).isEmpty)
        // A big read (a Copy) comes straight from the file.
        #expect(src.bytes(offset: 100, count: 150_000) == Array(data[100..<150_100]))
    }

    @Test func dumpLineMatchesHexdumpLayout() throws {
        let url = try Self.tempFile(Data("Hello, hex view!\0\u{1}\u{7F}".utf8))
        let src = try HexSource(url: url)
        #expect(src.dumpLine(row: 0) == "00000000  48 65 6C 6C 6F 2C 20 68  65 78 20 76 69 65 77 21  |Hello, hex view!|")
        #expect(src.dumpLine(row: 1) == "00000010  00 01 7F                                          |...|")
    }

    @Test func copyAsHexAndAscii() throws {
        let url = try Self.tempFile(Data([0x00, 0x1F, 0x41, 0xFF, 0x7E]))
        let src = try HexSource(url: url)
        #expect(src.hexString(of: 0..<5) == "00 1F 41 FF 7E")
        #expect(src.hexString(of: 2..<4) == "41 FF")
        #expect(src.asciiString(of: 0..<5) == "..A.~")
        #expect(src.hexString(of: 3..<99) == "FF 7E", "a range past the end is clamped")
    }

    @Test func copyRefusesMoreThanTheCap() throws {
        // A sparse 40 MB file: only the range check runs, no bytes are read.
        let url = try Self.tempFile(Data([1]))
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 40_000_000)
        try h.close()
        let src = try HexSource(url: url)
        #expect(src.hexString(of: 0..<Int64(HexSource.maxCopyBytes + 1)) == nil)
        #expect(src.hexString(of: 0..<16) == "01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00")
    }

    @Test func reopenSeesAReplacedFile() throws {
        let url = try Self.tempFile(Data([1, 2, 3]))
        let src = try HexSource(url: url)
        #expect(src.bytes(offset: 0, count: 3) == [1, 2, 3])
        let next = url.appendingPathExtension("new")
        try Data([9, 8, 7, 6, 5]).write(to: next)
        _ = rename(next.path, url.path)
        #expect(src.bytes(offset: 0, count: 3) == [1, 2, 3], "the open descriptor still has the old file")
        try src.reopen()
        #expect(src.length == 5)
        #expect(src.bytes(offset: 0, count: 5) == [9, 8, 7, 6, 5])
    }

    @Test func refusesADirectoryAndAMissingFile() throws {
        let url = try Self.tempFile(Data([1]))
        #expect(throws: (any Error).self) { try HexSource(url: url.deletingLastPathComponent()) }
        #expect(throws: (any Error).self) { try HexSource(url: url.appendingPathExtension("nope")) }
    }

    @Test func parsesOffsets() {
        let len: Int64 = 0x2000
        #expect(HexSource.parseOffset("4096", length: len) == 4096)
        #expect(HexSource.parseOffset("0x1000", length: len) == 0x1000)
        #expect(HexSource.parseOffset(" $1F_FF ", length: len) == 0x1FFF)
        #expect(HexSource.parseOffset("0XaB", length: len) == 0xAB)
        #expect(HexSource.parseOffset("0x2000", length: len) == nil, "at the end is out of range")
        #expect(HexSource.parseOffset("8192", length: len) == nil)
        #expect(HexSource.parseOffset("1f", length: len) == nil, "hex needs a prefix")
        #expect(HexSource.parseOffset("-1", length: len) == nil)
        #expect(HexSource.parseOffset("", length: len) == nil)
        #expect(HexSource.parseOffset("0x", length: len) == nil)
        #expect(HexSource.parseOffset("12", length: 0) == nil)
        #expect(HexSource.offsetDigits(forLength: 500_000_000) == 8)
        #expect(HexSource.offsetDigits(forLength: 5_000_000_000) == 16)
    }

    @Test func viewportScrollsAndSelects() {
        var v = HexViewport(length: 16 * 1000, visibleRows: 20)
        #expect(v.rowCount == 1000 && v.maxTopRow == 980)
        v.scroll(byRows: -5)
        #expect(v.topRow == 0)
        v.scroll(byRows: 5000)
        #expect(v.topRow == 980 && v.scrollerValue == 1)
        v.scroll(toScrollerValue: 0.5)
        #expect(v.topRow == 490)
        #expect(abs(v.knobProportion - 0.02) < 1e-9)
        v.goTo(16 * 100 + 3)
        #expect(v.selection == Range<Int64>(uncheckedBounds: (1603, 1604)))
        #expect(v.topRow == 100 - 10, "off screen: its row is centered")
        let top = v.topRow
        v.goTo(16 * 105)
        #expect(v.topRow == top, "on screen: no scroll")
        v.select(16 * 105 + 20, extending: true)
        #expect(v.selection == Range<Int64>(uncheckedBounds: (1680, 1701)))
        v.move(by: -16, extending: true)
        #expect(v.selection == Range<Int64>(uncheckedBounds: (1680, 1685)))
        v.selectAll()
        #expect(v.selection == 0..<16000)
        v.setLength(100)
        #expect(v.selection == 0..<100 && v.topRow == 0)
        v.setLength(0)
        #expect(v.selection == nil)
    }

    @Test func viewportMovesWithTheCaretOutOfView() {
        var v = HexViewport(length: 16 * 100, visibleRows: 10)
        v.select(0)
        for _ in 0..<12 { v.move(by: 16, extending: false) }
        #expect(v.head == 192 && v.topRow == 3, "scrolls just enough to show the caret's row")
        v.select(5 * 16)
        v.select(0, extending: false)
        #expect(v.topRow == 0)
    }

    // MARK: The open path

    @Test func openingABinaryFileReadsOnlyItsFirstPage() throws {
        // 6 GiB, sparse: its first bytes are NULs, so it is binary. Read whole
        // it would take seconds and 6 GiB of address space.
        let url = try Self.tempFile(Data([0, 1, 2, 3]))
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 6 << 30)
        try h.close()
        let started = DispatchTime.now().uptimeNanoseconds
        let opened = try TextCodec.readTextStamped(at: url, forOpen: true)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        #expect(opened.text?.looksBinary == true && opened.text?.text == "")
        #expect(opened.stamp.size == 6 << 30)
        #expect(ms < 500, "took \(ms) ms")
        // A small one, too, and its Open Anyway read (not for open) has all of it.
        let pcap = try Self.tempFile(BinaryOpenDecodeTests.pcapLike(300_000))
        let small = try TextCodec.readTextStamped(at: pcap, forOpen: true)
        #expect(small.text?.looksBinary == true && small.text?.text == "")
        let all = try TextCodec.readTextStamped(at: pcap)
        #expect(all.text?.looksBinary == true && (all.text?.text.count ?? 0) > 1000)
        let tiny = try TextCodec.readTextStamped(at: Self.tempFile(Data([0, 1])), forOpen: true)
        #expect(tiny.text?.looksBinary == true)
    }

    @Test func openingATextFileStillDecodesIt() throws {
        let body = String(repeating: "line of text\n", count: 5000)
        let url = try Self.tempFile(Data(body.utf8), name: "t.txt")
        let r = try TextCodec.readTextStamped(at: url, forOpen: true)
        #expect(r.text?.looksBinary == false && r.text?.text == body)
        let empty = try TextCodec.readTextStamped(at: Self.tempFile(Data(), name: "e.txt"), forOpen: true)
        #expect(empty.text?.text == "" && empty.text?.looksBinary == false)
        // A requested encoding reads everything, binary or not.
        let bin = try Self.tempFile(Data([0, 1, 2, 3, 0, 0x41]))
        let forced = try TextCodec.readTextStamped(at: bin, as: .latin1, forOpen: true)
        #expect(forced.text?.text.count == 6)
    }
}
