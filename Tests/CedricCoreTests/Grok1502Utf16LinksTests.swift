import Foundation
import Testing
@testable import CedricCore

/// UTF-16 notes with a BOM (grok15-02). `writeTree` writes UTF-8 strings,
/// so these tests write the UTF-16 bytes themselves.
private func utf16WithBOM(_ text: String, bigEndian: Bool) -> Data {
    let bom: [UInt8] = bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE]
    let body = text.data(using: bigEndian ? .utf16BigEndian : .utf16LittleEndian)!
    return Data(bom) + body
}

private func linkTargets(_ data: Data) -> [String] {
    BacklinkScan.refs(in: data).map(\.target)
}

/// A UTF-8 note and a UTF-16 LE note with a BOM, each linking to the other.
private func utf16AndUTF8LinkNotes() throws -> URL {
    let root = tempDir()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("to [[b]]\n".utf8).write(to: root.appendingPathComponent("a.md"))
    try utf16WithBOM("back to [[a]]\n", bigEndian: false).write(to: root.appendingPathComponent("b.md"))
    return root
}

@Suite struct Grok1502Utf16LinksTests {
    // FIX: wiki links in a little-endian UTF-16 note with a BOM.
    @Test func grok1502LinksInUTF16LittleEndianWithBOM() {
        let data = Data([0xFF, 0xFE]) + "see [[alpha]] and [[beta|b]]\n".data(using: .utf16LittleEndian)!
        #expect(linkTargets(data) == ["alpha", "beta"])
    }

    // FIX: the same note, big-endian, with a BOM.
    @Test func grok1502LinksInUTF16BigEndianWithBOM() {
        let data = Data([0xFE, 0xFF]) + "see [[alpha]] and [[beta|b]]\n".data(using: .utf16BigEndian)!
        #expect(linkTargets(data) == ["alpha", "beta"])
    }

    // FIX: `update` keeps links from a UTF-8 note and a UTF-16 note.
    @Test func grok1502UpdateKeepsTheLinksOfAUTF16Note() throws {
        let root = try utf16AndUTF8LinkNotes()
        defer { try? FileManager.default.removeItem(at: root) }
        var scan = BacklinkScan(root: root)
        scan.update(notes: ["a.md", "b.md"], dirty: nil, tags: false)
        let index = NoteIndex(paths: ["a.md", "b.md"])
        #expect(scan.backlinks(to: "a.md", in: index).map(\.source) == ["b.md"])
        #expect(scan.backlinks(to: "b.md", in: index).map(\.source) == ["a.md"])
    }

    // FIX: `collect` reads a backlink from the same UTF-16 note.
    @Test func grok1502CollectFindsABacklinkFromAUTF16Note() throws {
        let root = try utf16AndUTF8LinkNotes()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ["a.md", "b.md"]
        let index = NoteIndex(paths: paths)
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { close(fd) }
        let got = BacklinkScan.collect(notes: paths, to: "a.md", in: index, maxBacklinks: 100, maxTagRefs: 100) {
            BacklinkScan.readBeneath($0, root: fd)
        }
        #expect(got.backlinks.map(\.source) == ["b.md"])
        #expect(got.backlinks.map(\.line) == [0])
        #expect(got.backlinks.map(\.snippet) == ["back to [[a]]"])
    }

    // GUARD: NULs without a UTF-16 BOM still yield no links, including UTF-16 LE with no BOM.
    @Test func grok1502ABinaryFileWithNulsAndNoBOMStillYieldsNoLinks() {
        let binary = Data("[[a]]".utf8) + Data([0, 0, 0, 1])
        #expect(linkTargets(binary) == [])
        let noBOM = "[[a]]".data(using: .utf16LittleEndian)!
        #expect(!noBOM.starts(with: [0xFF, 0xFE]))
        #expect(linkTargets(noBOM) == [])
    }

    // GUARD: a BOM plus an odd tail returns and yields no links (decode is nil).
    @Test func grok1502ABOMWithAnOddTailDoesNotTrap() {
        let tail = Data([0x61, 0x00, 0x62, 0x00, 0x63])
        #expect(tail.count == 5)
        let odd = Data([0xFF, 0xFE]) + tail
        #expect(BacklinkScan.refs(in: odd) == [])
    }

    // GUARD: a UTF-8 note, with or without a UTF-8 BOM, keeps today's targets.
    @Test func grok1502AUTF8NoteStillYieldsItsLinks() {
        let plain = Data("see [[alpha]]\n".utf8)
        let bom = Data([0xEF, 0xBB, 0xBF]) + plain
        #expect(linkTargets(plain) == ["alpha"])
        #expect(linkTargets(bom) == ["alpha"])
    }
}
