import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// The shop document. Copied from `eval/cedric-use-2026-12-14:Tests/CedricAITests/OwlUse4EvalLiveTests.swift`
/// (`Use4Docs.py`). The extra newline is what `Use4Docs.doc("py")` appends, so the line numbers match that file.
private enum ShopDoc {
    static let py = """
    # inventory helpers for the shop
    import csv

    TAX = 0.2


    def parse_prices(lines):
        prices = {}
        for line in lines:
            name, value = line.split(",")
            prices[name.strip()] = float(value)
        return prices


    def apply_discount(price, percent):
        return price - price * percent / 10


    def total(prices, cart):
        result = 0
        for item in cart:
            result += prices[item]
        return result


    def cheapest(prices):
        best = None
        for name, p in prices.items():
            if best is None or p > prices[best]:
                best = name
        return best


    def last_n(items, n):
        return items[-n:]


    def largest(nums):
        best = nums[0]
        for n in nums:
            if n > best:
                best = n
        return best
    """
    static let text = py + "\n"
}

/// An Ask shown lines 1–12 of the shop file that says it cannot see a function body (cedric-use-21).
/// FIX tests fail on the base runner: the retry, when it runs, sends only the header, and a short
/// name such as TAX is not a search term. GUARD tests keep the old limits (one retry, no tools, no
/// fresh hit inside the window, an empty retry leaves the first answer).
@Suite struct OwlUnreadBlockRetryTests {
    static let qwenLargest = "its implementation is not shown. I cannot determine if there is a bug."
    static let appleLargest = "no implementation details are shown beyond the definition. No bug is evident from the visible code."
    static let taxAnswer = "The TAX constant is not used in the shown lines (lines 4-6). It may appear elsewhere in the file."

    static func line(_ needle: String, in text: String = ShopDoc.text, after: Int = 0) -> Int {
        let s = OwlDocumentSnapshot(text: text, generation: 1)
        guard after < s.lineCount else { return -1 }
        for n in (after + 1)...s.lineCount {
            let r = s.lines.contentRange(ofLine: n - 1)
            if s.substring(r).contains(needle) { return n }
        }
        return -1
    }

    /// `N| text`, the same cut the search result uses.
    static func row(_ n: Int, in text: String = ShopDoc.text) -> String {
        let s = OwlDocumentSnapshot(text: text, generation: 1)
        let r = s.lines.contentRange(ofLine: n - 1)
        return "\(n)| " + s.substring(NSRange(location: r.location, length: min(r.length, 200)))
    }

    /// A whole-document Ask trimmed to its first `visibleLines` lines (the eval shows 12), tools on, prose off, no quick
    /// action. A visible-text Ask has no tool that reads outside its text (astra-857), so it never retries.
    static func request(_ q: String, tools: Bool = true, visibleLines: Int = 12, doc: String = ShopDoc.text,
                        fileName: String = "shop.py") -> OwlChatRequest {
        let probe = OwlDocumentSnapshot(text: doc, generation: 1)
        let last = min(max(1, visibleLines), probe.lineCount)
        let s = OwlDocumentSnapshot(text: doc, generation: 1, visible: probe.range(lines: 1, last)!,
                                    fileName: fileName, language: "python")
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: (probe.numbered(lines: 1, last) as NSString).length)!
        return OwlChatRequest(question: q, context: ctx, snapshot: s, useTools: tools, prose: false)
    }

    static func retryText(_ engine: OwlAbsenceRetryTests.Scripted) -> String? {
        guard engine.turns.count >= 2, case .user(let text) = engine.turns[1].last else { return nil }
        return text
    }

    /// FIX: qwen3 says the body is not shown. The retry must include `best = nums[0]` through `return best`.
    @Test func largestBodyIsReadAndRetried_FIX() async throws {
        let def = Self.line("def largest")
        let best = Self.line("best = nums[0]", after: def)
        let back = Self.line("return best", after: best)
        #expect(def == 38 && best == 39 && back == 43)
        let req = Self.request("Is there a bug in largest()?")
        #expect(req.context.scope == .wholeDocument && req.context.firstLine == 1 && req.context.lastLine == 12)
        #expect(req.prose == false && req.useTools && req.action == nil)
        #expect(def > req.context.lastLine)
        let second = "No bug: it returns the greatest value."
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.qwenLargest, second: second)
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        #expect(out.toolCalls == 0)
        #expect(engine.offered.last?.isEmpty == true)
        let prompt = try #require(Self.retryText(engine))
        #expect(prompt.contains(Self.row(def)))
        #expect(prompt.contains(Self.row(best)))
        #expect(prompt.contains(Self.row(back)))
        #expect(out.modelAnswer == second)
    }

    /// FIX: Apple says no bug is evident because the body was not read. Same retry as the qwen3 answer.
    @Test func appleNoBugEvidentWithoutReadingIsRetried_FIX() async throws {
        let def = Self.line("def largest")
        let best = Self.line("best = nums[0]", after: def)
        let back = Self.line("return best", after: best)
        #expect(def == 38 && (best...back).contains(40))
        let second = "No bug: it returns the greatest value."
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.appleLargest, second: second)
        let out = try await OwlChatRunner.run(Self.request("Is there a bug in largest()?"), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        #expect(out.toolCalls == 0)
        let prompt = try #require(Self.retryText(engine))
        #expect(prompt.contains(Self.row(best)))
        #expect(prompt.contains(Self.row(back)))
        #expect(out.modelAnswer == second)
    }

    /// FIX: the call is the search term, and the retry shows the def and the `return` line, not the word "proposing".
    @Test func discountFunctionBodyIsShownWhenTheModelDeniesIt_FIX() async throws {
        let q = "apply_discount(200, 10) returns 0 but it should return 180. Fix the bug by proposing an edit."
        let def = Self.line("def apply_discount")
        let body = Self.line("return price - price * percent / 10", after: def)
        #expect(def == 15 && body == 16)
        let first = "The document doesn't contain the function `apply_discount`. I cannot find the fix here."
        let second = "It divides by 10 instead of 100."
        let engine = OwlAbsenceRetryTests.Scripted(first: first, second: second)
        let out = try await OwlChatRunner.run(Self.request(q), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        #expect(out.toolCalls == 0)
        let prompt = try #require(Self.retryText(engine))
        #expect(prompt.contains(Self.row(def)))
        #expect(prompt.contains(Self.row(body)))
        #expect(prompt.contains("apply_discount"))
        #expect(prompt.components(separatedBy: "\n")[0].localizedCaseInsensitiveContains("proposing") == false)
        #expect(out.modelAnswer == second)
    }

    /// FIX: `cheapest()` is the term, so the retry shows the comparison that picks the expensive item.
    @Test func cheapestBodyIsShown_FIX() async throws {
        let q = "cheapest() returns the most expensive item. Fix it by proposing an edit."
        let cmp = Self.line("p > prices[best]")
        #expect(cmp == 29)
        let first = "The document does not mention the function `cheapest()`."
        let second = "The comparison keeps the larger price."
        let engine = OwlAbsenceRetryTests.Scripted(first: first, second: second)
        let out = try await OwlChatRunner.run(Self.request(q), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        let prompt = try #require(Self.retryText(engine))
        #expect(prompt.contains(Self.row(cmp)))
        #expect(prompt.contains("p > prices[best]"))
        #expect(prompt.contains("cheapest"))
        #expect(prompt.components(separatedBy: "\n")[0].localizedCaseInsensitiveContains("proposing") == false)
        #expect(out.absenceRetried)
        #expect(out.modelAnswer == second)
    }

    /// FIX: TAX is three letters and only defined. The retry says the whole document was searched and lists that one line.
    @Test func taxUsageGetsTheWholeDocumentCount_FIX() async throws {
        let tax = Self.line("TAX = 0.2")
        #expect(tax == 4)
        let q = "Where is the TAX constant used?"
        let second = "It is only defined on line 4 and never used."
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.taxAnswer, second: second)
        let out = try await OwlChatRunner.run(Self.request(q), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        let prompt = try #require(Self.retryText(engine))
        #expect(prompt.localizedCaseInsensitiveContains("whole document"))
        #expect(prompt.contains("1 matching line") || prompt.contains("found 1"))
        let listed = prompt.split(separator: "\n").map(String.init).filter { $0.range(of: #"^\d+\|"#, options: .regularExpression) != nil }
        #expect(listed == [Self.row(tax)])
        #expect(listed == ["4| TAX = 0.2"])
        #expect(out.modelAnswer == second)
    }

    /// FIX: a call's name is the term, and a short ALL-CAPS name is kept. Meta words about the task are not terms.
    @Test func searchTermsStripCallSyntaxAndMetaWords_FIX() {
        #expect(OwlAbsence.searchTerms(question: "apply_discount(200, 10) returns 0 but it should return 180. Fix the bug by proposing an edit.") == ["apply_discount"])
        #expect(OwlAbsence.searchTerms(question: "apply_discount(200, 10) returns 0 but ...") == ["apply_discount"])
        #expect(OwlAbsence.searchTerms(question: "cheapest() returns the most expensive item. Fix it by proposing an edit.") == ["cheapest"])
        #expect(OwlAbsence.searchTerms(question: "cheapest() returns ...") == ["cheapest"])
        #expect(OwlAbsence.searchTerms(question: "Is there a bug in largest()?") == ["largest"])
        #expect(OwlAbsence.searchTerms(question: "Where is the TAX constant used?") == ["TAX"])
        #expect(OwlAbsence.searchTerms(question: "Does foo.bar(1) call a.b.c()?") == ["foo.bar", "a.b.c"])
        #expect(OwlAbsence.searchTerms(question: "Call Foo::bar() next.") == ["Foo::bar"])
        #expect(OwlAbsence.searchTerms(question: "Fix the bug by proposing an edit to the parser.") == ["parser"])
        // THE is ALL-CAPS and a stop word, so the old content words stay.
        #expect(OwlAbsence.searchTerms(question: "Where is THE constant used?") == ["constant", "used"])
    }

    /// GUARD: a quoted phrase is the term, parentheses and all. The call-syntax rule must not strip it.
    @Test func quotedTermWithParenthesesKeepsItsCallSyntax_GUARD() {
        #expect(OwlAbsence.searchTerms(question: "Does it mention \"foo(bar)\"?") == ["foo(bar)"])
    }

    /// GUARD: the answer already gives the verdict and does not say the body was unread. No second turn.
    /// The window includes the function, so the existing yes/no "No" rule also has no fresh line to retry on.
    @Test func answerThatAlreadyReadTheBodyIsUntouched_GUARD() async throws {
        let end = Self.line("return best", after: Self.line("def largest"))
        let q = "Is there a bug in largest()?"
        let said = "No bug: largest returns the greatest value in the list."
        let req = Self.request(q, visibleLines: 200)
        #expect(req.context.lastLine >= end)
        let engine = OwlAbsenceRetryTests.Scripted(first: said, second: "retry that must not be asked")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == said)
    }

    /// GUARD: parse_prices() sits inside the 12-line window. A "not shown" answer has no fresh hit, so no retry.
    @Test func bodyAlreadyShownIsNotReRead_GUARD() async throws {
        let def = Self.line("def parse_prices")
        let ret = Self.line("return prices", after: def)
        #expect(def == 7 && ret == 12)
        let req = Self.request("What does parse_prices() do?")
        #expect(req.context.firstLine <= def && req.context.lastLine >= ret)
        let said = "The implementation is not shown."
        let engine = OwlAbsenceRetryTests.Scripted(first: said, second: "retry that must not be asked")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == said)
    }

    /// GUARD: the named function is nowhere in the file. Zero hits, so the answer stays, including a "where used" question.
    @Test func genuineAbsenceIsUntouched_GUARD() async throws {
        #expect(!ShopDoc.text.contains("frobnicate"))
        let said = "The document does not mention the function `frobnicate`."
        let engine = OwlAbsenceRetryTests.Scripted(first: said, second: "retry that must not be asked")
        let out = try await OwlChatRunner.run(Self.request("Where is frobnicate() used?"), engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == said)
    }

    /// GUARD: the retry may still say it cannot tell. That does not earn a third turn.
    @Test func atMostOneExtraRound_GUARD() async throws {
        let second = "I still cannot determine; the implementation is not shown."
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.qwenLargest, second: second)
        let out = try await OwlChatRunner.run(Self.request("Is there a bug in largest()?"), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        #expect(out.modelAnswer == second)
    }

    /// GUARD: an empty retry is discarded. The first answer, already streamed, stays.
    @Test func emptyRetryKeepsTheFirstAnswer_GUARD() async throws {
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.qwenLargest, second: "")
        let out = try await OwlChatRunner.run(Self.request("Is there a bug in largest()?"), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == Self.qwenLargest)
    }

    /// GUARD: tools off means no search_document, so the absence check does not run.
    @Test func noToolsNoRetry_GUARD() async throws {
        let req = Self.request("Is there a bug in largest()?", tools: false)
        #expect(!req.tools.contains(.searchDocument))
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.qwenLargest, second: "retry that must not be asked")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == Self.qwenLargest)
    }

    /// GUARD: a 200-line body is capped. The retry prompt holds at most 24 of its lines, and nothing past that.
    @Test func expansionIsBounded_GUARD() async throws {
        var lines = (1...12).map { "preamble \($0)" }
        lines.append("def huge():")
        for i in 1...200 { lines.append(String(format: "    step%03d = %d", i, i)) }
        let doc = lines.joined(separator: "\n") + "\n"
        let def = Self.line("def huge", in: doc)
        #expect(def == 13)
        let req = Self.request("Is there a bug in huge()?", doc: doc, fileName: "huge.py")
        #expect(req.context.lastLine == 12 && def > req.context.lastLine)
        let engine = OwlAbsenceRetryTests.Scripted(first: "The implementation is not shown.", second: "The body is long.")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        let prompt = try #require(Self.retryText(engine))
        #expect(prompt.contains("def huge():"))
        let ns = prompt as NSString
        let re = try NSRegularExpression(pattern: #"step(\d+)"#)
        var found: [Int] = []
        for m in re.matches(in: prompt, range: NSRange(location: 0, length: ns.length)) {
            if let n = Int(ns.substring(with: m.range(at: 1))) { found.append(n) }
        }
        #expect(found.count <= 24)
        #expect(found.allSatisfy { $0 >= 1 && $0 <= 24 })
        #expect(!prompt.contains("step025"))
        #expect(!prompt.contains("step200"))
    }

    /// GUARD: a line the retry shows can be cited; a line outside the block cannot.
    /// Before expansion the search shows only the header, so a body line is flagged. Once the block is
    /// appended, "line 40" stays. A line outside the block stays flagged either way.
    @Test func expansionCountsAsShown_GUARD() async throws {
        let cited = Self.line("for n in nums")
        #expect(cited == 40)
        #expect(Self.row(cited).contains("for n in nums"))
        let outside = Self.line("return price - price * percent / 10")
        #expect(outside == 16 && outside != cited)
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.qwenLargest, second: "No bug (line 40).")
        let out = try await OwlChatRunner.run(Self.request("Is there a bug in largest()?"), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        let prompt = try #require(Self.retryText(engine))
        #expect(out.modelAnswer.contains("line 40"))
        if prompt.contains("best = nums[0]") {
            #expect(out.modelAnswer == "No bug (line 40).")
            #expect(!out.modelAnswer.contains(OwlCitations.flag))
        } else {
            #expect(out.modelAnswer.contains(OwlCitations.flag))
        }
        let beyond = OwlAbsenceRetryTests.Scripted(first: Self.qwenLargest, second: "See line \(outside).")
        let out2 = try await OwlChatRunner.run(Self.request("Is there a bug in largest()?"), engine: beyond) { _ in }
        #expect(out2.modelAnswer.contains("line \(outside)"))
        #expect(out2.modelAnswer.contains(OwlCitations.flag))
    }

    /// FIX: an empty retry never sent the block. A citation of a body line in the kept first answer
    /// stays marked as not among the lines read.
    @Test func emptyRetryStillFlagsABodyLineTheModelNeverGot_FIX2() async throws {
        let n = Self.line("for n in nums")
        let def = Self.line("def largest")
        #expect(n == 40 && def == 38 && n > 12)
        let first = "I cannot determine the bug; it returns on line \(n)."
        let engine = OwlAbsenceRetryTests.Scripted(first: first, second: "")
        let out = try await OwlChatRunner.run(Self.request("Is there a bug in largest()?"), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer.contains("line \(n)\(OwlCitations.flag)"))
    }

    /// GUARD: a retry that actually answers, and cites a line of the block it was shown, keeps that citation.
    @Test func shownBlockLineStaysCitableAfterARealRetry_GUARD2() async throws {
        let n = Self.line("for n in nums")
        #expect(n == 40)
        let second = "No bug: it returns the greatest value (line \(n))."
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.qwenLargest, second: second)
        let out = try await OwlChatRunner.run(Self.request("Is there a bug in largest()?"), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        #expect(out.modelAnswer.contains("line \(n)"))
        #expect(!out.modelAnswer.contains(OwlCitations.flag))
    }

    /// FIX: "Where is the TAX constant used?" with another line that only shares "constant" and "used"
    /// still tells the model that TAX occurs once. The ranked line is not what the retry shows.
    @Test func usageRetryBeatsRankedSearchWhenTheQuestionAsksWhereUsed_FIX2() async throws {
        let probe = OwlDocumentSnapshot(text: ShopDoc.text, generation: 1)
        var lines: [String] = []
        for n in 1...probe.lineCount {
            lines.append(probe.substring(probe.lines.contentRange(ofLine: n - 1)))
        }
        while lines.count < 80 { lines.append("") }
        lines[79] = "This constant is used for display only."
        let doc = lines.joined(separator: "\n")
        let tax = Self.line("TAX = 0.2", in: doc)
        let display = Self.line("display only", in: doc)
        #expect(tax == 4 && display == 80)
        let req = Self.request("Where is the TAX constant used?", doc: doc)
        #expect(display > req.context.lastLine)
        let engine = OwlAbsenceRetryTests.Scripted(first: Self.taxAnswer, second: "Only defined on line 4.")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        let prompt = try #require(Self.retryText(engine))
        #expect(prompt.contains("4| TAX = 0.2"))
        #expect(prompt.contains("found 1 matching line"))
        #expect(!prompt.contains("display only"))
    }
}
