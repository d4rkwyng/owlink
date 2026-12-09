import Testing
import Foundation
@testable import CedricAI
import CedricCore

/// astra-301: a selection Ask sends WHOLE lines, so every surface that describes the scope says lines.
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

    @Test func theChipNamesLinesAndTheSentSpanIsExactlyThoseLines() async throws {
        let s = Self.snapshot
        let ctx = try #require(OwlChatContext.build(s, scope: .selection, budget: 5_000))
        // The chip names lines, not "Selection".
        #expect(ctx.label.contains("Selected lines"), "chip: \(ctx.label)")
        #expect(OwlChatScope.selection.title.contains("Selected lines"), "scope menu: \(OwlChatScope.selection.title)")
        // The context is the whole line 2, which is what the chip names.
        #expect(ctx.firstLine == 2 && ctx.lastLine == 2)
        #expect(ctx.numbered == "2| Gamma MIDWORD delta RIGHT-PRIVATE tail")
        // The request the model gets holds that line and nothing from the other lines.
        let probe = Probe()
        _ = try await OwlChatRunner.run(OwlChatRequest(question: "What is this?", context: ctx, snapshot: s, useTools: false, prose: true),
                                        engine: probe) { _ in }
        let all = probe.sent.joined(separator: "\n")
        #expect(all.contains("Gamma MIDWORD delta RIGHT-PRIVATE tail"))
        #expect(!all.contains("LEFT-PRIVATE") && !all.contains("last PRIVATE"))
        // get_selection returns the same whole line.
        let r = OwlTools.run(OwlToolCall(name: "get_selection"), on: s)
        #expect(r.text.contains("2| Gamma MIDWORD delta RIGHT-PRIVATE tail"), "\(r.text)")
        #expect(!r.text.contains("LEFT-PRIVATE") && !r.text.contains("last PRIVATE"))
        // What the model is told about the tool, and what the transcript shows, say whole lines.
        let spec = try #require(OwlTools.specs([.getSelection]).first)
        #expect(spec.description.contains("whole"), "\(spec.description)")
        #expect(r.summary.contains("selected lines"), "\(r.summary)")
    }
}
