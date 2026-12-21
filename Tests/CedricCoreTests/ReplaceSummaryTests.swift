import Foundation
import Testing
@testable import CedricCore

/// astra-329: the Replace in Files count lines pick the singular for the
/// number each noun counts (matches, files), not for the match count alone.
@Suite struct ReplaceSummaryTests {
    @Test func previewSaysFileForOneFileAndFilesOtherwise() {
        #expect(ReplaceSummary.preview(replacements: 2, files: 1) == "2 replacements in 1 file.")
        #expect(ReplaceSummary.preview(replacements: 1, files: 1) == "1 replacement in 1 file.")
        #expect(ReplaceSummary.preview(replacements: 8, files: 5) == "8 replacements in 5 files.")
        #expect(ReplaceSummary.preview(replacements: 0, files: 0) == "0 replacements in 0 files.")
    }

    @Test func doneSaysFileForOneFileAndFilesOtherwise() {
        #expect(ReplaceSummary.done(matches: 2, files: 1) == "Replaced 2 matches in 1 file.")
        #expect(ReplaceSummary.done(matches: 1, files: 1) == "Replaced 1 match in 1 file.")
        #expect(ReplaceSummary.done(matches: 6, files: 4) == "Replaced 6 matches in 4 files.")
    }
}
