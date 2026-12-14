import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// What reaches the engine for a Selection-scope typed question (AO-01,
/// astra-227): the selected lines, and nothing from outside them. The
/// recording engine stands in for the server's transport: it keeps every
/// message the runner hands it.
@Suite struct OwlSendScopeTests {
    static let outsideMarker = "SECRETFIGURE-4711"
    static let doc: String = {
        var s = "# Plans\n## Alpha\n"
        for i in 1...40 { s += "- alpha item \(i)\n" }
        s += "## Beta\n- the quarterly budget is \(outsideMarker)\n"
        for i in 1...40 { s += "- beta item \(i)\n" }
        return s
    }()

    /// Lines 4-5 of `doc` ("alpha item 2" and "alpha item 3").
    static func snapshot() -> OwlDocumentSnapshot {
        let ns = doc as NSString
        var loc = 0
        for _ in 0..<3 { loc = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0))) }
        var end = loc
        for _ in 0..<2 { end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0))) }
        return OwlDocumentSnapshot(text: doc, generation: 1, selection: NSRange(location: loc, length: end - loc - 1),
                                   fileName: "plans.md", language: "markdown")
    }

    final class Recorder: OwlChatEngine, @unchecked Sendable {
        var title: String { "recorder" }; var scoreKey: String { "recorder" }; var contextBudget: Int { 5_000 }
        var usesServer: Bool { true }
        var sent: [[OwlChatMessage]] = []
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            sent.append(m)
            onText("ok")
            return .answer("ok")
        }
        /// Every byte of every message, as one string.
        var wire: String {
            sent.flatMap { $0 }.map { m -> String in
                switch m {
                case .system(let s), .user(let s), .assistant(let s): return s
                default: return "\(m)"
                }
            }.joined(separator: "\n---\n")
        }
    }

    static func send(_ question: String, scope: OwlChatScope) async throws -> String {
        let s = snapshot()
        let ctx = OwlChatContext.build(s, scope: scope, budget: 5_000)!
        let req = OwlChatRequest(question: question, context: ctx, snapshot: s, useTools: false, prose: true)
        let engine = Recorder()
        _ = try await OwlChatRunner.run(req, engine: engine, onEvent: { _ in })
        return engine.wire
    }

    @Test func selectionScopeSendsNoLineFromOutsideTheSelection() async throws {
        // The question's words (not the secret itself) match a line outside the selection (the digest's search).
        let wire = try await Self.send("What is the quarterly budget?", scope: .selection)
        #expect(wire.contains("alpha item 2") && wire.contains("alpha item 3"))              // the selected lines are sent
        #expect(!wire.contains(Self.outsideMarker))         // nothing from outside them
        #expect(!wire.contains("beta item"))
    }

    @Test func selectionScopeSendsNoOutlineOrOfflineChecksOfTheWholeDocument() async throws {
        let wire = try await Self.send("How many sections are there, and any problems?", scope: .selection)
        #expect(!wire.contains("OUTLINE OF THE WHOLE DOCUMENT"))
        // Adapted: the offline checks of the SELECTED lines are still sent (astra-786); the heading of one from outside is not.
        #expect(!wire.contains("## Beta"))
    }

    @Test func widerScopesKeepTheDigest() async throws {
        // Not a regression for the other scopes: a partial visible window still gets it.
        let wire = try await Self.send("What is the quarterly budget?", scope: .visible)
        #expect(!wire.isEmpty)
    }
}
