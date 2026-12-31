import Foundation
import Testing
@testable import CedricCore

/// UTF-8 notes that start with a BOM (grok15-01). `tagNames` goes through
/// `BacklinkScan.tags(in:)`.
private func tagNames(_ data: Data) -> [String] {
    BacklinkScan.tags(in: data).map(\.name)
}

private func utf8BOM(_ text: String) -> Data {
    Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
}

/// A plain UTF-8 note beside a UTF-8 note that starts with a BOM.
private func plainAndBOMNotes(plain: String, bom: String) throws -> URL {
    let root = tempDir()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(plain.utf8).write(to: root.appendingPathComponent("a.md"))
    try utf8BOM(bom).write(to: root.appendingPathComponent("bom.md"))
    return root
}

@Suite struct Grok1501BomTagsTests {
    // FIX: the only tag sits on line 1, right after the BOM.
    @Test func grok1501ABOMNoteWhoseOnlyTagIsOnLine1YieldsIt() {
        #expect(tagNames(utf8BOM("#solo\n")) == ["solo"])
    }

    // GUARD (r17c-01): the BOM doesn't hide a code fence on line 1 either.
    @Test func aCodeFenceAfterTheBOMIsStillAFence() {
        #expect(tagNames(utf8BOM("```\n#x\n```\n#after\n")) == ["after"])
    }

    // FIX: `update` keeps that first-line tag when it reads the folder.
    @Test func grok1501UpdateKeepsTheFirstLineTagOfABOMNote() throws {
        let root = try plainAndBOMNotes(plain: "#one\n", bom: "#alpha\n")
        defer { try? FileManager.default.removeItem(at: root) }
        var scan = BacklinkScan(root: root)
        scan.update(notes: ["a.md", "bom.md"], dirty: nil, tags: true)
        #expect(scan.tagsByNote.mapValues { $0.map(\.name) } == ["a.md": ["one"], "bom.md": ["alpha"]])
    }

    // FIX: `collect` keeps that first-line tag in the same folder.
    @Test func grok1501CollectKeepsTheFirstLineTagOfABOMNote() throws {
        let root = try plainAndBOMNotes(plain: "#one\n", bom: "#alpha\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ["a.md", "bom.md"]
        let index = NoteIndex(paths: paths)
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { close(fd) }
        let got = BacklinkScan.collect(notes: paths, to: "a.md", in: index, maxBacklinks: 100, maxTagRefs: 100) {
            BacklinkScan.readBeneath($0, root: fd)
        }
        #expect(got.tagsByNote.mapValues { $0.map(\.name) } == ["a.md": ["one"], "bom.md": ["alpha"]])
    }

    // FIX: the Tags pane's tree lists the BOM note under its first-line tag.
    @Test func grok1501TagTreeListsABOMNoteUnderItsFirstLineTag() throws {
        let root = try plainAndBOMNotes(plain: "#alpha\n", bom: "#alpha\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ["a.md", "bom.md"]
        let index = NoteIndex(paths: paths)
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { close(fd) }
        let got = BacklinkScan.collect(notes: paths, to: "a.md", in: index, maxBacklinks: 100, maxTagRefs: 100) {
            BacklinkScan.readBeneath($0, root: fd)
        }
        let notes = TagTree(files: got.tagsByNote).notes(for: "alpha")
        #expect(notes.count == 2)
        #expect(notes.map(\.source).contains("bom.md"))
    }

    // FIX: Tags.refs reads the first-line tag, and WikiLinks.snippet (trim,
    // then keep a line shorter than snippetLength) has no U+FEFF in it.
    @Test func grok1501TagsRefsReadsABOMOnTheFirstLineAndSnippetHasNoBOM() {
        let refs = Tags.refs(in: "\u{FEFF}#x body\n")
        #expect(refs.count == 1)
        #expect(refs.first?.name == "x")
        #expect(refs.first?.line == 0)
        #expect(refs.first?.snippet == "#x body")
    }

    // GUARD: a tag on the next line is still read.
    @Test func grok1501ABOMNoteWithTheTagOnLine2StillYieldsIt() {
        #expect(tagNames(utf8BOM("title\n#x\n")) == ["x"])
    }

    // GUARD: a heading, and a bare hash, stay not-a-tag after a BOM.
    @Test func grok1501AHashHeadingAfterABOMIsStillNotATag() {
        #expect(tagNames(utf8BOM("# Title\n")) == [])
        #expect(tagNames(utf8BOM("#\n")) == [])
    }

    // GUARD: a BOM before front matter still yields the front-matter tag and the body tag.
    @Test func grok1501ABOMBeforeFrontMatterStillYieldsItsTags() {
        #expect(tagNames(utf8BOM("---\ntags: [front]\n---\n#body\n")) == ["front", "body"])
    }

    // grok17-01: a file can start with two marks (saved twice by a program that adds one each time).
    @Test func twoMarksKeepTheFirstTagAndTheFrontMatter() {
        #expect(tagNames(Data("\u{FEFF}\u{FEFF}#x body\n".utf8)) == ["x"])
        #expect(Tags.refs(in: "\u{FEFF}\u{FEFF}---\ntags: [bom]\n---\n").map(\.name) == ["bom"])
    }

    // GUARD: a U+FEFF that is not the first character of line 0 is left alone.
    @Test func grok1501AMidFileBOMIsNotStripped() {
        #expect(tagNames(Data("a\n\u{FEFF}#x\n".utf8)) == [])
    }

    // GUARD: a note with no BOM is unchanged.
    @Test func grok1501ANoBOMNoteIsUnchanged() {
        #expect(tagNames(Data("#x #y/z\n".utf8)) == ["x", "y/z"])
    }
}
