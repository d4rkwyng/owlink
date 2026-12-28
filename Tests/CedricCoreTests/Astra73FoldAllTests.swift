import Foundation
import Testing
import CedricCore

@Suite(.offPool) struct Astra73FoldAllTests {
    // For 16x the input, linear work costs about 16x and quadratic work about 256x.
    // Time only the operation under test, with a floor for very short runs.
    @Test func foldStateConstructionScales() {
        func cpu(_ count: Int) -> Double {
            let ranges = (0..<count).map { NSRange(location: 3 * $0, length: 2) }
            var state = FoldState()
            let time = Timing.best(of: 3) { state = FoldState(ranges) }
            #expect(state.hidden == ranges)
            return time.cpu
        }
        let small = cpu(256)
        #expect(cpu(4096) <= 64 * max(small, 0.0001))
    }

    @Test func sectionDiscoveryScales() {
        func cpu(_ count: Int) -> Double {
            let text = String(repeating: "[s]\nx=1\n", count: count) as NSString
            let scanner = FoldScanner(language: .ini, text: text, index: LineIndex(text))
            var regions: [FoldRegion] = []
            let time = Timing.best(of: 3) { regions = scanner.allRegions() }
            #expect(regions.count == count)
            return time.cpu
        }
        let small = cpu(512)
        #expect(cpu(8192) <= 64 * max(small, 0.0001))
    }

    @Test func batchPreservesIndividualFoldsAndMergesHiddenRanges() {
        let outer = NSRange(location: 2, length: 8)
        let inner = NSRange(location: 2, length: 3)
        let adjacent = NSRange(location: 10, length: 2)
        var state = FoldState([adjacent, inner, outer, inner, NSRange(location: 1, length: 0)])
        #expect(state.folds == [outer, inner, adjacent])
        #expect(state.hidden == [NSRange(location: 2, length: 10)])
        state.remove(outer)
        #expect(state.hidden == [inner, adjacent])
    }

    @Test func sectionsSkipEmptyBodiesAndTrimBlanksThroughEOF() {
        let text = "[empty]\n[a]\nx=1\n\n[b]\ny=2\n \n" as NSString
        let scanner = FoldScanner(language: .ini, text: text, index: LineIndex(text))
        #expect(scanner.allRegions() == [
            FoldRegion(header: 1, last: 2, depth: 1),
            FoldRegion(header: 4, last: 5, depth: 1)
        ])
        #expect(scanner.region(at: 0) == nil)
        #expect(scanner.region(at: 4) == FoldRegion(header: 4, last: 5))
    }
}
