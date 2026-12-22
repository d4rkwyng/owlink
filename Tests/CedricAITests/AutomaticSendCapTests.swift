import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Every automatic (not asked-for) send path puts at most 8,192 bytes of UTF-8 of
/// the document in the request, however much non-ASCII text the document has.
/// The paths (see the CHANGELOG): automatic hints, which the Mac scheduler and
/// iOS EditorOwl both hand to the same providers, and the Mac's automatic AI
/// grammar. Accents, CJK and emoji are 2 to 4 bytes per UTF-16 unit(s), which a
/// units-based cap let through.
@Suite(.timely, .userAsked) struct AutomaticSendCapTests {
    /// Over 8 KB of mixed é, 漢字 and emoji.
    private func bigText(lines: Int = 400) -> String {
        (0..<lines).map { "Line \($0): café 漢字 😀 naïve résumé 日本語のテキスト 👨‍👩‍👧\n" }.joined()
    }

    private func context(_ text: String) -> OwlContext {
        OwlContext(fileName: "notes.md", language: "markdown", text: text, textStart: 0,
                   visibleRange: NSRange(location: 0, length: min(100, (text as NSString).length)), selection: nil,
                   documentID: UUID(), editGeneration: 1, isWholeDocument: false)
    }

    /// The code between the fences with the prompt's "N| " numbers removed.
    private func excerpt(fromHintUser user: String) -> String {
        let code = user.components(separatedBy: "```\n").dropFirst().first ?? ""
        let body = code.hasSuffix("\n```") ? String(code.dropLast(4)) : code
        return body.replacingOccurrences(of: "(?m)^\\d+\\| ", with: "", options: .regularExpression)
    }

    // MARK: Path 1: automatic hints (OwlScheduler on the Mac, EditorOwl on iOS) -> LocalModelHintProvider

    @Test(.timeLimit(.minutes(5))) func automaticHintsSendAtMost8192Bytes() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion(#"{"hints":[]}"#))
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let provider = LocalModelHintProvider(client: client, model: "qwen2.5-coder-1.5b-instruct")
        let text = bigText()
        #expect(text.utf8.count > 20_000)
        _ = try await provider.requestHints(for: context(text))
        let body = try #require(server.recorded.first { $0.path == "/v1/chat/completions" }?.body)
        let obj = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let user = try #require((obj["messages"] as? [[String: String]])?.last?["content"])
        let sent = excerpt(fromHintUser: user)
        #expect(sent.utf8.count <= 8192, "\(sent.utf8.count) bytes")
        #expect(sent.utf8.count > 8000)
        #expect(text.hasPrefix(sent), "a prefix of the document")
    }

    // MARK: Path 1b: the window the scheduler builds, then the provider (the whole hint path)

    @Test(.timeLimit(.minutes(5))) func aWindowFromAMultiByteDocumentIsSentUnder8192Bytes() async throws {
        let server = StubServer()
        server.json("/v1/chat/completions", chatCompletion(#"{"hints":[]}"#))
        let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
        let provider = LocalModelHintProvider(client: client, model: "qwen2.5-coder-1.5b-instruct")
        let text = bigText(lines: 600) as NSString
        let w = OwlContextWindow(text: text, visible: NSRange(location: text.length / 2, length: 300), selection: nil,
                                 fileName: "notes.md", language: "markdown", documentID: UUID(), editGeneration: 1)
        _ = try await provider.requestHints(for: w.context)
        let body = try #require(server.recorded.first { $0.path == "/v1/chat/completions" }?.body)
        let obj = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let user = try #require((obj["messages"] as? [[String: String]])?.last?["content"])
        #expect(excerpt(fromHintUser: user).utf8.count <= 8192)
    }

    // MARK: Path 2: Mac automatic AI grammar (Grammar.checkWithAI(userAsked: false)) -> AIGrammar.check

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var users: [String] = []
        func add(_ s: String) { lock.withLock { users.append(s) } }
        var all: [String] { lock.withLock { users } }
    }

    private struct RecordingEngine: OwlChatEngine {
        let recorder: Recorder
        var contextBudget: Int
        var title: String { "Recording" }
        var scoreKey: String { "recording" }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            for case .user(let s) in messages { recorder.add(s) }
            return .answer(#"{"issues":[]}"#)
        }
    }

    private func prose(fromGrammarUser user: String) -> String {
        guard let open = user.range(of: "Prose:\n```\n"), let close = user.range(of: "\n```", options: .backwards) else { return user }
        return String(user[open.upperBound..<close.lowerBound])
    }

    @Test func automaticGrammarSendsAtMost8192Bytes() async throws {
        let text = bigText()
        let rec = Recorder()
        _ = try await AIGrammar.check(text, engine: RecordingEngine(recorder: rec, contextBudget: 1_000_000))
        let user = try #require(rec.all.first)
        let sent = prose(fromGrammarUser: user)
        #expect(sent.utf8.count <= 8192, "\(sent.utf8.count) bytes")
        #expect(sent.utf8.count > 8000)
        #expect(text.hasPrefix(sent), "a prefix of the document")
    }

    @Test func automaticGrammarOfCjkProseIsCutOnACharacterBoundaryUnder8192Bytes() async throws {
        let text = String(repeating: "漢字かな🙂", count: 2000)   // 5 characters, 13 bytes, 7 units
        let rec = Recorder()
        _ = try await AIGrammar.check(text, engine: RecordingEngine(recorder: rec, contextBudget: 1_000_000))
        let sent = prose(fromGrammarUser: try #require(rec.all.first))
        #expect(sent.utf8.count <= 8192, "\(sent.utf8.count) bytes")
        #expect(text.hasPrefix(sent))
        #expect(!sent.isEmpty && String(validatingUTF8: Array(sent.utf8CString)) == sent)
    }

    @Test func aSmallEngineBudgetStillWinsAndNeverSplitsASurrogatePair() async throws {
        let text = String(repeating: "😀", count: 4000)   // 2 units, 4 bytes each
        let rec = Recorder()
        _ = try await AIGrammar.check(text, engine: RecordingEngine(recorder: rec, contextBudget: 101))
        let sent = prose(fromGrammarUser: try #require(rec.all.first))
        #expect((sent as NSString).length <= 101 && sent.utf8.count <= 8192)
        #expect(text.hasPrefix(sent) && sent.unicodeScalars.count == sent.count, "whole emoji only: \(sent.count)")
    }

    // MARK: Test B: the 5,000-character CJK document's outgoing context

    @Test(.timeLimit(.minutes(5))) func theCjkDocumentIsSentUnder8192BytesOnAGraphemeBoundary() async throws {
        for pad in 0..<4 {
            let server = StubServer()
            server.json("/v1/chat/completions", chatCompletion(#"{"hints":[]}"#))
            let client = LocalModelClient(baseURL: server.baseURL, session: server.session).withoutRealDeadline()
            let provider = LocalModelHintProvider(client: client, model: "qwen2.5-coder-1.5b-instruct")
            // 5,000 characters, and emoji sequences at the end so the byte cap lands near whole graphemes.
            let text = String(repeating: "a", count: pad) + String(repeating: "漢字かな", count: 1000) + String(repeating: "👨‍👩‍👧", count: 100)
            let w = OwlContextWindow(text: text as NSString, visible: NSRange(location: 0, length: 40), selection: nil,
                                     fileName: "notes.txt", language: "plain", documentID: UUID(), editGeneration: 1)
            #expect(w.isWholeDocument, "the rules' window is the whole document (it is under the character cap)")
            _ = try await provider.requestHints(for: w.context)
            let body = try #require(server.recorded.first { $0.path == "/v1/chat/completions" }?.body)
            let obj = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let user = try #require((obj["messages"] as? [[String: String]])?.last?["content"])
            let sent = excerpt(fromHintUser: user)
            #expect(sent.utf8.count <= 8192, "pad \(pad): \(sent.utf8.count) bytes")
            #expect(text.hasPrefix(sent), "pad \(pad): a prefix cut on a grapheme boundary")
            #expect(!sent.isEmpty)
        }
    }

    // MARK: A capped payload is not labeled "whole"

    @Test func aCappedPayloadIsNotLabeledWholeButAnUncutOneIs() {
        let big = String(repeating: "漢字かな", count: 1250)   // under the character cap, 15,000 bytes
        let ctx = OwlContext(fileName: "a.json", language: "json", text: big, textStart: 0,
                             visibleRange: NSRange(location: 0, length: 10), selection: nil,
                             documentID: UUID(), editGeneration: 1, isWholeDocument: true)
        #expect(!HintPrompt.sentIsWhole(ctx, text: HintPrompt.capped(ctx.text)), "cut at 8 KB: not the whole document")
        let small = OwlContext(fileName: "a.json", language: "json", text: "{\"a\": 1}\n", textStart: 0,
                               visibleRange: NSRange(location: 0, length: 0), selection: nil,
                               documentID: UUID(), editGeneration: 1, isWholeDocument: true)
        #expect(HintPrompt.sentIsWhole(small, text: HintPrompt.capped(small.text)))
        let window = OwlContext(fileName: "a.json", language: "json", text: "{\"a\": 1}\n", textStart: 40,
                                visibleRange: NSRange(location: 0, length: 0), selection: nil,
                                documentID: UUID(), editGeneration: 1, isWholeDocument: false)
        #expect(!HintPrompt.sentIsWhole(window, text: window.text), "a window of a longer file was never whole")
    }

    @Test func theTwoCapsAreTheSameNumber() {
        #expect(HintPrompt.maxContextBytes == OwlContextWindow.byteCap)
        #expect(HintPrompt.maxContextBytes == 8192)
    }
}
