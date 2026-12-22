import Foundation
import Testing
@testable import CedricCore

/// Mediums wave 10: Replace in Files.
@Suite struct ReplaceInFilesMediumsWave10Tests {
    func dir() throws -> URL {
        let d = tempDir()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.resolvingSymlinksInPath()
    }

    @discardableResult
    func put(_ root: URL, _ rel: String, _ s: String) throws -> URL {
        let u = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: u)
        return u
    }

    func diskCandidates(_ root: URL, _ query: String) throws -> [FileReplace.Candidate] {
        var out: [FileReplace.Candidate] = []
        var seen = Set<String>()
        _ = try FileSearch(FileSearchOptions(root: root, query: query)).run { r in
            if seen.insert(r.url.standardizedFileURL.path).inserted {
                out.append(.init(url: r.url, relativePath: r.relativePath, searchStamp: r.stamp))
            }
        }
        return out
    }

    /// astra-181: a match that exists only in an unsaved tab's text.
    @Test func matchOnlyInAnUnsavedTabIsPlanned() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let unsaved = try put(root, "draft.txt", "nothing here\n")
        let onDisk = try put(root, "saved.txt", "owl\n")
        let outside = try put(root.deletingLastPathComponent(), "wave10-outside-\(UUID().uuidString).txt", "nothing\n")
        defer { try? FileManager.default.removeItem(at: outside) }
        let excluded = try put(root, "node_modules/dep.txt", "nothing\n")
        let options = FileSearchOptions(root: root, query: "owl")
        let found = try diskCandidates(root, "owl")
        #expect(found.map(\.relativePath) == ["saved.txt"])
        let extra = FileReplace.openTabCandidates([unsaved, onDisk, outside, excluded], options: options, existing: found)
        #expect(extra.map(\.relativePath) == ["draft.txt"])
        let buffers = [unsaved.standardizedFileURL.path: OpenBuffer(text: "owl typed, not saved\n", fileID: DiskStamp.of(unsaved)?.identity)]
        let plan = try FileReplace.plan(ReplaceQuery(query: "owl", template: "OWL"), root: root,
                                        candidates: found + extra, buffers: buffers)
        #expect(Set(plan.files.map(\.relativePath)) == Set(["draft.txt", "saved.txt"]))
        let draft = plan.files.first { $0.relativePath == "draft.txt" }
        #expect(draft?.disk == nil && draft?.edits.count == 1)
        // Without the open tab's file, the match is missed (the bug).
        let before = try FileReplace.plan(ReplaceQuery(query: "owl", template: "OWL"), root: root, candidates: found, buffers: buffers)
        #expect(before.files.map(\.relativePath) == ["saved.txt"])
    }

    /// astra-181: the Include / Exclude filters and .gitignore still apply to open tabs.
    @Test func openTabCandidatesRespectTheSearchFilters() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        let md = try put(root, "a.md", "x\n")
        let txt = try put(root, "b.txt", "x\n")
        let ignored = try put(root, "gen/c.md", "x\n")
        try put(root, ".gitignore", "gen/\n")
        let onlyMD = FileSearchOptions(root: root, query: "owl", include: ["*.md"])
        #expect(FileReplace.openTabCandidates([md, txt], options: onlyMD, existing: []).map(\.relativePath) == ["a.md"])
        let git = FileSearchOptions(root: root, query: "owl", respectGitIgnore: true)
        #expect(FileReplace.openTabCandidates([md, ignored], options: git, existing: []).map(\.relativePath) == ["a.md"])
        let link = root.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: md)
        #expect(FileReplace.openTabCandidates([link], options: onlyMD, existing: []).isEmpty)
    }

    /// astra-518: a file open in a viewer tab is skipped, even when its bytes read as text.
    @Test func filesOpenInAViewerTabAreSkipped() throws {
        let root = try dir()
        defer { try? FileManager.default.removeItem(at: root) }
        // TGA has no signature: its bytes can read as text.
        let tga = try put(root, "pic.tga", "owl image-ish text\n")
        let txt = try put(root, "notes.txt", "owl\n")
        let q = ReplaceQuery(query: "owl", template: "OWL")
        let cands = try diskCandidates(root, "owl")
        #expect(cands.count == 2)
        let plan = try FileReplace.plan(q, root: root, candidates: cands, viewerFiles: [tga])
        #expect(plan.files.map(\.relativePath) == ["notes.txt"])
        #expect(plan.skipped.map { "\($0.relativePath):\($0.reason.rawValue)" } == ["pic.tga:openInViewer"])
        #expect(ReplaceSkip.openInViewer.summary == "open in a viewer tab")
        let store = ReplaceUndoStore(root: root.appendingPathComponent(".undo"))
        let report = FileReplace.apply(plan.files, query: q, root: root, store: store)
        #expect(report.written.map(\.lastPathComponent) == ["notes.txt"])
        #expect(try String(contentsOf: tga, encoding: .utf8) == "owl image-ish text\n")
        #expect(try String(contentsOf: txt, encoding: .utf8) == "OWL\n")
        // A hard link to the viewer file is the same file.
        let hard = root.appendingPathComponent("hard.tga")
        try FileManager.default.linkItem(at: tga, to: hard)
        #expect(FileReplace.isViewerFile(hard, [tga]))
        #expect(!FileReplace.isViewerFile(txt, [tga]))
    }
}
