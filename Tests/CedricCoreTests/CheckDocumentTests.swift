import Foundation
import Testing
@testable import CedricCore

/// Check Document (astra-794, astra-657): OwlChecks findings carry the
/// ranges and replacements the offline panel uses for Show Me, Fix it and
/// Fix All Safe.
@Suite struct CheckDocumentTests {
    func snap(_ text: String, language: String = "markdown", fileName: String = "notes.md",
              facts: OwlDocumentFacts = OwlDocumentFacts(), grammar: [GrammarIssue] = []) -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: text, generation: 1, fileName: fileName, language: language, facts: facts, grammar: grammar)
    }

    @Test func findingsAreSortedByLineAndCarryRanges() {
        let text = "# Notes\n\nSee [setup](#setpu) for details.\n\n### Deep\n\nText here.\n\n## Setup\n\nMore text.\n"
        let r = OwlChecks.run(snap(text))
        #expect(r.findings.count >= 2)
        #expect(r.findings.map(\.line) == r.findings.map(\.line).sorted())
        let anchor = r.findings.first { $0.rule == "md.broken-anchor" }
        #expect(anchor?.line == 3)
        #expect(anchor?.range != nil)
        if let range = anchor?.range {
            let ns = text as NSString
            #expect(NSMaxRange(range) <= ns.length)
            #expect(anchor?.expected == ns.substring(with: range))
        }
    }

    @Test func safeFixesApplyTogetherAndSkipGrammarAndOffers() {
        let text = "alpha   \nbeta\nThe the cat sat.\ngamma   \n"
        let r = OwlChecks.run(snap(text, language: "plain", fileName: "notes.txt"))
        let safe = r.findings.filter(\.safeForAll)
        #expect(!safe.isEmpty)
        let grammar = OwlChecks.Finding(line: 1, rule: "grammar", message: "g", range: NSRange(location: 0, length: 5),
                                        expected: "alpha", replacement: "Alpha", id: "grammar")
        #expect(grammar.canFix)
        #expect(!grammar.safeForAll)
        let offer = OwlChecks.Finding(line: 1, rule: "json-format", message: "format", range: NSRange(location: 0, length: 1),
                                      expected: "a", replacement: "A", id: RulesHintProvider.jsonID)
        #expect(!offer.safeForAll)

        let ns = text as NSString
        let fixes = OwlChecks.planSafeFixes(r.findings + [grammar], in: ns)
        #expect(!fixes.isEmpty)
        #expect(!fixes.contains { $0.replacement == "Alpha" })
        let fixed = OwlChecks.applying(fixes, to: ns)
        #expect(fixed != text)
        let again = OwlChecks.run(snap(fixed, language: "plain", fileName: "notes.txt"))
        #expect(again.findings.filter(\.safeForAll).isEmpty)
    }

    @Test func bomFindingOffersEncodingFixNotATextEdit() {
        var facts = OwlDocumentFacts()
        facts.hasUTF8BOM = true
        let r = OwlChecks.run(snap("Hello.\n", language: "plain", fileName: "notes.txt", facts: facts))
        let bom = r.findings.first { $0.removesBOM }
        #expect(bom != nil)
        #expect(bom?.canFix == true)
        #expect(bom?.safeForAll == true)
        #expect(bom?.line == 1)
        let fixes = OwlChecks.planSafeFixes(r.findings, in: "Hello.\n" as NSString)
        #expect(fixes.isEmpty)
    }

    @Test func staleFindingIsNotApplied() {
        let f = OwlChecks.Finding(line: 1, rule: "duplicate-word", message: "dup",
                                  range: NSRange(location: 0, length: 3), expected: "the", replacement: "", id: "rules.duplicate-word")
        #expect(OwlChecks.stillMatches(f, in: "the cat" as NSString))
        #expect(!OwlChecks.stillMatches(f, in: "The cat" as NSString))
        let planned = OwlChecks.planSafeFixes([f], in: "The cat" as NSString)
        #expect(planned.isEmpty)
    }

    @Test func overlappingSafeFixesKeepTheEarlierOne() {
        let a = OwlChecks.Finding(line: 1, rule: "a", message: "a", range: NSRange(location: 0, length: 4),
                                  expected: "abcd", replacement: "x", id: "rules.a")
        let b = OwlChecks.Finding(line: 1, rule: "b", message: "b", range: NSRange(location: 2, length: 4),
                                  expected: "cdef", replacement: "y", id: "rules.b")
        let planned = OwlChecks.planSafeFixes([a, b], in: "abcdef" as NSString)
        #expect(planned.count == 1)
        #expect(planned.first?.replacement == "x")
        #expect(OwlChecks.applying(planned, to: "abcdef" as NSString) == "xef")
    }

    @Test func cleanDocumentHasNoFindings() {
        let r = OwlChecks.run(snap("# Fine\n\nAll good.\n"))
        #expect(r.findings.isEmpty)
        #expect(OwlChecks.planSafeFixes(r.findings, in: "# Fine\n\nAll good.\n" as NSString).isEmpty)
    }
}
