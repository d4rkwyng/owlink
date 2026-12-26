import CedricCore
import Foundation
import Testing
@testable import CedricAI

/// A document whose text costs more tokens than the budget assumes gets a
/// smaller share of the window, so its question isn't refused as too long.
@Suite struct TextDensityTests {
    /// The catalog's Qwen models take one token per digit, so digits alone
    /// are a floor for what a text costs.
    static func digits(_ s: String) -> Int { s.utf8.reduce(0) { $0 + ((0x30...0x39).contains($1) ? 1 : 0) } }

    struct Engine: OwlChatEngine {
        var usesServer = false
        var title: String { "probe" }
        var scoreKey: String { "builtIn:probe" }
        var contextBudget: Int { ContextWindow.budgetUnits(contextTokens: 8_192) }
        var destination: String { "device:probe" }
        var serverBaseURL: URL? { usesServer ? URL(string: "http://127.0.0.1:1") : nil }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn { .answer("\(messages.count)") }
    }

    static let log = (0..<4_000).map { "2026-12-26 15:20:\(10 + $0 % 50) 10.0.\($0 % 200).17 200 \(1_000_000 + $0 * 37) 0.\(100 + $0 % 900)" }
        .joined(separator: "\n")

    @Test func ordinaryTextKeepsTheWholeBudget() {
        let english = String(repeating: "The quick brown fox jumps over the lazy dog, and then it sleeps until noon.\n", count: 300)
        let swift = String(repeating: "    func close(_ tab: Tab, asking: Bool = true) { guard tab.isDirty else { return finish(tab) } }\n", count: 300)
        let json = String(repeating: "  { \"name\": \"Alpha\", \"size\": 12, \"tags\": [\"one\", \"two\"], \"on\": true },\n", count: 300)
        let markdown = String(repeating: "## Heading\n\n- [ ] A task with a [link](https://example.com/page)\n- **Bold** and `code`\n\n", count: 300)
        for (name, text) in [("English", english), ("Swift", swift), ("JSON", json), ("Markdown", markdown), ("empty", "")] {
            #expect(TextDensity.fit(text) == 1, "\(name)")
            #expect(Engine().fitted(to: text) is Engine, "\(name)")
        }
    }

    @Test func denseTextGetsLess() {
        for (name, text) in [("log", Self.log), ("kana", String(repeating: "これはテストです。", count: 900)),
                             ("Hangul", String(repeating: "안녕하세요 여러분 ", count: 900)),
                             ("hashes", String(repeating: "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08\n", count: 200))] {
            let f = TextDensity.fit(text)
            #expect(f < 0.95 && f >= 0.5, "\(name) \(f)")
        }
        #expect(TextDensity.fit(String(repeating: "7", count: 50_000)) >= 0.5)
    }

    /// Numbers in the middle of a long document count: any part may be sent.
    @Test func oneDensePartOfALongDocumentCounts() {
        let words = String(repeating: "Plain words on a plain line.\n", count: 3_000)
        #expect(TextDensity.fit(words + String(Self.log.prefix(20_000)) + words) < 0.95)
    }

    /// The text sent about a numeric log fits the window by its digits
    /// alone. With the plain budget it didn't.
    @Test func aNumericLogFitsTheWindow() throws {
        let snap = OwlDocumentSnapshot(text: Self.log, generation: 1, selection: NSRange(location: 0, length: 0),
                                       visible: NSRange(location: 0, length: 2_000), fileName: "access.log", language: "plain")
        func sent(_ e: any OwlChatEngine) throws -> String {
            try #require(OwlChatRequest.documentContext(snap, scope: .wholeDocument, engineBudget: e.contextBudget, history: [],
                                                        question: "What is slow?", action: nil, tools: false, server: false,
                                                        prose: false)).numbered
        }
        let plain = try sent(Engine()), fitted = try sent(Engine().fitted(to: Self.log))
        #expect((fitted as NSString).length < (plain as NSString).length)
        // What is left of 8,192 tokens after the answer and the English instructions.
        let instructions = (OwlPrompts.chatSystem(toolsOn: false, server: false) as NSString).length / 4
        let room = 8_192 - ContextWindow.replyReserveTokens - instructions
        func tokens(_ s: String) -> Double { TextDensity.tokensPerUnit(ArraySlice(Array(s.utf16))) * Double((s as NSString).length) }
        #expect(tokens(plain) > Double(room), "the plain budget overfills the window")
        #expect(tokens(fitted) <= Double(room))
        #expect(Self.digits(fitted) < room)
    }

    /// Read in parts, each part fits too.
    @Test func partsOfANumericLogFit() throws {
        let snap = OwlDocumentSnapshot(text: Self.log, generation: 1, selection: NSRange(location: 0, length: 0),
                                       visible: NSRange(location: 0, length: 2_000), fileName: "access.log", language: "plain")
        let context = try #require(OwlChatContext.build(snap, scope: .wholeDocument, budget: 4_000))
        let request = OwlChatRequest(question: "", action: .summarise, context: context, snapshot: snap, history: [], useTools: false, prose: false)
        let plan = try #require(OwlChunkedReviewRunner.plan(request, engine: Engine().fitted(to: Self.log)))
        for p in plan.parts {
            let text = OwlChatContext.reviewPart(snap, first: p.first, last: p.last).numbered
            let tokens = TextDensity.tokensPerUnit(ArraySlice(Array(text.utf16))) * Double((text as NSString).length)
            #expect(tokens < Double(8_192 - ContextWindow.replyReserveTokens), "lines \(p.first)-\(p.last)")
        }
        #expect(plan.parts.last?.last == snap.countedLines)
    }

    @Test func aServerKeepsItsBudgetAndTheRestIsTheEngines() async throws {
        #expect(Engine(usesServer: true).fitted(to: Self.log).contextBudget == Engine().contextBudget)
        let f = Engine().fitted(to: Self.log)
        #expect(f.contextBudget < Engine().contextBudget)
        #expect(f.title == "probe" && f.scoreKey == "builtIn:probe" && f.destination == "device:probe" && f.serverBaseURL == nil && !f.usesServer)
        guard case .answer(let a) = try await f.turn([.user("x")], tools: [], toolbox: nil, maxTokens: 1, onText: { _ in }) else {
            Issue.record("no answer"); return
        }
        #expect(a == "1")
    }

    @Test func aLongDocumentIsSampledQuickly() {
        let huge = String(repeating: Self.log, count: 40)
        let t = ContinuousClock.now
        #expect(TextDensity.fit(huge) < 1)
        #expect(ContinuousClock.now - t < .seconds(1))
    }
}
