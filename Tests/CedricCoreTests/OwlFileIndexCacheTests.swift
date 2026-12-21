import Foundation
import Testing
@testable import CedricCore

/// astra-740: the nearest-file index is kept between queries, but only for the same listing. A rename in the
/// middle of the list (first, last and count unchanged) must not keep offering the old name.
@Suite struct OwlFileIndexCacheTests {
    @Test func renamingAMiddleFileRebuildsTheIndex() {
        let cache = MarkdownRules.FileIndexCache()
        let probe = UUID()
        let before = cache.index(probe, ["a.md", "guide.md", "z.md"])
        #expect(before.map(\.path) == ["a.md", "guide.md", "z.md"])
        let after = cache.index(probe, ["a.md", "manual.md", "z.md"])
        #expect(after.map(\.path) == ["a.md", "manual.md", "z.md"], "stale index: \(after.map(\.path))")
        #expect(MarkdownRules.nearestFile("manual.mdx", index: after) == "manual.md", "the renamed file is what is offered")
    }

    @Test func theSameListingKeepsTheIndexAndAnotherFolderDoesNot() {
        let cache = MarkdownRules.FileIndexCache()
        let probe = UUID()
        let files = ["a.md", "b.md", "c.md"]
        _ = cache.index(probe, files)
        #expect(cache.index(probe, files).map(\.path) == files)
        #expect(cache.index(UUID(), ["x.md"]).map(\.path) == ["x.md"])
    }
}
