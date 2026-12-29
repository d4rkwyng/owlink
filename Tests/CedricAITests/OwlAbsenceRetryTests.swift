import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// C029: an Ask answer that says the document doesn't mention something gets
/// one read-only search, and one retry if the search finds a line the model
/// was not shown. The first sample is never changed.
@Suite struct OwlAbsenceRetryTests {
    static let doc: String = {
        var s = "# Garden\n"
        for i in 1...30 { s += "Bed \(i) is watered weekly.\n" }
        s += "Slugs ate the lettuce in May.\nCopper tape helped.\n"
        return s
    }()   // "Copper tape" on line 33

    /// Like `doc`, plus a stray line (32) that shares one word with a question about refunds.
    static let strayDoc: String = {
        var s = "# Garden\n"
        for i in 1...30 { s += "Bed \(i) is watered weekly.\n" }
        s += "Our policy is to water early.\nSlugs ate the lettuce in May.\n"
        return s
    }()
    /// Like `strayDoc`, plus a line (34) that answers a question about the refund policy.
    static let refundDoc = strayDoc + "Refund policy: 30 days with a receipt.\n"

    static func request(_ q: String, tools: Bool = true, visible: Int = 10, doc: String = OwlAbsenceRetryTests.doc) -> OwlChatRequest {
        let ns = doc as NSString
        var end = 0
        for _ in 0..<visible {
            if end >= ns.length { break }
            end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
        }
        let s = OwlDocumentSnapshot(text: doc, generation: 1, visible: NSRange(location: 0, length: end),
                                    fileName: "garden.md", language: "markdown")
        let budget = end >= ns.length ? 5_000 : max(60, end + visible * 3)
        let ctx = OwlChatContext.build(s, scope: .wholeDocument, budget: budget)!
        return OwlChatRequest(question: q, context: ctx, snapshot: s, useTools: tools, prose: true)
    }

    /// Answers the first turn with `first` (no tool call), and later turns with `second`.
    final class Scripted: OwlChatEngine, @unchecked Sendable {
        var title: String { "scripted" }; var scoreKey: String { "scripted" }; var contextBudget = 5_000
        let first: String, second: String
        private(set) var turns: [[OwlChatMessage]] = []
        private(set) var offered: [[String]] = []
        /// Runs after the first answer (a test cancels its own task here).
        var afterFirst: (@Sendable () -> Void)?
        /// Runs as a later turn (the retry) starts, before it answers.
        var beforeLater: (@Sendable () -> Void)?
        init(first: String, second: String = "Yes: line 33 says copper tape helped.") { self.first = first; self.second = second }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns.append(m); offered.append(tools.map(\.name.rawValue))
            if turns.count > 1 { beforeLater?() }
            let a = turns.count == 1 ? first : second
            onText(a)
            if turns.count == 1 { afterFirst?() }
            return .answer(a)
        }
    }

    @Test func detectsAnAnswerThatSaysItIsNotThere() {
        for yes in ["The document doesn't mention copper tape.", "It does not contain any reference to compost.",
                    "There is no mention of aphids.", "I couldn't find anything about that.", "Copper tape is not mentioned.",
                    "There are no entries for Rome."] {
            #expect(OwlAbsence.claimsAbsence(yes), "\(yes)")
        }
        for no in ["It returns nil when there is no '='.", "Copper tape helped against the slugs (line 33).", "Beds are watered weekly.", "The seeds cost 40 euros."] {
            #expect(!OwlAbsence.claimsAbsence(no), "\(no)")
        }
    }

    /// FIX (astra-217): a line only the question named counted as shown, so the search that found it was thrown away.
    @Test func aLineOnlyTheQuestionNamesWasNotShown() async throws {
        let engine = Scripted(first: "The document doesn't mention copper tape.")
        engine.contextBudget = 2_900   // too little room for the line to go with the question
        let q = "Is copper tape mentioned on line 33?"
        let r = try await OwlChatRunner.run(Self.request(q), engine: engine) { _ in }
        #expect(engine.turns.count == 2, "the line was found and sent")
        #expect(engine.turns.last?.last.map { "\($0)".contains("Copper tape helped.") } == true)
        #expect(r.answer.contains("line 33 says copper tape helped"))
        #expect(!r.answer.contains(OwlCitations.flag))
    }

    @Test func searchTermsAreTheQuestionsOwnWords() {
        #expect(OwlAbsence.searchTerms(question: "Do these notes mention copper tape anywhere?") == ["copper", "tape"])
        #expect(OwlAbsence.searchTerms(question: "Does it say \"Rome\" anywhere?") == ["Rome"])
        #expect(OwlAbsence.searchTerms(question: "Is there?").isEmpty)
        #expect(OwlAbsence.pattern(for: []) == nil)
    }

    /// The pattern marks a line only when EVERY term is on it (whole words, a phrase as written).
    @Test func thePatternNeedsEveryTermOnOneLine() throws {
        let p = try #require(OwlAbsence.pattern(for: ["refund", "policy"]))
        let re = try NSRegularExpression(pattern: p, options: [.caseInsensitive])
        func hit(_ line: String) -> Bool { re.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil }
        #expect(hit("Refund policy: 30 days."))
        #expect(hit("Our POLICY on every refund."))
        #expect(!hit("Our policy is to water early."))
        #expect(!hit("A refunded order."))
        // Several lines: only a line holding both counts, and the line's start is the match.
        let doc = "policy only\nrefund only\nrefund and policy\n" as NSString
        let starts = re.matches(in: doc as String, range: NSRange(location: 0, length: doc.length)).map(\.range.location)
        #expect(starts == [doc.range(of: "refund and policy").location])
        let phrase = try #require(OwlAbsence.pattern(for: ["copper tape", "slug"]))
        #expect(phrase.count <= OwlTools.maxRegexLength)
        // Too many long terms for the tool's regex limit: no check, so no retry.
        #expect(OwlAbsence.pattern(for: ["extraordinarily", "uncharacteristically", "disproportionately", "internationalization"]) == nil)
    }

    /// A server log: INFO lines, one ERROR (line 200) that lacks the question's filler word "happened".
    static let logDoc: String = {
        var s = ""
        for i in 1...400 {
            s += i == 200 ? "2026-03-14 09:03:20 ERROR payment-gateway: timeout after 30s while charging order 88231 (retry 3 of 3)\n"
                          : "2026-03-14 09:\(i / 60):\(i % 60) INFO api: request \(1000 + i) handled in \(10 + i % 90) ms\n"
        }
        return s
    }()

    /// cedric-use-01: a question word that is not on the line ("happened") must not decide "not there".
    @Test func fillerWordsAreNotSearchTerms() {
        let q = "What error happened in this log, and for which order?"
        #expect(Set(OwlAbsence.searchTerms(question: q)) == ["error", "order"])
        #expect(OwlAbsence.rankingTerms(question: q) == ["error", "order"])
        #expect(OwlAbsence.rankingTerms(question: "Does it say \"Rome\" anywhere?").isEmpty)
        #expect(OwlAbsence.neededTerms(1) == 1 && OwlAbsence.neededTerms(2) == 2 && OwlAbsence.neededTerms(3) == 2 && OwlAbsence.neededTerms(5) == 3)
    }

    @Test func theLogQuestionFindsTheErrorLineDespiteTheWordHappened() async throws {
        let engine = Scripted(first: "No error happened in the log. There is no mention of an error.",
                              second: "Line 200: the payment-gateway timed out while charging order 88231.")
        let out = try await OwlChatRunner.run(Self.request("What error happened in this log, and for which order?", doc: Self.logDoc), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        guard case .user(let prompt)? = engine.turns[1].last else { Issue.record("no retry prompt"); return }
        #expect(prompt.contains("200| 2026-03-14 09:03:20 ERROR payment-gateway: timeout after 30s while charging order 88231"))
        #expect(out.modelAnswer.contains("88231"))
    }

    /// A word that is nowhere near the line (here "customer") falls back to the lines holding most of the other words.
    @Test func aQuestionWordMissingFromTheLineFallsBackToTheRankedLines() async throws {
        let engine = Scripted(first: "The log doesn't mention any error or customer.", second: "Line 200: a timeout charging order 88231.")
        let out = try await OwlChatRunner.run(Self.request("What error hit which order and which customer?", doc: Self.logDoc), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        guard case .user(let prompt)? = engine.turns[1].last else { Issue.record("no retry prompt"); return }
        #expect(prompt.contains("200| 2026-03-14 09:03:20 ERROR"))
        #expect(prompt.contains("several of"))
        #expect(prompt.contains("keep your answer"))
        // The ranked search is shown to the user and is not one of the model's calls.
        #expect(out.toolCalls == 0)
    }

    /// A fact that is truly not there stays "not in the document", fallback and all.
    @Test func aTrulyAbsentFactStillGivesNotInTheDocument() async throws {
        for (q, said) in [("Does this log mention a disk failure?", "The log doesn't mention a disk failure."),
                          ("What was the temperature in Madrid?", "The document doesn't mention the temperature in Madrid."),
                          ("What is the customer refund policy?", "There is no mention of a refund policy."),
                          ("Which database server crashed during the backup?", "The log does not mention a database crash.")] {
            let engine = Scripted(first: said)
            let out = try await OwlChatRunner.run(Self.request(q, doc: Self.logDoc), engine: engine) { _ in }
            #expect(engine.turns.count == 1, "\(q)")
            #expect(!out.absenceRetried, "\(q)")
            #expect(out.modelAnswer == said, "\(q)")
        }
    }

    /// A bare "No" to a yes/no "does it mention X" question is an absence claim too, so the check runs.
    @Test func aBareNoToAYesNoMentionQuestionIsAnAbsenceClaim() {
        for (q, a) in [("Does this log mention a timeout?", "No"), ("Does this log mention a timeout?", "No."),
                       ("Does it contain a timeout?", "No, it doesn't."), ("Does the file say anything about a timeout?", "It does not."),
                       ("Is there a timeout in this log?", "No"), ("Does this log include a timeout?", "No, it doesn't mention a timeout.")] {
            #expect(OwlAbsence.claimsAbsence(a, question: q), "\(q) / \(a)")
        }
        // Not a claim: a yes, a different kind of question, or a "No" answering a non-yes/no question.
        #expect(!OwlAbsence.claimsAbsence("Yes, line 200.", question: "Does this log mention a timeout?"))
        #expect(!OwlAbsence.claimsAbsence("No", question: "What error happened in this log?"))
        #expect(!OwlAbsence.claimsAbsence("Nothing special.", question: "Does this log mention a timeout?"))
    }

    /// The present fact must not stand as a bare "No"; a really absent one does.
    @Test func aBareNoOnAPresentFactIsRetriedAndOnAnAbsentFactStands() async throws {
        let engine = Scripted(first: "No", second: "Yes: line 200 shows a payment-gateway timeout after 30s.")
        let out = try await OwlChatRunner.run(Self.request("Does this log mention a timeout?", doc: Self.logDoc), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        guard case .user(let prompt)? = engine.turns[1].last else { Issue.record("no retry prompt"); return }
        #expect(prompt.contains("200| 2026-03-14 09:03:20 ERROR payment-gateway: timeout after 30s"))
        #expect(out.modelAnswer.hasPrefix("Yes"))
        for said in ["No", "No, it doesn't.", "It does not."] {
            let e = Scripted(first: said)
            let o = try await OwlChatRunner.run(Self.request("Does this log mention a disk failure?", doc: Self.logDoc), engine: e) { _ in }
            #expect(e.turns.count == 1, "\(said)")
            #expect(!o.absenceRetried, "\(said)")
            #expect(o.modelAnswer == said, "\(said)")
        }
    }

    /// Stray one-word lines (lots of "request" and "handled" in the log) are not evidence for a question that needs two.
    @Test func commonWordsInTheLogAreNotEvidence() throws {
        let s = OwlDocumentSnapshot(text: Self.logDoc, generation: 1, visible: NSRange(location: 0, length: 0), fileName: "server.log", language: "plain")
        #expect(OwlAbsence.rankedSearch(terms: ["request", "invoice"], in: s, budget: 5) == nil)
        let r = try #require(OwlAbsence.rankedSearch(terms: ["error", "order", "customer"], in: s, budget: 5))
        #expect(r.rows == IndexSet(integer: 200))
        // Stems: "charging" and "timeouts" find "charging" / "timeout".
        #expect(OwlAbsence.rankedSearch(terms: ["timeouts", "charged"], in: s, budget: 5)?.rows == IndexSet(integer: 200))
    }

    @Test func theRetryPromptDoesNotCallTheFirstAnswerWrong() {
        let p = OwlAbsence.retryPrompt(terms: ["refund", "policy"], result: "33| Refund policy: 30 days.")
        #expect(p.contains("33| Refund policy: 30 days."))
        #expect(!p.localizedCaseInsensitiveContains("wrong"))
        #expect(p.contains("keep your answer"))
    }

    /// One stray line that shares a single word with the question must not undo a correct "not mentioned".
    @Test func aStrayLineWithOneOfTheWordsKeepsACorrectAbsence() async throws {
        let engine = Scripted(first: "The document doesn't mention a refund policy.")
        let out = try await OwlChatRunner.run(Self.request("Does it mention a refund policy?", doc: Self.strayDoc), engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == "The document doesn't mention a refund policy.")
    }

    /// A real miss still retries, even with the stray line in the document.
    @Test func aLineWithEveryWordStillRetriesDespiteAStrayLine() async throws {
        let engine = Scripted(first: "The document doesn't mention a refund policy.", second: "Yes: line 34 gives a 30 day refund policy.")
        let out = try await OwlChatRunner.run(Self.request("Does it mention a refund policy?", doc: Self.refundDoc), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.absenceRetried)
        guard case .user(let prompt)? = engine.turns[1].last else { Issue.record("no retry prompt"); return }
        #expect(prompt.contains("34| Refund policy: 30 days with a receipt."))
        #expect(!prompt.contains("32| Our policy"))
    }

    /// cedric-use-07: a docker-compose file, 24 lines; `db:` block on lines 14-20, its image on line 15.
    static let composeDoc: String = {
        var s = "version: \"3.9\"\n# Stack for the demo app.\n# Edit with care.\nservices:\n  api:\n    build: ./api\n    ports:\n      - \"8080:80\"\n"
        s += "    image: example/api:4.2\n    restart: always\n    depends_on:\n      - db\n    environment:\n"
        s += "      LOG: info\n  db:\n    image: postgres:16\n    restart: always\n    volumes:\n      - data:/var/lib/postgresql/data\n"
        s += "    environment:\n      POSTGRES_USER: demo\nvolumes:\n  data: {}\n"
        return s
    }()

    /// Guard (cedric-use-07, privacy): a selection Ask whose answer claims absence never runs the block lookup;
    /// no message the engine receives holds a line outside the selection (the db block is outside it).
    @Test func aSelectionAskNeverLooksUpTheBlockOutsideTheSelection() async throws {
        let doc = Self.composeDoc as NSString
        let start = doc.range(of: "  api:").location
        let sel = NSRange(location: start, length: NSMaxRange(doc.range(of: "      LOG: info\n")) - start)
        let s = OwlDocumentSnapshot(text: Self.composeDoc, generation: 1, selection: sel,
                                    visible: NSRange(location: 0, length: doc.length), fileName: "compose.yml", language: "yaml")
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let said = "The selection does not mention the db service or its image."
        #expect(OwlAbsence.claimsAbsence(said, question: "Which image does the db service use?"))
        let engine = Scripted(first: said, second: "The db service uses postgres:16 (line 16).")
        let r = OwlChatRequest(question: "Which image does the db service use?", context: ctx, snapshot: s, useTools: true, prose: true)
        #expect(!r.tools.contains(.searchDocument))
        let out = try await OwlChatRunner.run(r, engine: engine) { _ in }
        #expect(engine.turns.count == 1)
        #expect(!out.absenceRetried)
        #expect(out.modelAnswer == said)
        let all = engine.turns.flatMap { $0 }.map { "\($0)" }.joined(separator: "\n")
        #expect(all.contains("example/api:4.2"))
        #expect(!all.contains("postgres:16") && !all.contains("POSTGRES_USER") && !all.contains("  db:"))
        #expect(!engine.offered.joined().contains("search_document"))
    }

    @Test func aHitOutsideTheShownLinesGetsOneRetryWithoutTools() async throws {
        let engine = Scripted(first: "The document doesn't mention copper tape.")
        let events = Locked<[OwlChatEvent]>([])
        let out = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: engine) { e in events.mutate { $0.append(e) } }
        #expect(engine.turns.count == 2)
        // The first sample is the plain prompt: no hits injected into it.
        #expect(!engine.turns[0].contains { if case .user(let u) = $0 { return u.contains("Copper tape helped.") && u.contains("33|") } else { return false } })
        #expect(engine.offered[1].isEmpty)
        guard case .user(let retryPrompt)? = engine.turns[1].last else { Issue.record("no retry prompt"); return }
        #expect(retryPrompt.contains("33| Copper tape helped."))
        #expect(retryPrompt.contains("The question was: "), "a small model kept its first answer without the question next to the lines")
        #expect(out.modelAnswer == "Yes: line 33 says copper tape helped.")
        // The search is shown to the user, and is not one of the model's calls.
        #expect(events.mutate { $0 }.contains { if case .tool(.searchDocument, _) = $0 { return true } else { return false } })
        #expect(out.toolCalls == 0)
    }

    /// cedric-use-18: a small model repeats the retry's instructions after its answer.
    @Test func theRetrysOwnWordsAreNotPartOfTheAnswer() async throws {
        let echo = "If they answer the question, answer it again using them and cite the line numbers. If they don’t, keep your answer. Don't mention this search."
        let engine = Scripted(first: "The document doesn't mention copper tape.", second: "Yes: line 33 says copper tape helped.\n\n" + echo)
        let out = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: engine) { _ in }
        #expect(out.modelAnswer == "Yes: line 33 says copper tape helped.")
        // Nothing but the echo: the first answer stands.
        let only = Scripted(first: "The document doesn't mention copper tape.", second: echo)
        let kept = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: only) { _ in }
        #expect(kept.modelAnswer == "The document doesn't mention copper tape.")
    }

    /// cedric-use-17: words about the question itself ("quote the sentence") are in no line, and "dog" is on a line as "dogs".
    @Test func questionWordsAndPluralsDoNotHideTheLine() async throws {
        let filler = (1...30).map { "Rule \($0) is reviewed every spring.\n" }.joined()
        let handbook = filler + "Laptops are refunded at most once every 36 months; the refund cap is 350 euros.\n"
            + "Pets stay at home, but guide dogs are welcome.\n"
        for (question, line) in [("Quote the sentence about the laptop refund limit.", 31), ("Which section covers the laptop refund limit?", 31),
                                 ("Can I bring my dog to the office?", 32)] {
            let e = Scripted(first: "The document doesn't mention that.", second: "It does (line \(line)).")
            _ = try await OwlChatRunner.run(Self.request(question, doc: handbook), engine: e) { _ in }
            guard e.turns.count == 2, case .user(let prompt)? = e.turns[1].last else { Issue.record("no retry: \(question)"); continue }
            #expect(prompt.contains("\(line)| "), "\(question)")
        }
        #expect(OwlAbsence.anchorTerms(question: "Can I bring my dog to the office?") == ["dog"])
    }

    @Test func anAnswerWithoutAnEchoIsUntouched() {
        let prompt = OwlAbsence.retryPrompt(terms: ["tape"], result: "33| Copper tape helped.")
        for a in ["  Yes: line 33.\n", "They keep your answer sheets.", ""] { #expect(OwlAbsence.withoutEcho(a, of: prompt) == a) }
        let asked = OwlAbsence.retryPrompt(terms: ["tape"], result: "33| Copper tape helped.", question: "Did the tape help?")
        #expect(OwlAbsence.withoutEcho("The question was: Did the tape help?\nYes (line 33).", of: asked) == "Yes (line 33).")
    }

    /// The first answer already streamed; the owl must not look idle for the whole second turn (review95-04).
    @Test func theRetryAnnouncesThatTheOwlIsThinkingAgain() async throws {
        let engine = Scripted(first: "The document doesn't mention copper tape.")
        let events = Locked<[OwlChatEvent]>([])
        let atRetry = Locked<[OwlChatEvent]?>(nil)
        engine.beforeLater = { atRetry.mutate { $0 = events.mutate { $0 } } }
        _ = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: engine) { e in events.mutate { $0.append(e) } }
        #expect(engine.turns.count == 2)
        let seen = try #require(atRetry.mutate { $0 })
        #expect(seen.last == .phase(.thinking), "the last event before the retry turn: \(String(describing: seen.last))")
        // The run's own opening phase, and the retry's.
        #expect(seen.filter { $0 == .phase(.thinking) }.count == 2)
        // No retry, no second announcement.
        let quiet = Scripted(first: "Copper tape helped (line 33).")
        let other = Locked<[OwlChatEvent]>([])
        _ = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: quiet) { e in other.mutate { $0.append(e) } }
        #expect(other.mutate { $0 }.filter { $0 == .phase(.thinking) }.count == 1)
    }

    @Test func noRetryWhenTheHitWasShownOrThereIsNone() async throws {
        // Line 33 is among the lines shown.
        let seen = Scripted(first: "The document doesn't mention copper tape.")
        let o1 = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?", visible: 40), engine: seen) { _ in }
        #expect(seen.turns.count == 1)
        #expect(o1.modelAnswer == "The document doesn't mention copper tape.")
        // Nothing in the document matches.
        let none = Scripted(first: "The document doesn't mention aphids.")
        _ = try await OwlChatRunner.run(Self.request("Do these notes mention aphids?"), engine: none) { _ in }
        #expect(none.turns.count == 1)
        // An answer that doesn't claim absence is left alone.
        let fine = Scripted(first: "Copper tape helped (line 33).")
        _ = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: fine) { _ in }
        #expect(fine.turns.count == 1)
    }

    @Test func noRetryWithoutSearchTool() async throws {
        let engine = Scripted(first: "The document doesn't mention copper tape.")
        _ = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?", tools: false), engine: engine) { _ in }
        #expect(engine.turns.count == 1)
    }

    @Test func atMostOneRetry() async throws {
        // The retry itself says "not there" again: no third turn.
        let engine = Scripted(first: "The document doesn't mention copper tape.", second: "It still doesn't mention copper tape.")
        let out = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: engine) { _ in }
        #expect(engine.turns.count == 2)
        #expect(out.modelAnswer == "It still doesn't mention copper tape.")
    }

    @Test func aCancelledRunDoesNotRetry() async throws {
        let engine = Scripted(first: "The document doesn't mention copper tape.")
        engine.afterFirst = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: engine) { _ in } }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(engine.turns.count == 1)
    }

    @Test func aSearchOverTheBudgetSkipsTheRetryAndKeepsTheAnswer() async throws {
        let engine = Scripted(first: "The document doesn't mention copper tape.")
        let events = Locked<[OwlChatEvent]>([])
        // A budget already spent: the search stops at its first match.
        let out = try await OwlChatRunner.run(Self.request("Do these notes mention copper tape?"), engine: engine, absenceBudget: -1) { e in
            events.mutate { $0.append(e) }
        }
        #expect(engine.turns.count == 1)
        #expect(out.modelAnswer == "The document doesn't mention copper tape.")
        #expect(!out.absenceRetried)
        // Silent: no "refused" line for a check the user didn't ask for.
        #expect(!events.mutate { $0 }.contains { if case .tool = $0 { return true } else { return false } })
    }

    @Test func theSearchToolHonoursItsBudgetAndCancellation() {
        let snap = OwlDocumentSnapshot(text: Self.doc, generation: 1)
        let call = OwlToolCall(name: "search_document", arguments: .object(["query": .string("Bed"), "regex": .bool(true)]))
        #expect(OwlTools.run(call, on: snap).ok)
        #expect(!OwlTools.run(call, on: snap, searchBudget: -1).ok)
        #expect(!OwlTools.run(call, on: snap, isCancelled: { true }).ok)
    }

    /// Answers "not mentioned", then holds the turn open until released (a slow model).
    final class Held: OwlChatEngine, @unchecked Sendable {
        var title: String { "held" }; var scoreKey: String { "held" }; var contextBudget: Int { 5_000 }
        let turns = Locked(0), answered = Locked(false), release = Locked(false)
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns.mutate { $0 += 1 }
            let a = "The document doesn't mention copper tape."
            onText(a)
            answered.mutate { $0 = true }
            while !release.mutate({ $0 }) { try? await Task.sleep(nanoseconds: 2_000_000); await Task.yield() }
            return .answer(a)
        }
    }

    /// Through the panel's own entry point (OwlAskLifecycle.start, which the panel calls for every
    /// question, quick action and Stop): a new question cancels the first, whose retry never fires.
    @MainActor @Test func aNewQuestionThroughThePanelCancelsTheFirstRunsRetry() async throws {
        let panel = OwlAskCancelTests.Panel()
        let first = Held()
        panel.ask(Self.request("Do these notes mention copper tape?"), engine: first)
        #expect(await eventually { first.answered.mutate({ $0 }) }, "the first run answered and is held open")
        let second = Scripted(first: "Beds are watered weekly.")
        panel.ask(Self.request("What about the beds?"), engine: second)
        first.release.mutate { $0 = true }
        // Both runs are over (the first was cancelled while held, the second answered): only then is "no retry" settled.
        #expect(await eventually { @MainActor in panel.runsEnded == 2 }, "both runs ended")
        #expect(first.turns.mutate { $0 } == 1)           // no retry turn
        #expect(second.turns.count == 1)                   // the new question's own answer, not a retry
        #expect(panel.answers.count == 1 && panel.answers[0].contains("Beds are watered weekly."))
        #expect(panel.errors.isEmpty)                      // the first run's cancellation never reaches the thread
        #expect(panel.life.cancelledCount >= 1)
    }
}
