import Foundation
import Testing
@testable import CedricCore

@Suite struct RecentTitlesTests {
    private func titles(_ paths: String...) -> [String] { RecentTitles.titles(paths.map { URL(fileURLWithPath: $0) }) }

    @Test func aNameAloneStaysAsItIs() {
        #expect(titles("/a/one.txt", "/b/two.txt") == ["one.txt", "two.txt"])
        #expect(titles() == [])
        #expect(titles("/a/one.txt", "/a/one.txt") == ["one.txt", "one.txt"])
    }

    @Test func filesOfOneNameGetTheirFolders() {
        #expect(titles("/w/app/README.md", "/w/site/README.md", "/w/x.md") == ["README.md — app", "README.md — site", "x.md"])
        #expect(titles("/w/app/docs/README.md", "/w/site/docs/README.md") == ["README.md — app/docs", "README.md — site/docs"])
        // One path is the end of the other, and a file at the top of the disk.
        #expect(titles("/docs/README.md", "/w/docs/README.md") == ["README.md — docs", "README.md — w/docs"])
        #expect(Set(titles("/README.md", "/w/README.md")).count == 2)
    }
}
