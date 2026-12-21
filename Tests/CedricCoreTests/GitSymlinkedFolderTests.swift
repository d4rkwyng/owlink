import Foundation
import Testing
@testable import CedricCore

@Suite struct GitSymlinkedFolderTests {
    private func tempDir() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cedric-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeDotGit(in repo: URL) throws {
        let dotGit = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: dotGit, withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(to: dotGit.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
    }

    private func makeLinkedDocument(in root: URL) throws -> URL {
        let docs = root.appendingPathComponent("repo/docs")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "one\n".write(to: docs.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: docs)
        return link.appendingPathComponent("a.md")
    }

    @Test func aSymlinkedFolderInsideARepositoryFindsTheRepository_FIX() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        try makeDotGit(in: repo)
        let file = try makeLinkedDocument(in: root)
        let loc = try #require(GitLocation.find(for: file))
        #expect(loc.workTree.resolvingSymlinksInPath().path == repo.resolvingSymlinksInPath().path)
    }

    @Test(.offPool) func aRealRepositoryReachedThroughASymlinkProbesAsTracked_FIX() throws {
        guard GitRunner.executable != nil else { return }
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        let file = try makeLinkedDocument(in: root)
        try #require(GitRunner.run(["init", "-q", "-b", "main"], cwd: repo)?.status == 0)
        try #require(GitRunner.run(["add", "docs/a.md"], cwd: repo)?.status == 0)
        try #require(GitRunner.run(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "x"], cwd: repo)?.status == 0)
        let loc = try #require(GitLocation.find(for: file))
        let probe = try #require(GitProbe.probe(file: file, location: loc))
        #expect(probe.blobID != nil)
        #expect(probe.status.untracked == false)
        #expect(probe.relativePath == "docs/a.md")
    }

    @Test func aPlainFolderStillResolvesUnresolved_GUARD() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        try makeDotGit(in: repo)
        let loc = try #require(GitLocation.find(for: repo.appendingPathComponent("a.md")))
        #expect(loc.workTree.path == repo.standardizedFileURL.path)

        let plain = root.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        #expect(GitLocation.find(for: plain.appendingPathComponent("a.md")) == nil)
    }
}
