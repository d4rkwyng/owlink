import Foundation
import Testing
@testable import CedricCore

/// Astra round 2, item 23: a numeric `{a..b}` range in an .editorconfig
/// section trapped on Int overflow (`b - a`), so any opened folder's
/// .editorconfig could crash the app. Each overflowing case is its own
/// test: a trap kills the whole test bundle, so run one alone with --filter.
@Suite struct EditorConfigRangeTests {
    @Test func rangeFromIntMinToIntMaxDoesNotTrap() {
        let g = "{-9223372036854775808..9223372036854775807}"
        #expect(!EditorConfig.matches(glob: g, path: "0"))
        #expect(!EditorConfig.matches(glob: g, path: "x"))
    }

    @Test func rangeFromIntMinToZeroDoesNotTrap() {
        #expect(!EditorConfig.matches(glob: "{-9223372036854775808..0}", path: "0"))
    }

    @Test func rangeFromZeroToIntMaxDoesNotTrap() {
        #expect(!EditorConfig.matches(glob: "{0..9223372036854775807}", path: "5"))
    }

    @Test func extremeRangeInAParsedConfigGivesPlainValues() {
        let f = EditorConfig.parse("[{-9223372036854775808..9223372036854775807}]\nindent_size = 3\n[*]\nindent_style = tab\n")
        let v = EditorConfig.values(for: ["a.txt"], configs: [f])
        #expect(v.indentSize == nil && v.indentStyle == .tab)
    }

    @Test func rangesAtTheEdgesOfInt() {
        // A small range that touches Int.max / Int.min still expands.
        let hi = "{9223372036854775806..9223372036854775807}"
        #expect(EditorConfig.matches(glob: hi, path: "9223372036854775806"))
        #expect(EditorConfig.matches(glob: hi, path: "9223372036854775807"))
        #expect(!EditorConfig.matches(glob: hi, path: "9223372036854775805"))
        let lo = "{-9223372036854775808..-9223372036854775807}"
        #expect(EditorConfig.matches(glob: lo, path: "-9223372036854775808"))
        #expect(!EditorConfig.matches(glob: lo, path: "0"))
    }

    @Test func negativeRanges() {
        #expect(EditorConfig.matches(glob: "v{-3..-1}.txt", path: "v-2.txt"))
        #expect(EditorConfig.matches(glob: "v{-3..-1}.txt", path: "v-3.txt"))
        #expect(!EditorConfig.matches(glob: "v{-3..-1}.txt", path: "v0.txt"))
        #expect(EditorConfig.matches(glob: "v{-1..1}.txt", path: "v0.txt"))
    }

    @Test func reversedRangeIsNotARange() {
        #expect(!EditorConfig.matches(glob: "v{5..1}.txt", path: "v3.txt"))
        #expect(!EditorConfig.matches(glob: "{9223372036854775807..-9223372036854775808}", path: "0"))
    }

    @Test func spanLimitIsStillOneThousand() {
        #expect(EditorConfig.matches(glob: "n{0..999}", path: "n999"))
        #expect(!EditorConfig.matches(glob: "n{0..1000}", path: "n5"))
    }
}
