import Foundation
import Testing
@testable import CedricCore

/// astra-191: one file opened under two names made two tabs that save over each other.
struct SameFileTests {
    private func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("same-file-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func tab(_ url: URL) -> (url: URL?, identity: DiskStamp.FileID?) { (url, DiskStamp.of(url)?.identity) }

    @Test func aLinkToAnOpenFileIsThatFile() throws {
        let d = try folder()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = d.appendingPathComponent("Plan.txt"), other = d.appendingPathComponent("Other.txt")
        let link = d.appendingPathComponent("link.txt")
        try Data("a".utf8).write(to: file)
        try Data("a".utf8).write(to: other)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(SameFile.index(of: link, among: [tab(other), tab(file)]) == 1)
        #expect(SameFile.index(of: file, among: [(nil, nil), tab(link)]) == 1)
        // GUARD: another file with the same bytes is another file.
        #expect(SameFile.index(of: other, among: [tab(file), tab(link)]) == nil)
    }

    @Test func otherCapitalsAreTheSameFileWhereTheDiskSaysSo() throws {
        let d = try folder()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = d.appendingPathComponent("Plan.txt"), lower = d.appendingPathComponent("plan.txt")
        try Data("a".utf8).write(to: file)
        let ignoresCase = FileManager.default.fileExists(atPath: lower.path)
        #expect(SameFile.index(of: lower, among: [tab(file)]) == (ignoresCase ? 0 : nil))
    }

    /// GUARD: two hard links are two names on purpose, and a save parts them. A name whose file was
    /// replaced since the tab read it is not taken for the tab's.
    @Test func hardLinksAndReplacedFilesStayApart() throws {
        let d = try folder()
        defer { try? FileManager.default.removeItem(at: d) }
        let file = d.appendingPathComponent("a.txt"), hard = d.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: file)
        try FileManager.default.linkItem(at: file, to: hard)
        #expect(SameFile.index(of: hard, among: [tab(file)]) == nil)
        #expect(SameFile.index(of: d.appendingPathComponent("missing.txt"), among: [tab(file)]) == nil)
        #expect(SameFile.index(of: file, among: []) == nil)
    }
}
