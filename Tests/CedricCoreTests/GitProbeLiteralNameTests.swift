import Foundation
import Testing
@testable import CedricCore

@Suite struct GitProbeLiteralNameTests {
    func tempDir() throws -> URL {
        let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cedric-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func commit(_ name: String, in repo: URL) throws {
        try #require(GitRunner.run(["--literal-pathspecs", "add", "--", name], cwd: repo)?.status == 0)
        try #require(GitRunner.run(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "x"], cwd: repo)?.status == 0)
    }

    func setUpRepository(in repo: URL) throws {
        try #require(GitRunner.run(["init", "-q", "-b", "main"], cwd: repo)?.status == 0)
        try Data("tracked\n".utf8).write(to: repo.appendingPathComponent("a.md"))
        try commit("a.md", in: repo)
    }

    @Test(.offPool) func anUntrackedFileNamedWithAStarIsUntracked_FIX() throws {
        guard GitRunner.executable != nil else { return }
        let repo = try tempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try setUpRepository(in: repo)
        // A glob would also match an ignored file on the second ls-files call.
        try Data("ignored.md\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try Data("ignored\n".utf8).write(to: repo.appendingPathComponent("ignored.md"))
        let file = repo.appendingPathComponent("*.md")
        try #require(FileManager.default.createFile(atPath: file.path, contents: Data("new\n".utf8)))
        let location = try #require(GitLocation.find(for: file))
        let probe = GitProbe.probe(file: file, location: location)
        #expect(probe?.status.untracked == true)
        #expect(probe?.base == nil)
    }

    @Test(.offPool) func anUntrackedFileNamedWithBracketsIsUntracked_FIX() throws {
        guard GitRunner.executable != nil else { return }
        let repo = try tempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try setUpRepository(in: repo)
        let file = repo.appendingPathComponent("[a].md")
        try #require(FileManager.default.createFile(atPath: file.path, contents: Data("new\n".utf8)))
        let location = try #require(GitLocation.find(for: file))
        let probe = GitProbe.probe(file: file, location: location)
        #expect(probe?.status.untracked == true)
        #expect(probe?.base == nil)
    }

    @Test(.offPool) func aTrackedFileWithGlobCharactersInItsNameIsStillTracked_GUARD() throws {
        guard GitRunner.executable != nil else { return }
        let repo = try tempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try setUpRepository(in: repo)
        let file = repo.appendingPathComponent("x[1].md")
        let bytes = Data("committed\n".utf8)
        try bytes.write(to: file)
        try commit(file.lastPathComponent, in: repo)
        let location = try #require(GitLocation.find(for: file))
        let probe = GitProbe.probe(file: file, location: location)
        #expect(probe?.status.untracked == false)
        #expect(probe?.blobID != nil)
        #expect(probe?.base == bytes)
    }
}
