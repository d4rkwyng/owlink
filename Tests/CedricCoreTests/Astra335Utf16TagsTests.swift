import Foundation
import Testing
@testable import CedricCore

/// UTF-16 notes with a BOM (astra-335). `writeTree` writes UTF-8 strings,
/// so these tests write the UTF-16 bytes themselves.
private func utf16WithBOM(_ text: String, bigEndian: Bool) -> Data {
    let bom: [UInt8] = bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE]
    let body = text.data(using: bigEndian ? .utf16BigEndian : .utf16LittleEndian)!
    return Data(bom) + body
}

private func tagNames(_ data: Data) -> [String] {
    BacklinkScan.tags(in: data).map(\.name)
}

/// A UTF-8 note and a UTF-16 LE note with a BOM, side by side.
private func utf16AndUTF8Notes() throws -> URL {
    let root = tempDir()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("#one\n".utf8).write(to: root.appendingPathComponent("a.md"))
    try utf16WithBOM("#two\n", bigEndian: false).write(to: root.appendingPathComponent("b.md"))
    return root
}

@Suite struct Astra335Utf16TagsTests {
    // FIX: inline tags in a little-endian UTF-16 note with a BOM.
    @Test func astra335InlineTagsInUTF16LittleEndianWithBOM() {
        let data = Data([0xFF, 0xFE]) + "#alpha body #beta/x\n".data(using: .utf16LittleEndian)!
        #expect(tagNames(data) == ["alpha", "beta/x"])
    }

    // FIX: the same note, big-endian, with a BOM.
    @Test func astra335InlineTagsInUTF16BigEndianWithBOM() {
        let data = Data([0xFE, 0xFF]) + "#alpha body #beta/x\n".data(using: .utf16BigEndian)!
        #expect(tagNames(data) == ["alpha", "beta/x"])
    }

    // FIX: front matter `tags:` in a little-endian UTF-16 note with a BOM.
    @Test func astra335FrontMatterTagsInUTF16() {
        let data = utf16WithBOM("---\ntags: [front]\n---\nbody\n", bigEndian: false)
        #expect(tagNames(data) == ["front"])
    }

    // FIX: `update` reads tags from a UTF-8 note and a UTF-16 note.
    @Test func astra335UpdateFindsTagsInAUTF16Note() throws {
        let root = try utf16AndUTF8Notes()
        defer { try? FileManager.default.removeItem(at: root) }
        var scan = BacklinkScan(root: root)
        scan.update(notes: ["a.md", "b.md"], dirty: nil, tags: true)
        #expect(scan.tagsByNote.mapValues { $0.map(\.name) } == ["a.md": ["one"], "b.md": ["two"]])
    }

    // FIX: `collect` reads tags from the same two notes.
    @Test func astra335CollectFindsTagsInAUTF16Note() throws {
        let root = try utf16AndUTF8Notes()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ["a.md", "b.md"]
        let index = NoteIndex(paths: paths)
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { close(fd) }
        let got = BacklinkScan.collect(notes: paths, to: "a.md", in: index, maxBacklinks: 100, maxTagRefs: 100) {
            BacklinkScan.readBeneath($0, root: fd)
        }
        #expect(got.tagsByNote.mapValues { $0.map(\.name) } == ["a.md": ["one"], "b.md": ["two"]])
    }

    // GUARD: NULs without a UTF-16 BOM still yield no tags, and a BOM plus an odd tail does not trap.
    @Test func astra335ABinaryFileWithNulsStillYieldsNoTags() {
        let binary = Data("#fake".utf8) + Data([0, 0, 0, 1])
        #expect(tagNames(binary) == [])
        // FF FE, then a cut-off code unit. The call returns and yields no tags.
        let odd = Data([0xFF, 0xFE, 0x61, 0x00, 0x62])
        #expect(tagNames(odd) == [])
    }

    // GUARD: a UTF-8 note without a BOM keeps today's names.
    @Test func astra335AUTF8NoteStillYieldsItsTags() {
        #expect(tagNames(Data("#x #y/z\n".utf8)) == ["x", "y/z"])
    }

    // Pins CURRENT behaviour, which is a known bug (grok15-01 in the Owlink issue list):
    // the BOM stays in the text, so `#x` is not at the start of the line and is dropped.
    // Flip this expectation to ["x", "y/z"] when grok15-01 is fixed.
    @Test func astra335AUTF8BOMNoteLosesItsFirstLineTagKnownBugGrok15_01() {
        let bom = Data([0xEF, 0xBB, 0xBF]) + Data("#x #y/z\n".utf8)
        #expect(tagNames(bom) == ["y/z"])
    }
}
