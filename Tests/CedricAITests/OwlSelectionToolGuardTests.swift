import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// g58-2b, a lock-in for astra-786's tool limit: a model reply that is nothing but a tool call as JSON text
/// (what a server or built-in model without tool support sends) is refused for a selection Ask when the tool
/// reads the rest of the document, and no line text comes back.
@Suite struct OwlSelectionToolGuardTests {
    static let doc = "# Title\nfirst secret line\nsecond secret line\nthird line\nfourth line\nfifth line\nsixth line\nseventh line\n"

    /// Answers its first turn with the text-envelope tool call (parsed as the built-in engine parses it), then
    /// answers; keeps every tool result it was shown.
    final class EnvelopeProbe: OwlChatEngine, @unchecked Sendable {
        var title: String { "envelope" }; var scoreKey: String { "envelope" }; var contextBudget: Int { 5_000 }
        var results: [String] = []
        var turns = 0
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            turns += 1
            for case .toolResult(_, _, let content) in m { results.append(content) }
            let reply = #"{"tool":"get_lines","args":{"start":1,"end":5}}"#
            if turns == 1, let call = EnvelopeStreamParser.parse(reply) { return call }
            onText("done")
            return .answer("done")
        }
    }

    @Test func aTextToolCallForGetLinesIsRefusedInASelectionAsk() async throws {
        let ns = Self.doc as NSString
        let sel = ns.range(of: "sixth line")
        let s = OwlDocumentSnapshot(text: Self.doc, generation: 1, selection: sel, visible: NSRange(location: 0, length: ns.length),
                                    fileName: "notes.md", language: "markdown")
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        let r = OwlChatRequest(question: "What does this say?", context: ctx, snapshot: s, useTools: true, prose: true)
        let probe = EnvelopeProbe()
        _ = try await OwlChatRunner.run(r, engine: probe) { _ in }
        let all = probe.results.joined(separator: "\n")
        #expect(all.contains("not available for this question"), "the call was not refused: \(all)")
        let leaked = ["# Title", "first secret line", "second secret line", "third line"].filter { all.contains($0) }
        #expect(leaked.isEmpty, "line text came back: \(leaked)")
    }
}
