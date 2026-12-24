import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// 0.7.3 privacy batch B: astra-660, astra-661, studio-03. Text that the secret rule flags
/// (tokens, keys) is replaced with a placeholder before any request body to an AI server is
/// built, and an answer that echoes one shows a placeholder. Every token here is synthetic
/// and built in pieces, so no scanner takes this file for a leak. The checks use the planted
/// strings themselves, not the rule's own patterns.
@Suite(.timely, .userAsked) struct SecretMaskSendTests {
    // MARK: Fixture

    static let github = "gh" + "p_" + String(repeating: "aB3dE", count: 8)
    static let aws = "AK" + "IA" + "IOSFODNN7EXAMPLE"
    static let pemBegin = "-----" + "BEGIN RSA PRIVATE" + " KEY-----"
    static let pemBody = "MIIEowIBAAKCAQEAfakefakefakefakefake"
    static let pemEnd = "-----" + "END RSA PRIVATE" + " KEY-----"
    /// Shapes that look like secrets but are not: too short.
    static let nearMisses = ["gh" + "p_tooshort", "AK" + "IA" + "SHORT"]
    static let planted = [github, aws, pemBody]
    static let find = "a mistake near the end"

    static var doc: String {
        [
            "Deployment notes for the team.",
            "The shared token is \(github) and it was pasted here by mistake.",
            "Cloud key for the batch job: \(aws)",
            pemBegin, pemBody, pemEnd,
            "Reference ids \(nearMisses[0]) and \(nearMisses[1]) stay as written.",
            "This are a sentence with \(find) of the notes.",
            "",
        ].joined(separator: "\n")
    }

    static var findLine: Int { doc.components(separatedBy: "\n").firstIndex { $0.contains(find) }! + 1 }

    private func client(_ server: StubServer) -> LocalModelClient {
        LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
    }

    private func bodies(_ server: StubServer) -> [String] {
        server.recorded.filter { $0.path == "/v1/chat/completions" }.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
    }

    private func leaks(_ body: String) -> [String] {
        // A JSON body may escape "/" and the like; the planted strings have none.
        Self.planted.filter { body.contains($0) } + (body.contains("PRIVATE" + " KEY") ? ["private key header"] : [])
    }

    private func context(_ text: String) -> OwlContext {
        OwlContext(fileName: "notes.md", language: "markdown", text: text, textStart: 0,
                   visibleRange: NSRange(location: 0, length: (text as NSString).length), selection: nil,
                   documentID: UUID(), editGeneration: 1, isWholeDocument: true)
    }

    private func hintAnswer() -> String {
        let hint: [String: Any] = ["kind": "tip", "category": "other", "title": "Check the wording", "detail": "This reads oddly.",
                                   "line": Self.findLine, "find": Self.find, "replacement": "", "confidence": 0.9]
        let data = try! JSONSerialization.data(withJSONObject: ["hints": [hint]])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: astra-660: automatic hints and AI grammar

    /// FIX: the hint request body holds no planted secret.
    @Test(.timeLimit(.minutes(2))) func theHintRequestHoldsNoPlantedSecret() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion(hintAnswer()))
        let provider = LocalModelHintProvider(client: client(server), model: "qwen2.5-coder-1.5b-instruct")
        _ = try await provider.requestHints(for: context(Self.doc))
        let sent = bodies(server)
        #expect(sent.count == 1)
        for b in sent { #expect(leaks(b).isEmpty, "the hint body sent: \(leaks(b))") }
    }

    /// GUARD: ordinary text and the near misses go out as written, and the hint still lands on
    /// the right text of the original document (the placeholder changed the text's length).
    @Test(.timeLimit(.minutes(2))) func aHintNearAMaskedTokenLandsOnTheOriginalText() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion(hintAnswer()))
        let provider = LocalModelHintProvider(client: client(server), model: "qwen2.5-coder-1.5b-instruct")
        let hints = try await provider.requestHints(for: context(Self.doc))
        let body = try #require(bodies(server).first)
        for s in Self.nearMisses + ["Deployment notes for the team.", "This are a sentence with"] {
            #expect(body.contains(s), "left as written: \(s)")
        }
        let hint = try #require(hints.first)
        let range = try #require(hint.range)
        #expect((Self.doc as NSString).substring(with: range) == Self.find)
    }

    /// GUARD: a private key with no END line, in each way it can be written down: none of its lines is in the body of a
    /// hint, a grammar pass or an Ask, where the lines may also be numbered.
    @Test(.timeLimit(.minutes(2))) func noLineOfACutKeyIsSent() async throws {
        let long = "Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4", last = "Qx7Zk9aB=="
        let plain = [Self.pemBegin, Self.pemBody, long, last]
        let encrypted = [Self.pemBegin, "Proc-Type: 4,ENCRYPTED", "DEK-Info: AES-128-CBC,0123ABCD", "", Self.pemBody, long, last]
        let gaps = [Self.pemBegin, "", Self.pemBody, "", long, "", last]
        let forms: [(String) -> String] = [{ $0 }, { "    " + $0 }, { "> " + $0 }, { "# " + $0 }, { "\"" + $0 + "\\n\" +" }, { $0 + "\r" }]
        for (f, form) in forms.enumerated() {
            for (n, layout) in [plain, encrypted, gaps].enumerated() {
                let text = "Notes for the team about the key.\n" + layout.map(form).joined(separator: "\n") + "\nThat was the key, I think.\n"
                let server = StubServer()
                server.json("/v1/chat/completions", chatCompletion(#"{"hints":[]}"#))
                _ = try await LocalModelHintProvider(client: client(server), model: "m").requestHints(for: context(text))
                let engine = ServerChatEngine(client: client(server), model: "m", kind: .lmStudio)
                _ = try? await AIGrammar.check(text, engine: engine)
                let s = OwlDocumentSnapshot(text: text, generation: 1, fileName: "notes.md", language: "markdown")
                let ctx = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 20_000))
                _ = try? await OwlChatRunner.run(OwlChatRequest(question: "Is this safe?", context: ctx, snapshot: s, useTools: false, prose: true),
                                                 engine: engine) { _ in }
                let sent = bodies(server)
                #expect(sent.count >= 3)
                for b in sent {
                    for l in [Self.pemBody, long, last, "0123ABCD"] { #expect(!b.contains(l), "form \(f), layout \(n): \(b)") }
                    #expect(b.contains("That was the key, I think."), "form \(f), layout \(n): \(b)")
                }
                #expect(sent.contains { $0.contains("Is this safe?") })
            }
        }
    }

    /// FIX: the grammar request body holds no planted secret.
    @Test(.timeLimit(.minutes(2))) func theGrammarRequestHoldsNoPlantedSecret() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion(#"{"issues":[{"find":"This are","replacement":"This is","why":"agreement"}]}"#))
        let engine = ServerChatEngine(client: client(server), model: "m", kind: .lmStudio)
        _ = try await AIGrammar.check(Self.doc, engine: engine)
        let sent = bodies(server)
        #expect(sent.count == 1)
        for b in sent { #expect(leaks(b).isEmpty, "the grammar body sent: \(leaks(b))") }
    }

    /// GUARD: the grammar result lands on the right words of the original text, near a masked token.
    @Test(.timeLimit(.minutes(2))) func aGrammarResultNearAMaskedTokenLandsOnTheOriginalText() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion(#"{"issues":[{"find":"This are","replacement":"This is","why":"agreement"}]}"#))
        let engine = ServerChatEngine(client: client(server), model: "m", kind: .lmStudio)
        let results = try await AIGrammar.check(Self.doc, engine: engine)
        let r = try #require(results.first)
        let d = try #require(r.details.first)
        let at = NSRange(location: r.sentence.location + d.range.location, length: d.range.length)
        #expect((Self.doc as NSString).substring(with: at) == "This are")
        #expect(d.corrections == ["This is"])
        #expect(bodies(server).first?.contains("This are a sentence with") == true)
    }

    // MARK: astra-661 and studio-03: Ask

    private func snapshot() -> OwlDocumentSnapshot {
        OwlDocumentSnapshot(text: Self.doc, generation: 1, fileName: "notes.md", language: "markdown")
    }

    /// FIX: Ask > Whole document (Summarize) sends no planted secret.
    @Test(.timeLimit(.minutes(2))) func summarizingTheWholeDocumentSendsNoPlantedSecret() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("The notes describe a deployment."))
        let engine = ServerChatEngine(client: client(server), model: "m", kind: .lmStudio)
        let s = snapshot()
        let ctx = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 20_000))
        let req = OwlChatRequest(question: "Summarize", action: .summarise, context: ctx, snapshot: s, useTools: false, prose: true)
        let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(o.answer.contains("deployment"))
        let sent = bodies(server)
        #expect(!sent.isEmpty)
        for b in sent { #expect(leaks(b).isEmpty, "the Ask body sent: \(leaks(b))") }
    }

    /// FIX: lines the model reads with a tool go out masked in the next request.
    @Test(.timeLimit(.minutes(2))) func aToolResultSendsNoPlantedSecret() async throws {
        let server = StubServer()
        let n = Locked(0)
        server.route("/v1/chat/completions") { _, _ in
            let call = n.mutate { $0 += 1; return $0 }
            let json: [String: Any]
            if call == 1 {
                let args = #"{"start":1,"end":8}"#
                json = ["choices": [["message": ["role": "assistant", "content": "",
                                                 "tool_calls": [["id": "c1", "type": "function", "function": ["name": "get_lines", "arguments": args]]]]]]]
            } else {
                json = chatCompletion("Those lines are deployment notes.")
            }
            return StubServer.Response(body: try! JSONSerialization.data(withJSONObject: json))
        }
        let engine = ServerChatEngine(client: client(server), model: "m", kind: .lmStudio)
        let s = snapshot()
        let ctx = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 400))
        let req = OwlChatRequest(question: "What are lines 1 to 8 about?", context: ctx, snapshot: s, useTools: true, prose: true)
        _ = try await OwlChatRunner.run(req, engine: engine) { _ in }
        let sent = bodies(server)
        #expect(sent.count >= 2, "a tool round happened: \(sent.count) request(s)")
        for b in sent { #expect(leaks(b).isEmpty, "the Ask body sent: \(leaks(b))") }
    }

    /// FIX (studio-03): an answer that prints a token shows a placeholder, on screen as it streams and as stored.
    @Test(.timeLimit(.minutes(2))) func anAnswerThatEchoesATokenShowsAPlaceholder() async throws {
        struct Echo: OwlChatEngine {
            var contextBudget: Int { 20_000 }
            var title: String { "Echo" }
            var scoreKey: String { "echo" }
            func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                      onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
                let text = "The notes say the token is \(SecretMaskSendTests.github) and the key is \(SecretMaskSendTests.aws)."
                // In pieces, as a stream: a token may be cut anywhere.
                var rest = Substring(text)
                while !rest.isEmpty { onText(String(rest.prefix(7))); rest = rest.dropFirst(7) }
                return .answer(text)
            }
        }
        let s = snapshot()
        let ctx = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 20_000))
        let req = OwlChatRequest(question: "Summarize", action: .summarise, context: ctx, snapshot: s, useTools: false, prose: true)
        let shown = Locked("")
        let o = try await OwlChatRunner.run(req, engine: Echo()) { ev in if case .text(let t) = ev { shown.mutate { $0 += t } } }
        let streamed = shown.mutate { $0 }
        for p in [Self.github, Self.aws] {
            #expect(!o.answer.contains(p), "the stored answer shows the token")
            #expect(!streamed.contains(p), "the streamed text shows the token")
        }
        #expect(o.answer.contains("[secret-1]") && o.answer.contains("[secret-2]"), "\(o.answer)")
        #expect(streamed.contains("[secret-1]"), "\(streamed)")
        #expect(o.answer.contains("The notes say the token is"))
    }

    /// GUARD: an answer with no secret in it is shown as the model wrote it, with no note.
    @Test(.timeLimit(.minutes(2))) func anOrdinaryAnswerIsShownUnchanged() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion("It is a short deployment note with ids \(Self.nearMisses[0]) and \(Self.nearMisses[1])."))
        let engine = ServerChatEngine(client: client(server), model: "m", kind: .lmStudio)
        let s = OwlDocumentSnapshot(text: "Deployment notes.\nNothing here is private.\n", generation: 1, fileName: "n.md", language: "markdown")
        let ctx = try #require(OwlChatContext.build(s, scope: .wholeDocument, budget: 20_000))
        let req = OwlChatRequest(question: "Summarize", action: .summarise, context: ctx, snapshot: s, useTools: false, prose: true)
        let o = try await OwlChatRunner.run(req, engine: engine) { _ in }
        #expect(o.answer.contains("It is a short deployment note with ids \(Self.nearMisses[0]) and \(Self.nearMisses[1])."))
        #expect(!o.answer.contains("[secret-"))
    }

    // MARK: Edits keep the original bytes of a masked span

    /// FIX: a proposed edit that brings a token, or a [secret-N] placeholder, into the file where
    /// `find` has none is refused; nothing is written into the document for it.
    @Test func anEditThatAddsAPlaceholderOrATokenIsRefused() {
        let s = snapshot()
        let box = OwlToolbox(snapshot: s, allowed: [.proposeEdit], onEvent: { _ in })
        for replace in ["[secret-1] near the end", Self.github + " near the end"] {
            let r = box.run(OwlToolCall(name: "propose_edit", arguments: .object([
                "find": .string("a mistake near the end"), "replace": .string(replace), "reason": .string("x")])))
            #expect(!r.ok && r.proposal == nil, "\(replace.prefix(12)): \(r.text)")
        }
    }

    /// GUARD: an ordinary edit next to a token is proposed, and one whose `find` holds the token keeps it.
    @Test func anOrdinaryEditNextToATokenIsProposed() {
        let s = snapshot()
        let box = OwlToolbox(snapshot: s, allowed: [.proposeEdit], onEvent: { _ in })
        let plain = box.run(OwlToolCall(name: "propose_edit", arguments: .object([
            "find": .string("This are a sentence"), "replace": .string("This is a sentence"), "reason": .string("grammar")])))
        #expect(plain.ok && plain.proposal != nil, Comment(rawValue: plain.text))
        let keep = box.run(OwlToolCall(name: "propose_edit", arguments: .object([
            "find": .string("The shared token is \(Self.github) and"), "replace": .string("The shared token is \(Self.github), and"),
            "reason": .string("comma")])))
        #expect(keep.ok && keep.proposal?.replacement.contains(Self.github) == true, Comment(rawValue: keep.text))
    }

    /// astra-846: the note under an answer must not promise more than the rule catches (it covers a few
    /// common shapes). Pins the meaning, in the English source string: it says "Some" text was replaced,
    /// names the placeholder, and says other secrets may still be sent.
    @Test func hiddenNoteSaysItOnlyCatchesCommonFormats() {
        let note = OwlChatOutcome.secretHiddenNote
        #expect(note.hasPrefix("Some text that looks like a token or key was replaced with [secret-N]."), Comment(rawValue: note))
        #expect(note.contains("only catches common formats"), Comment(rawValue: note))
        #expect(note.contains("may still be sent"), Comment(rawValue: note))
        #expect(!note.contains("was hidden") && !note.contains("stands for it"), Comment(rawValue: note))
    }
}
