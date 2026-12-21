import Foundation
import Testing
@testable import CedricCore

@Suite struct FoldAllRestorableTests {
    func scanner(_ text: String) -> FoldScanner {
        let ns = text as NSString
        let index = LineIndex(ns)
        let fences = FenceIndex()
        return FoldScanner(language: .markdown, text: ns, index: index,
                           inFence: { fences.isInFence(ns, index: index, line: $0) })
    }

    @Test func foldAllDropsAHeadingRegionRestoreCouldNotReopen_FIX() {
        let md = "# H\n" + String(repeating: "x\n", count: 50_001) + "# I\n"
        let s = scanner(md)
        #expect(s.region(at: 0) == nil)
        for r in s.allRegions() {
            #expect(s.region(at: r.header) != nil)
        }
    }

    @Test func foldAllKeepsRegionsWithinTheLimit_GUARD() {
        let md = "# H\n" + String(repeating: "x\n", count: 100) + "# I\ntext\n"
        let s = scanner(md)
        let all = s.allRegions()
        #expect(all.map(\.header) == [0, 101])
        for r in all {
            #expect(s.region(at: r.header) == FoldRegion(header: r.header, last: r.last))
        }
    }

    @Test func foldAllAndRegionAtAgreeOnASmallerHeadingAfterTheLongOne_GUARD() {
        let bodyLines = 50_001
        let md = "# H\n" + String(repeating: "x\n", count: bodyLines) + "# I\ntext\n## J\ntext\n"
        let s = scanner(md)
        let i = 1 + bodyLines
        let j = i + 2
        let later = s.allRegions().filter { $0.header >= i }
        #expect(later.map(\.header) == [i, j])
        for r in later {
            #expect(s.region(at: r.header) == FoldRegion(header: r.header, last: r.last))
        }
    }
}
