import Testing
import Foundation
@testable import CedricAI
import CedricCore

/// astra-301: a selection Ask sends only the selected characters, so every surface keeps saying "Selection".
@Suite struct OwlSelectionWordingTests {
    static let text = "first LEFT-PRIVATE line\nGamma MIDWORD delta RIGHT-PRIVATE tail\nlast PRIVATE line\n"

    /// One word in the middle of line 2, which also holds other private text on both sides.
    static var snapshot: OwlDocumentSnapshot {
        let ns = text as NSString
        let word = ns.range(of: "MIDWORD")
        return OwlDocumentSnapshot(text: text, generation: 1, selection: word,
                                   visible: NSRange(location: 0, length: ns.length), fileName: "n.txt", language: "plain")
    }

    final class Probe: OwlChatEngine, @unchecked Sendable {
        var title: String { "probe" }; var scoreKey: String { "probe" }; var contextBudget: Int { 5_000 }
        var sent: [String] = []
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            if sent.isEmpty { sent = m.map { "\($0)" } }
            onText("ok")
            return .answer("ok")
        }
    }

    @Test func theChipSaysSelectionAndOnlyTheSelectedWordIsSent() async throws {
        let s = Self.snapshot
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        #expect(ctx.label == "Selection (1 line)", "chip: \(ctx.label)")
        #expect(OwlChatScope.selection.title == "Selection", "scope menu: \(OwlChatScope.selection.title)")
        #expect(ctx.firstLine == 2 && ctx.lastLine == 2)
        #expect(ctx.numbered == "2| MIDWORD")
        // The request the model gets holds the word and nothing else from its line or the others.
        let probe = Probe()
        _ = try await OwlChatRunner.run(OwlChatRequest(question: "What is this?", context: ctx, snapshot: s, useTools: false, prose: true),
                                        engine: probe) { _ in }
        let all = probe.sent.joined(separator: "\n")
        #expect(all.contains("2| MIDWORD"))
        for outside in ["Gamma", "delta", "RIGHT-PRIVATE", "LEFT-PRIVATE", "last PRIVATE"] {
            #expect(!all.contains(outside), "sent \(outside)")
        }
        // get_selection returns the same word.
        let r = OwlTools.run(OwlToolCall(name: "get_selection"), on: s)
        #expect(r.text == "Selected text (lines 2-2):\n2| MIDWORD", "\(r.text)")
        // What the model is told about the tool, and what the transcript shows, are main's wording.
        let spec = try #require(OwlTools.specs([.getSelection]).first)
        #expect(spec.description == "The user's selected text, with line numbers.", "\(spec.description)")
        #expect(r.summary == "Looked at the selection", "\(r.summary)")
    }
}
