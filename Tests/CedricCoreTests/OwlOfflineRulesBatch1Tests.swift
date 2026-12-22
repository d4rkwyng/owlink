import Foundation
import Testing
@testable import CedricCore

@Suite struct OwlOfflineRulesBatch1Tests {
    let rules = RulesHintProvider()

    func ctx(_ text: String, language: String = "markdown", file: String? = "notes.md",
             textStart: Int = 0, whole: Bool = true) -> OwlContext {
        OwlContext(fileName: file, language: language, text: text, textStart: textStart,
                   visibleRange: NSRange(location: 0, length: (text as NSString).length),
                   selection: nil, documentID: UUID(), editGeneration: 1, isWholeDocument: whole)
    }

    func apply(_ h: OwlHint, _ text: String) -> String {
        (text as NSString).replacingCharacters(in: h.range!, with: h.replacement!)
    }

    // MARK: 1. Open-file trigger (astra-634) & wider offline window

    @Test @MainActor func openFileBypassesEditQueryInterval() async {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let reg = OwlProviderRegistry()
        reg.register(RulesHintProvider())
        let defaults = UserDefaults(suiteName: "owl-open-test-\(UUID().uuidString)")!
        let coord = OwlCoordinator(registry: reg, defaults: defaults, clock: { now })

        // First document queries at t=0.
        let doc1 = UUID()
        let w1 = OwlContextWindow(text: "{\"a\": 1,}" as NSString, visible: NSRange(location: 0, length: 9),
                                  selection: nil, fileName: "one.json", language: "json", documentID: doc1, editGeneration: 0)
        coord.noteOpen(documentID: doc1)
        #expect(!coord.isDue)
        now = now.addingTimeInterval(coord.openPause + 0.1)
        #expect(coord.isDue)
        let h1 = await coord.queryIfDue(w1, facts: .init(), current: { (9, 0) })
        #expect(h1?.id == RulesHintProvider.jsonInvalidID)

        // Opening a second invalid JSON file 2 s later must NOT wait 30 s.
        now = now.addingTimeInterval(2)
        let doc2 = UUID()
        let w2 = OwlContextWindow(text: "{\"b\": 2,}" as NSString, visible: NSRange(location: 0, length: 9),
                                  selection: nil, fileName: "two.json", language: "json", documentID: doc2, editGeneration: 0)
        coord.noteOpen(documentID: doc2)
        now = now.addingTimeInterval(coord.openPause + 0.1)
        #expect(coord.isDue)
        let h2 = await coord.queryIfDue(w2, facts: .init(), current: { (9, 0) })
        #expect(h2?.id == RulesHintProvider.jsonInvalidID)

        // A normal edit on doc2 still waits for queryInterval (30 s).
        coord.noteActivity()
        now = now.addingTimeInterval(coord.typingPause + 1)
        #expect(!coord.isDue)
        now = now.addingTimeInterval(coord.queryInterval)
        #expect(coord.isDue)

        // Quiet hour still blocks open-file checks.
        let doc3 = UUID()
        coord.quiet(for: 3600)
        coord.noteOpen(documentID: doc3)
        now = now.addingTimeInterval(coord.openPause + 1)
        #expect(!coord.isDue)

        // Closing a document clears its queried state.
        coord.documentClosed(doc2)
    }

    @Test func offlineWindowCoversMediumFilesWhole() {
        // ~16 KB invalid JSON: exceeds 8 KB AI byteCap, fits inside 32 KB offlineByteCap.
        let body = Array(repeating: "  \"key\": \"value\"", count: 900).joined(separator: ",\n")
        let json = "{\n" + body + ",\n}\n"
        let ns = json as NSString
        #expect(ns.length > OwlContextWindow.byteCap)
        #expect(ns.length < OwlContextWindow.offlineByteCap)

        let aiWin = OwlContextWindow(text: ns, visible: NSRange(location: 0, length: 100), selection: nil,
                                     fileName: "config.json", language: "json", documentID: UUID(), editGeneration: 0)
        #expect(!aiWin.isWholeDocument)

        let offWin = OwlContextWindow(text: ns, visible: NSRange(location: 0, length: 100), selection: nil,
                                      fileName: "config.json", language: "json", documentID: UUID(), editGeneration: 0,
                                      cap: OwlContextWindow.offlineByteCap)
        #expect(offWin.isWholeDocument)
        let hints = rules.check(offWin.context, facts: .init(isWholeDocument: offWin.isWholeDocument))
        #expect(hints.contains { $0.id == RulesHintProvider.jsonInvalidID })
    }

    // MARK: 2. Style Check & fence masking in windows (astra-824)

    @Test func styleCheckSkipsCodeInsideOpenFenceWindow() {
        // Window starts inside a fence opened above it; fence closes mid-window, then prose appears.
        let slice = "let very = basically\nlet really = \"past history\"\n```\n\nThis sentence is very clear.\n"
        let c = ctx(slice, language: "markdown", file: "doc.md", textStart: 500, whole: false)
        let facts = OwlDocumentFacts(isWholeDocument: false, styleCheck: StyleCheck.Settings(), openFence: "```")
        let styleHints = rules.check(c, facts: facts).filter { StyleCheck.isStyleHint($0.id) }
        // Only "very" in the prose after the closing fence should be flagged, not "basically" or "past history" inside the fence.
        #expect(styleHints.map(\.id) == ["rules.style.filler:very"])
        if let r = styleHints.first?.range {
            #expect(r.location > (slice as NSString).range(of: "```").location)
        }
    }

    @Test func styleCheckSkipsFrontMatterPrefixInWindow() {
        let slice = "summary: basically very good\n---\n\nWe really need a plan.\n"
        let fmEnd = (slice as NSString).range(of: "---\n").location + 4
        let c = ctx(slice, language: "markdown", file: "post.md", textStart: 40, whole: false)
        let facts = OwlDocumentFacts(isWholeDocument: false, styleCheck: StyleCheck.Settings(), frontMatterPrefix: fmEnd)
        let styleHints = rules.check(c, facts: facts).filter { StyleCheck.isStyleHint($0.id) }
        #expect(styleHints.map(\.id) == ["rules.style.filler:really"])
    }

    @Test func duplicateWordsAndTrailingRespectOpenFenceInWindow() {
        let slice = "the the   \na a   \nb b   \nc c   \nd d   \ne e   \n```\n\nClean prose here.\n"
        let c = ctx(slice, language: "markdown", file: "doc.md", textStart: 200, whole: false)
        let facts = OwlDocumentFacts(isWholeDocument: false, openFence: "```")
        let hints = rules.check(c, facts: facts)
        #expect(!hints.contains { $0.id == RulesHintProvider.duplicateWordID })
        #expect(!hints.contains { $0.id == RulesHintProvider.trailingID })
    }

    // MARK: 3. UTF-8 BOM Fix it (astra-656)

    @Test func utf8BOMEmitsFixHint() {
        let c = ctx("{\"ok\": true}\n", language: "json", file: "a.json")
        let withBOM = rules.check(c, facts: .init(hasUTF8BOM: true))
        let h = withBOM.first { $0.id == RulesHintProvider.utf8BOMID }
        #expect(h != nil)
        #expect(h?.kind == .fix)

        let withoutBOM = rules.check(c, facts: .init(hasUTF8BOM: false))
        #expect(!withoutBOM.contains { $0.id == RulesHintProvider.utf8BOMID })
    }

    // MARK: 4. Undo/reset "Don't show again" (astra-851)

    @Test @MainActor func resetNeverShownRestoresDismissedHints() {
        let defaults = UserDefaults(suiteName: "owl-reset-test-\(UUID().uuidString)")!
        let coord = OwlCoordinator(defaults: defaults)
        coord.automaticSend.setGrammarProseOn { true }
        let docID = UUID()
        let h = OwlHint(id: RulesHintProvider.utf8BOMID, kind: .fix, title: "BOM", source: "rules")
        #expect(coord.isEligible(h, documentID: docID))
        coord.neverShowAgain(h.id)
        coord.neverShowAgain(GrammarMap.globalID)
        #expect(!coord.isEligible(h, documentID: docID))
        #expect(!coord.automaticSend.grammarAllowed())
        #expect(coord.never.count == 2)

        coord.resetNeverShown()
        #expect(coord.never.isEmpty)
        #expect(coord.isEligible(h, documentID: docID))
        #expect(coord.automaticSend.grammarAllowed())
    }

    // MARK: 5. Undefined Markdown reference links

    @Test func undefinedReferenceLinksFlaggedAndDefinedIgnored() {
        let bad = "See [the guide][missing-ref] and [also][defined].\n\n[DEFINED]: https://example.com\n"
        let hints = rules.check(ctx(bad), facts: .init())
        let h = hints.first { $0.id == MarkdownRules.undefinedRefID }
        #expect(h != nil)
        #expect(h?.title.contains("missing-ref") == true)

        // Collapsed reference link [missing][].
        let collapsed = "Read [missing][] for details.\n"
        #expect(rules.check(ctx(collapsed), facts: .init()).contains { $0.id == MarkdownRules.undefinedRefID })

        // Clean: defined refs, footnotes, inline code, fenced code, shortcut brackets.
        let clean = """
        See [Guide][my   guide], [Footnote][^1], `[fake][ref]`, and [TODO].

        ```
        [code][missing]
        ```

        [my guide]: https://example.com
        [^1]: A note.
        """
        #expect(!rules.check(ctx(clean), facts: .init()).contains { $0.id == MarkdownRules.undefinedRefID })
    }

    // MARK: 6. Ragged Markdown tables

    @Test func raggedMarkdownTablesFlaggedAndValidIgnored() {
        let ragged = """
        | Name | Role | Status |
        | --- | --- | --- |
        | Alice | Dev | Active |
        | Bob | QA |
        """
        let hints = rules.check(ctx(ragged), facts: .init())
        let h = hints.first { $0.id == MarkdownRules.raggedTableID }
        #expect(h != nil)
        #expect(h?.title.contains("2 cells instead of 3") == true)

        // Escaped pipes and pipes inside inline code must not cause false positives.
        let valid = """
        | Expr | Meaning |
        | :--- | ---: |
        | `a | b` | bitwise or |
        | x \\| y | escaped pipe |

        ```
        | not | a | table |
        | --- | --- | --- |
        | only | two |
        ```
        """
        #expect(!rules.check(ctx(valid), facts: .init()).contains { $0.id == MarkdownRules.raggedTableID })
    }

    // MARK: 7. Markdown list numbering & mixed bullet markers

    @Test func brokenOrderedListNumberingFixed() throws {
        let md = "1. First\n2. Second\n2. Third\n5. Fourth\n"
        let hints = rules.check(ctx(md), facts: .init())
        let h = try #require(hints.first { $0.id == MarkdownRules.listMarkersID })
        #expect(h.kind == .fix)
        #expect(apply(h, md) == "1. First\n2. Second\n3. Third\n4. Fourth\n")

        // All-1. auto-numbering is valid CommonMark and must NOT be flagged.
        let autoNum = "1. First\n1. Second\n1. Third\n"
        #expect(!rules.check(ctx(autoNum), facts: .init()).contains { $0.id == MarkdownRules.listMarkersID })
    }

    @Test func mixedBulletMarkersFixed() throws {
        let md = "- Apples\n* Oranges\n+ Pears\n"
        let hints = rules.check(ctx(md), facts: .init())
        let h = try #require(hints.first { $0.id == MarkdownRules.listMarkersID })
        #expect(h.kind == .fix)
        #expect(apply(h, md) == "- Apples\n- Oranges\n- Pears\n")

        // Consistent bullets and thematic breaks must NOT be flagged.
        let clean = "- One\n- Two\n\n---\n\n* Alpha\n* Beta\n"
        #expect(!rules.check(ctx(clean), facts: .init()).contains { $0.id == MarkdownRules.listMarkersID })
    }

    // MARK: 8. Unmatched quotes in prose

    @Test func unmatchedQuotesInProseWithZeroFalsePositives() {
        let unclosedStraight = "She said \"hello and walked away.\n"
        #expect(rules.check(ctx(unclosedStraight), facts: .init()).contains { $0.id == ProseRules.unmatchedQuoteID })

        let unclosedCurly = "He replied “we will see tomorrow.\n"
        #expect(rules.check(ctx(unclosedCurly), facts: .init()).contains { $0.id == ProseRules.unmatchedQuoteID })

        // Clean: contractions, possessives, inch marks, balanced quotes, multi-paragraph dialogue, code blocks.
        let clean = """
        Don't worry, it's James' book and the users' settings are on a 13" screen.

        She said "everything works" and smiled.

        “First paragraph of dialogue without a closing quote.

        “Second paragraph closes it properly.”

        ```bash
        echo "unclosed in code
        ```
        """
        #expect(!rules.check(ctx(clean), facts: .init()).contains { $0.id == ProseRules.unmatchedQuoteID })
    }

    // MARK: 9. High-confidence then/than

    @Test func thenThanSlipsFixedWithoutTemporalFalsePositives() throws {
        let md = "This build is faster then the old one, and I would rather then wait.\n"
        let hints = rules.check(ctx(md), facts: .init())
        let h = try #require(hints.first { $0.id == ProseRules.thenThanID })
        #expect(h.kind == .fix)
        #expect(apply(h, md) == "This build is faster than the old one, and I would rather than wait.\n")

        // Temporal "then" must NOT be flagged.
        let temporal = "Life was better then. First we build, then we test. We waited, then left.\n"
        #expect(!rules.check(ctx(temporal), facts: .init()).contains { $0.id == ProseRules.thenThanID })
    }

    // MARK: 10. High-confidence subject-verb

    @Test func subjectVerbSlipsFixedWithoutQuoteFalsePositives() throws {
        let md = "We was ready to ship, and they was happy.\n"
        let hints = rules.check(ctx(md), facts: .init())
        let h = try #require(hints.first { $0.id == ProseRules.subjectVerbID })
        #expect(h.kind == .fix)
        #expect(apply(h, md) == "We were ready to ship, and they were happy.\n")

        // Quoted dialect and valid English must NOT be flagged.
        let clean = "He quoted \"we was there\" verbatim. We were glad, and if it were raining we would stay.\n"
        #expect(!rules.check(ctx(clean), facts: .init()).contains { $0.id == ProseRules.subjectVerbID })
    }
}
