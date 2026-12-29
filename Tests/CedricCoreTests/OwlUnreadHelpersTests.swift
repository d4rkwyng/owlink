import Foundation
import Testing
@testable import CedricCore

/// Pure helpers for an Ask that says it never read the body (cedric-use-21).
/// FIX tests fail until `claimsUnread` and `blockAfter` do the real check.
@Suite struct OwlUnreadHelpersTests {
    @Test func namesSpelledAsInCodeAreSearchedForAlone() {
        func terms(_ q: String, code: Bool = false) -> [String] { OwlAbsence.searchTerms(question: q, code: code) }
        #expect(terms("What does parseLedger return?") == ["parseLedger"])
        #expect(terms("Why is max_retries ignored on failure?") == ["max_retries"])
        #expect(terms("Does LedgerParser close the file?", code: true) == ["LedgerParser"])
        // In prose a brand is not a name to look for alone: the line has to be about the outage too.
        for brand in ["GitHub", "iPhone", "McDonald", "YouTube"] { #expect(terms("Is a \(brand) outage planned?").contains("outage"), "\(brand)") }
        #expect(terms("Does it say \"net income\" or netIncome?") == ["net income"])
    }

    private func snap(_ text: String) -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: text, generation: 1)
    }

    /// FIX: the live answers say the model did not see the body, or cannot tell from the lines it has.
    /// A stub that always returns false fails these. Wording that does not say that stays false.
    @Test func claimsUnreadDetectsTheLiveAnswers_FIX() {
        let live = [
            // qwen3-4b, "Is there a bug in largest()?"
            "its implementation is not shown. I cannot determine if there is a bug.",
            // Apple, the same question.
            "no implementation details are shown beyond the definition. No bug is evident from the visible code.",
            // "Where is the TAX constant used?"
            "The TAX constant is not used in the shown lines (lines 4-6). It may appear elsewhere in the file.",
            // The same denial, cut to the sentence that names the visible code.
            "No bug is evident from the visible code.",
        ]
        for answer in live {
            #expect(OwlAbsence.claimsUnread(answer), "\(answer)")
        }
        let more = [
            "The code isn't shown.",
            "I can't tell whether it is correct.",
            "I cannot tell from what I have.",
            "It is not in the shown lines.",
            "It is not in the visible lines.",
            "It is not in the provided lines.",
            "This is not among the lines read.",
            "The result is not visible.",
            "Nothing is given beyond the definition.",
            "It may appear elsewhere.",
        ]
        for answer in more {
            #expect(OwlAbsence.claimsUnread(answer), "\(answer)")
        }
        for answer in ["The document doesn't mention copper tape.",
                       "largest returns the greatest value (lines 38-44).",
                       "It is shown on line 38.",
                       "I can determine the answer."] {
            #expect(!OwlAbsence.claimsUnread(answer), "\(answer)")
        }
    }

    /// FIX: the lines under a hit, and only those. Empty when the line opens no block.
    /// A stub that always returns [] fails the body cases.
    @Test func blockAfter_FIX() {
        // A def and its body. The blank line after the body is not part of it: the next def is not deeper.
        let fn = "def largest(nums):\n    best = nums[0]\n    for n in nums:\n        if n > best:\n            best = n\n        return best\n\ndef other():\n    pass\n"
        let fnSnap = snap(fn)
        #expect(OwlAbsence.blockAfter(1, in: fnSnap) == [2, 3, 4, 5, 6])
        #expect(fnSnap.substring(fnSnap.lines.contentRange(ofLine: 1)).contains("best = nums[0]"))
        #expect(fnSnap.substring(fnSnap.lines.contentRange(ofLine: 5)).contains("return best"))

        // The body runs to the end of the document, and the text has no trailing newline.
        let tail = "def largest(nums):\n    best = nums[0]\n    for n in nums:\n        if n > best:\n            best = n\n        return best"
        #expect(!tail.hasSuffix("\n"))
        let tailSnap = snap(tail)
        #expect(tailSnap.lineCount == 6)
        #expect(OwlAbsence.blockAfter(1, in: tailSnap) == [2, 3, 4, 5, 6])
        #expect(tailSnap.substring(tailSnap.lines.contentRange(ofLine: 5)).contains("return best"))

        // A blank line inside the body stays when a deeper line follows it.
        let blank = "def f():\n    a = 1\n\n    b = 2\n"
        let blankSnap = snap(blank)
        #expect(blankSnap.substring(blankSnap.lines.contentRange(ofLine: 2)).isEmpty)
        #expect(OwlAbsence.blockAfter(1, in: blankSnap) == [2, 3, 4])

        // A `{` block keeps its closing `}` at the opener's indentation, and a block closed with `end`.
        let brace = "func f() {\n    let x = 1\n    return x\n}\n"
        #expect(OwlAbsence.blockAfter(1, in: snap(brace)) == [2, 3, 4])
        let ended = "block {\n    work\nend\n"
        #expect(OwlAbsence.blockAfter(1, in: snap(ended)) == [2, 3])

        // The cap: a 100-line body stops at maxLines (the default is 24).
        var long = ["def big():"]
        for i in 1...100 { long.append("    x\(i) = \(i)") }
        let longSnap = snap(long.joined(separator: "\n"))
        #expect(OwlAbsence.blockAfter(1, in: longSnap) == Array(2...25))
        #expect(OwlAbsence.blockAfter(1, in: longSnap).count == 24)
        #expect(OwlAbsence.blockAfter(1, in: longSnap, maxLines: 10) == Array(2...11))

        // The next line is not deeper: no block. The last line of a document has nothing under it.
        #expect(OwlAbsence.blockAfter(1, in: snap("TAX = 0.2\nX = 1\n")) == [])
        let last = "def f():\n    return 1"
        let lastSnap = snap(last)
        #expect(lastSnap.lineCount == 2)
        #expect(OwlAbsence.blockAfter(2, in: lastSnap) == [])
        #expect(OwlAbsence.blockAfter(lastSnap.lineCount, in: lastSnap) == [])
    }

    /// The content-word rule, before an ALL-CAPS token can replace it: split on non-alphanumerics,
    /// keep words of length 4 or more that are not stop words, longest three.
    /// "Does the document mention HTTP caching?" → caching (7), HTTP (4). "value"/"does"/"have" are
    /// stop words and MAX is 3 letters, so "What value does MAX_ITEMS have?" → ITEMS.
    private func contentWords(_ question: String) -> [String] {
        let stop: Set<String> = [
            "a", "an", "the", "and", "or", "of", "to", "in", "on", "at", "for", "with", "from", "by", "about", "any", "anything",
            "is", "are", "was", "were", "be", "been", "do", "does", "did", "have", "has", "had", "it", "its", "this", "that",
            "these", "those", "there", "here", "what", "which", "who", "whom", "where", "when", "why", "how", "mention",
            "mentions", "mentioned", "say", "says", "said", "tell", "list", "lists", "include", "includes", "contain", "contains",
            "document", "documents", "file", "files", "text", "notes", "note", "page", "letter", "code", "somewhere", "anywhere",
            "also", "else", "other", "some", "many", "much", "more", "most", "all", "every", "each", "can", "could", "would",
            "should", "will", "you", "your", "please", "show", "find", "search", "look", "see", "explain", "give", "get",
            "yes", "not", "out", "into", "than", "then", "them", "they", "their", "one", "two", "like", "just", "only", "per",
            "section", "line", "lines", "regarding", "related", "info", "information", "details", "detail", "thing", "things",
            "happen", "happens", "happened", "happening", "occur", "occurs", "occurred", "occurring", "exactly", "actually",
            "really", "currently", "specifically", "value", "values", "whose", "during", "after", "before", "doing", "done", "make",
            "made", "know", "want", "need", "told", "ever", "still", "being", "whether",
            "propose", "proposing", "proposed", "proposal", "edit", "edits", "fix", "fixing", "fixed",
        ]
        var words: [String] = []
        for w in question.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            let lower = w.lowercased()
            if lower.count >= 4, !stop.contains(lower), !words.contains(where: { $0.lowercased() == lower }) { words.append(w) }
        }
        return Array(words.sorted { $0.count > $1.count }.prefix(3))
    }

    /// FIX: ALL-CAPS replaces the content words only for a "where is it used" question.
    /// "Where is the TAX constant used?" stays ["TAX"]. A mention question keeps both words.
    @Test func searchTermsAllCapsOnlyForWhereUsed_FIX2() {
        #expect(OwlAbsence.searchTerms(question: "Where is the TAX constant used?") == ["TAX"])
        let http = "Does the document mention HTTP caching?"
        #expect(contentWords(http) == ["caching", "HTTP"])
        #expect(OwlAbsence.searchTerms(question: http) == ["caching", "HTTP"])
        let maxItems = "What value does MAX_ITEMS have?"
        // Whole: "ITEMS" by itself is on no line, because the underscore belongs to the word.
        #expect(OwlAbsence.searchTerms(question: maxItems) == ["MAX_ITEMS"])
    }

    /// GUARD: the where-used question still searches the ALL-CAPS name, not the words around it.
    @Test func whereUsedAllCapsNameStaysTheSearchTerm_GUARD2() {
        #expect(OwlAbsence.searchTerms(question: "Where is the TAX constant used?") == ["TAX"])
    }

    /// FIX: "(N more lines match)" counts only as the last line of the result. A hit that says it
    /// in the middle is just a row. A real tail, or 20 or more rows, is not a complete list.
    @Test func usageCountAnchorsTheTailAndDoesNotClaimACutListIsComplete_FIX2() {
        let embedded = "8| status (3 more lines match) in the log"
        let one = OwlAbsence.usageRetryPrompt(term: "status", result: embedded, rows: 1)
        #expect(one.contains("found 1 matching line"))
        #expect(one.contains("These are all the places it appears"))
        #expect(!one.contains("found 4"))
        #expect(!one.contains("at least"))

        let hits = (1...5).map { "\($0)| TAX = \($0)" }.joined(separator: "\n")
        let tailed = OwlAbsence.usageRetryPrompt(term: "TAX", result: hits + "\n(20 more lines match)", rows: 5)
        #expect(tailed.contains("at least 25 matching lines"))
        #expect(tailed.contains("These are some of the places it appears"))
        #expect(!tailed.contains("all the places"))

        let cap = OwlTools.maxMatches
        #expect(cap == 20)
        let cappedText = (1...cap).map { "\($0)| TAX \($0)" }.joined(separator: "\n")
        let capped = OwlAbsence.usageRetryPrompt(term: "TAX", result: cappedText, rows: cap)
        #expect(capped.contains("at least \(cap) matching lines"))
        #expect(capped.contains("These are some of the places it appears"))
        #expect(!capped.contains("all the places"))
    }

    /// GUARD: one row and no tail still says the list is complete.
    @Test func usageCountOfOneLineStaysComplete_GUARD2() {
        let p = OwlAbsence.usageRetryPrompt(term: "TAX", result: "4| TAX = 0.2", rows: 1)
        #expect(p.contains("found 1 matching line"))
        #expect(p.contains("These are all the places it appears"))
        #expect(!p.contains("at least"))
        #expect(!p.contains("some of the places"))
    }

    /// FIX: a blank stays only together with the deeper line after it, and only when both fit in maxLines.
    /// 22 body lines + blank + deeper line, maxLines 24 → 24 lines, blank and last line included.
    /// 23 body lines + blank + deeper line → the 23 body lines only. No blanks → exactly 24.
    @Test func blockAfterBlankAndNextLineMustBothFit_FIX2() {
        func body(_ n: Int, blank: Bool, deeper: Bool) -> OwlDocumentSnapshot {
            var lines = ["def f():"]
            for i in 1...n { lines.append("    x\(i) = \(i)") }
            if blank { lines.append("") }
            if deeper { lines.append("    deeper = 1") }
            return snap(lines.joined(separator: "\n"))
        }
        let fits = OwlAbsence.blockAfter(1, in: body(22, blank: true, deeper: true), maxLines: 24)
        #expect(fits.count == 24)
        #expect(fits == Array(2...25))
        let blankLine = 1 + 22 + 1
        #expect(fits.contains(blankLine) && fits.contains(blankLine + 1))

        let tight = OwlAbsence.blockAfter(1, in: body(23, blank: true, deeper: true), maxLines: 24)
        #expect(tight.count == 23)
        #expect(tight == Array(2...24))
        #expect(!tight.contains(25) && !tight.contains(26))

        let solid = OwlAbsence.blockAfter(1, in: body(40, blank: false, deeper: false), maxLines: 24)
        #expect(solid.count == 24)
        #expect(solid == Array(2...25))
    }

    /// FIX: "where … called" is a where-used question. "who calls" already was.
    @Test func asksWhereUsedMatchesWhereCalled_FIX2() {
        #expect(OwlAbsence.asksWhereUsed("Where is apply_discount() called?"))
    }

    /// GUARD: a bug question and a mention question are not where-used. "who calls" stays.
    @Test func asksWhereUsedStaysFalseForOtherQuestions_GUARD2() {
        #expect(!OwlAbsence.asksWhereUsed("Is there a bug in largest()?"))
        #expect(!OwlAbsence.asksWhereUsed("Does it mention TAX?"))
        #expect(OwlAbsence.asksWhereUsed("Who calls apply_discount()?"))
    }

    /// FIX (m1): a signature split over several lines keeps its body: the `) -> Int {` line closes the
    /// parameters, it does not end the block.
    @Test func multiLineSignatureKeepsItsBody_FIX() {
        let s = snap("func largest(\n    nums: [Int]\n) -> Int {\n    return nums[0]\n}\nlet x = 1\n")
        #expect(OwlAbsence.blockAfter(1, in: s) == [2, 3, 4, 5])
        // Same shape without a trailing newline on the last line.
        let t = snap("func f(\n    a: Int\n) {\n    print(a)\n}")
        #expect(OwlAbsence.blockAfter(1, in: t) == [2, 3, 4, 5])
    }
}
