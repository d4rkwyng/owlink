import Foundation
import Testing
@testable import CedricCore

/// DiskCheck.mayReplace: a save asks only when another version of the text would be lost.
@Suite struct MayReplaceTests {
    private func file(_ bytes: Data) throws -> (URL, DiskStamp) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mayreplace-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("a.txt")
        try bytes.write(to: url)
        var stamp = try #require(DiskStamp.of(url))
        stamp.digest = ContentHasher.digest(of: bytes)
        return (url, stamp)
    }

    @Test func onlyAnotherVersionStopsASave() throws {
        let one = Data("one\n".utf8), mine = Data("mine\n".utf8)
        let (url, known) = try file(one)
        #expect(DiskCheck.mayReplace(known, at: url, with: mine))
        // Put there anew with the same bytes.
        try one.write(to: url, options: .atomic)
        #expect(DiskCheck.mayReplace(known, at: url, with: mine))
        // Already what the save would write.
        try mine.write(to: url, options: .atomic)
        #expect(DiskCheck.mayReplace(known, at: url, with: mine))
        // Another version, longer, then of the very same size.
        try Data("theirs, longer\n".utf8).write(to: url)
        #expect(!DiskCheck.mayReplace(known, at: url, with: mine))
        try Data("two\n".utf8).write(to: url)
        #expect(!DiskCheck.mayReplace(known, at: url, with: mine))
        // Nothing known: the person chose to replace it.
        #expect(DiskCheck.mayReplace(nil, at: url, with: mine))
        // Gone: nothing to lose.
        try FileManager.default.removeItem(at: url)
        #expect(DiskCheck.mayReplace(known, at: url, with: mine))
    }

    /// Without a digest a different file can't be told from the same one: ask.
    @Test func withNoDigestAnotherFileStopsIt() throws {
        let one = Data("one\n".utf8)
        var (url, known) = try file(one)
        known.digest = nil
        try one.write(to: url, options: .atomic)
        #expect(!DiskCheck.mayReplace(known, at: url, with: Data("mine, longer\n".utf8)))
    }
}
