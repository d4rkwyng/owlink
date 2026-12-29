import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// The block expansion of the unread retry (cedric-use-21) may send only lines the Ask's own tools could
/// already return in that same Ask. The allowed set is computed by running the real get_lines tool with the
/// request's own tool set on the same snapshot (g1); a scope without a read tool sends nothing new (g2);
/// the whole-document Ask keeps its short-block behaviour (g3). m2 and m3 are review findings of that round.
@Suite struct OwlUnreadBlockScopeTests {
    typealias Scripted = OwlAbsenceRetryTests.Scripted

    /// 19 filler lines, then `def big():` at line 20 and `bodyLines` long body lines (about 100 bytes each).
    static func bigDoc(bodyLines: Int = 30) -> String {
        var lines = (1...19).map { "filler line \($0)" }
        lines.append("def big():")
        for i in 1...bodyLines { lines.append("    value_\(String(format: "%02d", i)) = " + String(repeating: "x", count: 80)) }
        return lines.joined(separator: "\n") + "\n"
    }

    static func request(_ q: String, doc: String, scope: OwlChatScope, firstLines: Int = 12, budget: Int = 6000) throws -> OwlChatRequest {
        let probe = OwlDocumentSnapshot(text: doc, generation: 1)
        let head = probe.range(lines: 1, min(firstLines, probe.lineCount))!
        let sel = scope == .selection ? head : NSRange(location: 0, length: 0)
        let s = OwlDocumentSnapshot(text: doc, generation: 1, selection: sel, visible: head, fileName: "big.py", language: "python")
        // A whole-document Ask is trimmed to the first lines, so the hit lies outside what was shown.
        let shown = (probe.numbered(lines: 1, min(firstLines, probe.countedLines)) as NSString).length
        let ctx = try #require(OwlChatContext.build(s, scope: scope, budget: scope == .wholeDocument ? min(shown, budget) : budget))
        return OwlChatRequest(question: q, context: ctx, snapshot: s, useTools: true, prose: false)
    }

    /// The numbers of the "N| " rows in a prompt.
    static func rows(in text: String) -> [Int] {
        text.split(separator: "\n").compactMap { l in
            guard let bar = l.firstIndex(of: "|"), let n = Int(l[..<bar]) else { return nil }
            return n
        }
    }

    /// What this request's own tools could return for the block under `hit`: the lines a get_lines call
    /// from the line after the hit returns (empty without get_lines in the request's tool set).
    static func allowedBlock(_ req: OwlChatRequest, hit: Int) -> Set<Int> {
        let call = OwlToolCall(id: "t", name: "get_lines", arguments: .object(["start": .number(Double(hit + 1)), "end": .number(Double(hit + 24))]))
        let r = OwlTools.run(call, on: req.snapshot, allowed: Set(req.tools))
        guard r.ok, let l = r.lines else { return [] }
        return Set(l)
    }

    static let said = "The implementation is not shown."

    /// g1: in every scope, the lines the retry sends under the hit are inside what get_lines would return.
    @Test func retrySendsOnlyLinesTheScopesToolsCouldReturn_GUARD() async throws {
        let doc = Self.bigDoc()
        for scope in OwlChatScope.allCases {
            // A whole-document context is trimmed (budget 300), so the hit at line 20 is outside it.
            let req = try Self.request("Is there a bug in big()?", doc: doc, scope: scope, budget: scope == .wholeDocument ? 300 : 6000)
            #expect(req.context.lastLine < 20, "\(scope)")
            let allowed = Self.allowedBlock(req, hit: 20)
            let engine = Scripted(first: Self.said, second: "It sets values.")
            _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
            if engine.turns.count < 2 {
                // No retry at all sends nothing: only legal when the scope offers no search/read tool.
                #expect(!req.tools.contains(.searchDocument), "\(scope)")
                continue
            }
            guard case .user(let prompt) = engine.turns[1].last else { Issue.record("no retry prompt in \(scope)"); continue }
            let body = Set(Self.rows(in: prompt)).subtracting([20])
            #expect(body.isSubset(of: allowed), "\(scope): sent \(body.sorted()) allowed \(allowed.sorted())")
            #expect(!allowed.isEmpty || body.isEmpty, "\(scope)")
        }
    }

    /// "What does parseLedger return?" got "there is no such function": its definition doesn't say "return", so no line
    /// held both words. A name spelled as in code is searched for by itself.
    @Test func aCodeNameIsFoundWithoutTheQuestionsOtherWords() async throws {
        let doc = (1...40).map { "def step_\($0)(row):\n    return row[\($0)]\n" }.joined(separator: "\n")
            + "\ndef parseLedger(path):\n    with open(path) as f:\n        return list(csv.reader(f))\n"
        let req = try Self.request("What does parseLedger return?", doc: doc, scope: .wholeDocument)
        let engine = Scripted(first: "The document does not define parseLedger.", second: "It returns a list of rows.")
        let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        guard case .user(let prompt)? = engine.turns.last?.last else { Issue.record("no second look"); return }
        #expect(prompt.contains("def parseLedger(path):") && prompt.contains("return list(csv.reader(f))"))
        #expect(!prompt.contains("def step_40"))
        #expect(o.answer.contains("list of rows"))
    }

    /// g1 (teeth): a long body is cut at what one get_lines call returns (1500 bytes), not at 24 lines of 200 characters.
    @Test func longBodyStopsWhereGetLinesStops_FIX() async throws {
        let req = try Self.request("Is there a bug in big()?", doc: Self.bigDoc(), scope: .wholeDocument)
        let allowed = Self.allowedBlock(req, hit: 20)
        #expect(allowed.count > 5 && allowed.count < 24)
        let engine = Scripted(first: Self.said, second: "It sets values.")
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        guard case .user(let prompt) = engine.turns[1].last else { Issue.record("no retry"); return }
        let body = Set(Self.rows(in: prompt)).subtracting([20])
        #expect(!body.isEmpty)
        #expect(body.isSubset(of: allowed), "sent \(body.sorted()) allowed \(allowed.sorted())")
    }

    /// g2: a selection Ask sends nothing new: no retry, the selected lines only.
    @Test func selectionAskSendsNothingNew_GUARD() async throws {
        let req = try Self.request("Is there a bug in big()?", doc: Self.bigDoc(), scope: .selection)
        #expect(!req.tools.contains(.searchDocument) && !req.tools.contains(.getLines))
        let engine = Scripted(first: Self.said, second: "It sets values.")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        let all = engine.turns.flatMap { $0 }.map { "\($0)" }.joined(separator: "\n")
        #expect(!all.contains("value_01"))
    }

    /// g2: neither does a visible-text Ask, which reads nothing outside the visible lines (astra-857).
    @Test func visibleAskSendsNothingNew_GUARD() async throws {
        let req = try Self.request("Is there a bug in big()?", doc: Self.bigDoc(), scope: .visible)
        #expect(!req.tools.contains(.searchDocument) && !req.tools.contains(.getLines))
        let engine = Scripted(first: Self.said, second: "It sets values.")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        let all = engine.turns.flatMap { $0 }.map { "\($0)" }.joined(separator: "\n")
        #expect(!all.contains("def big():") && !all.contains("value_01"))
    }

    /// g3: the whole-document Ask with a short block behaves as before: header and the whole body.
    @Test func wholeDocumentShortBlockUnchanged_GUARD() async throws {
        var lines = (1...60).map { "filler line \($0)" }
        lines[49] = "def small():"
        lines.insert(contentsOf: ["    a = 1", "    b = 2", "    return a + b"], at: 50)
        let doc = lines.joined(separator: "\n") + "\n"
        let req = try Self.request("Is there a bug in small()?", doc: doc, scope: .wholeDocument, firstLines: 10, budget: 300)
        #expect(req.context.lastLine < 50)
        let engine = Scripted(first: Self.said, second: "No bug.")
        let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(out.absenceRetried)
        guard case .user(let prompt) = engine.turns[1].last else { Issue.record("no retry"); return }
        #expect(Self.rows(in: prompt) == [50, 51, 52, 53])
    }

    /// m2: a hit whose lines are all skipped (already listed as search rows) does not use up the 3-hit cap.
    @Test func skippedHitsDoNotBurnTheHitCap_FIX() async throws {
        var lines = (1...19).map { "filler line \($0)" }
        lines += ["def a(total):", "    total += 1", "def b(total):", "    total += 2", "def c(total):", "    total += 3", "def d(total):", "    x = 1"]
        let doc = lines.joined(separator: "\n") + "\n"
        let req = try Self.request("Is there a bug in total()?", doc: doc, scope: .wholeDocument)
        let engine = Scripted(first: Self.said, second: "No bug.")
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        guard engine.turns.count == 2, case .user(let prompt) = engine.turns[1].last else { Issue.record("no retry"); return }
        #expect(Self.rows(in: prompt).contains(27), "rows \(Self.rows(in: prompt))")
    }

    /// m3: rows the 1500-byte cap cut from the search text are not "listed": the where-used prompt says
    /// some of the places, not all of them.
    @Test func capCutRowsAreNotCountedAsListed_FIX() async throws {
        // Ten hits of 184 bytes: the search text keeps the first seven (all on screen), the cap cuts rows 8-10.
        var lines: [String] = []
        for i in 1...10 { lines.append("TAX " + String(repeating: String(i % 10), count: 180)) }
        let doc = lines.joined(separator: "\n") + "\n"
        let req = try Self.request("Where is the TAX constant used?", doc: doc, scope: .wholeDocument, firstLines: 7)
        let engine = Scripted(first: "The TAX constant is not used in the shown lines.", second: "Many places.")
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        guard engine.turns.count == 2, case .user(let prompt) = engine.turns[1].last else { Issue.record("no retry"); return }
        let listed = Self.rows(in: prompt)
        #expect(listed.count < 10, "listed \(listed)")
        #expect(prompt.contains("some of the places"), "\(prompt.prefix(200))")
        #expect(!prompt.contains("all the places"))
        #expect(prompt.contains("at least 10"))
    }

    /// m3 (block path): a body line that is also a search hit but was cut by the cap is still sent with its block.
    @Test func capCutBodyHitIsSentUnderItsHeader_FIX() async throws {
        var lines = (1...19).map { "filler line \($0)" }
        lines.append("def handler():  # " + String(repeating: "h", count: 120))
        for i in 1...12 { lines.append("    handler_\(i) = " + String(repeating: "y", count: 120)) }
        let doc = lines.joined(separator: "\n") + "\n"
        let req = try Self.request("Is there a bug in handler?", doc: doc, scope: .wholeDocument)
        let engine = Scripted(first: Self.said, second: "No bug.")
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        guard engine.turns.count == 2, case .user(let prompt) = engine.turns[1].last else { Issue.record("no retry"); return }
        // The search result (1500 bytes) cannot list all 13 hits; the block shows the rest, within get_lines' own limit.
        let sent = Set(Self.rows(in: prompt))
        let allowed = Self.allowedBlock(req, hit: 20).union([20])
        #expect(sent.isSubset(of: allowed.union(sent.filter { $0 <= 20 })), "sent \(sent.sorted())")
        #expect(sent.contains(21) && sent.contains(25), "sent \(sent.sorted())")
    }

    /// A model the tool gate refuses gets `useTools: false` from the panel (OwlChatPanel `useTools(engine)`): its Ask offers
    /// neither search_document nor get_lines (only describe_image with a picture), so an unread claim is never retried
    /// and no body line is sent, in any scope, with or without an image source.
    @Test func toolGateOffSendsNoExpansion_GUARD() async throws {
        let doc = Self.bigDoc()
        for scope in OwlChatScope.allCases {
            for withImage in [false, true] {
                let base = try Self.request("Is there a bug in big()?", doc: doc, scope: scope, budget: scope == .wholeDocument ? 300 : 6000)
                let req = OwlChatRequest(question: base.question, context: base.context, snapshot: base.snapshot, useTools: false, prose: false,
                                         imageSource: withImage ? OwlRasterImageSource(data: Data()) : nil)
                let label = "\(scope) image=\(withImage)"
                #expect(!req.tools.contains(.searchDocument) && !req.tools.contains(.getLines), "\(label)")
                let engine = Scripted(first: Self.said, second: "It sets values.")
                let out = try await OwlChatRunner.run(req, engine: engine) { _ in }
                #expect(engine.turns.count == 1, "\(label)")
                #expect(!out.absenceRetried, "\(label)")
                let all = engine.turns.flatMap { $0 }.map { "\($0)" }.joined(separator: "\n")
                // A whole-document first prompt already carries its own "lines that match the question's words" seed
                // (not part of the retry); the other scopes hold nothing from outside their text.
                if scope != .wholeDocument { #expect(!all.contains("value_01"), "\(label)") }
            }
        }
    }
}
