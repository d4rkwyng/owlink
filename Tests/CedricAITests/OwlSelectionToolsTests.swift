import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Selection scope and the tools (astra-227, second leak): get_lines,
/// search_document, get_outline, check_document, read_section and the rest
/// return text from the selected lines only, and the prompt does not send
/// the engine to look outside them. The stub requests lines outside the
/// selection and a search that matches outside; the outside marker must not
/// appear anywhere in what is sent back to the engine.
@Suite struct OwlSelectionToolsTests {
    /// Asks for tools on its first turn, then answers; keeps everything it was sent.
    final class ToolCaller: OwlChatEngine, @unchecked Sendable {
        var title: String { "tool-caller" }; var scoreKey: String { "tool-caller" }; var contextBudget: Int { 5_000 }
        var usesServer: Bool { true }
        var sent: [[OwlChatMessage]] = []
        /// The calls, in rounds of `perRound` (the runner runs at most that many a round).
        let batches: [[OwlToolCall]]
        init(_ calls: [OwlToolCall], perRound: Int = 3) {
            batches = stride(from: 0, to: calls.count, by: perRound).map { Array(calls[$0..<min(calls.count, $0 + perRound)]) }
        }
        func turn(_ m: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            sent.append(m)
            if sent.count <= batches.count, !tools.isEmpty { return .toolCalls(batches[sent.count - 1]) }
            onText("ok")
            return .answer("ok")
        }
        func text(_ m: OwlChatMessage) -> String {
            switch m {
            case .system(let s), .user(let s), .assistant(let s): return s
            case .toolResult(_, _, let content): return content
            case .toolCalls: return ""
            }
        }
        /// Every byte of every message handed to the engine.
        var wire: String { sent.flatMap { $0 }.map(text).joined(separator: "\n---\n") }
        /// Only the tool results.
        var results: [String] { sent.flatMap { $0 }.compactMap { if case .toolResult(_, _, let c) = $0 { return c } else { return nil } } }
    }

    static func n(_ v: Int) -> OwlJSON { .number(Double(v)) }
    /// Lines of the test document: 1 "# Plans", 2 "## Alpha", 3-42 alpha items, 43 "## Beta", 44 the marker line.
    static let calls: [OwlToolCall] = [
        OwlToolCall(id: "1", name: "get_lines", arguments: .object(["start": n(1), "end": n(60)])),
        OwlToolCall(id: "2", name: "get_lines", arguments: .object(["start": n(43), "end": n(46)])),
        OwlToolCall(id: "3", name: "search_document", arguments: .object(["query": .string("quarterly")])),
        OwlToolCall(id: "4", name: "get_outline"),
        OwlToolCall(id: "5", name: "check_document"),
        OwlToolCall(id: "7", name: "get_selection"),
    ]
    static let question = "What is the quarterly budget? Any problems? Show the outline."

    static func run(scope: OwlChatScope) async throws -> ToolCaller {
        let s = OwlSendScopeTests.snapshot()
        let ctx = OwlChatContext.build(s, scope: scope, budget: 5_000)!
        let req = OwlChatRequest(question: question, context: ctx, snapshot: s, useTools: true, prose: true)
        let engine = ToolCaller(calls)
        _ = try await OwlChatRunner.run(req, engine: engine, onEvent: { _ in })
        return engine
    }

    @Test func selectionScopeToolResultsNeverCarryTextFromOutsideTheSelection() async throws {
        let e = try await Self.run(scope: .selection)
        #expect(!e.results.isEmpty)
        let wire = e.wire
        #expect(!wire.contains(OwlSendScopeTests.outsideMarker))
        #expect(!wire.contains("Beta"))
        #expect(!wire.contains("beta item"))
        #expect(!wire.contains("## Alpha") && !wire.contains("Plans"))
        // The selected lines are still readable.
        #expect(e.results.contains { $0.contains("alpha item 2") })
    }

    @Test func selectionScopePromptDoesNotSendTheEngineToLookOutside() async throws {
        let e = try await Self.run(scope: .selection)
        let wire = e.wire
        #expect(!wire.contains("look at the rest"))
        #expect(!wire.contains("look with a tool"))
        #expect(!wire.contains("which you don't see"))
    }

    @Test func wholeDocumentScopeStillReadsTheRestWithTools() async throws {
        // The control: the same calls reach the marker when the scope is the whole document.
        let e = try await Self.run(scope: .wholeDocument)
        #expect(e.results.joined().contains(OwlSendScopeTests.outsideMarker))
    }
}

/// Every tool the engine can call (the whole registry, `OwlToolName.allCases`), in Selection
/// scope, with a marker in a heading outside the selection, in a line outside it, and in a
/// search match outside it. The marker must be in no tool result.
@Suite struct OwlEveryToolSelectionTests {
    static let marker = "OUTSIDEMARK"
    static let doc: String = {
        var s = "# Plans\n## Alpha\n"
        for i in 1...6 { s += "- alpha item \(i)\n" }
        s += "- selected one\n- selected two\n"
        for i in 7...9 { s += "- alpha item \(i)\n" }
        s += "## \(marker) heading\n- \(marker) line one\n- \(marker) line two\n"
        return s
    }()
    static func snapshot() -> OwlDocumentSnapshot {
        let ns = doc as NSString
        let r = ns.range(of: "- selected one\n- selected two")
        return OwlDocumentSnapshot(text: doc, generation: 1, selection: r, fileName: "plans.md", language: "markdown")
    }

    /// A call for each tool. The switch has no default: a new tool will not compile until it is added here.
    static func call(_ n: OwlToolName) -> OwlToolCall {
        let num: (Int) -> OwlJSON = { .number(Double($0)) }
        switch n {
        case .getSelection: return OwlToolCall(id: n.rawValue, name: n.rawValue)
        case .getLines: return OwlToolCall(id: n.rawValue, name: n.rawValue, arguments: .object(["start": num(1), "end": num(200)]))
        case .searchDocument: return OwlToolCall(id: n.rawValue, name: n.rawValue, arguments: .object(["query": .string(marker)]))
        case .getOutline: return OwlToolCall(id: n.rawValue, name: n.rawValue)
        case .documentStats: return OwlToolCall(id: n.rawValue, name: n.rawValue)
        case .proposeEdit:
            return OwlToolCall(id: n.rawValue, name: n.rawValue,
                               arguments: .object(["find": .string("- \(marker) line one"), "replace": .string("- changed"), "reason": .string("test")]))
        case .checkDocument: return OwlToolCall(id: n.rawValue, name: n.rawValue)
        case .readSection: return OwlToolCall(id: n.rawValue, name: n.rawValue, arguments: .object(["heading": .string("the heading")]))
        case .describeImage: return OwlToolCall(id: n.rawValue, name: n.rawValue)
        }
    }

    /// Questions that between them offer every tool a text document gets, plus every quick action.
    static let questions: [(String, OwlQuickAction?)] = [
        ("How many lines are in this section? Any problems? Show the outline.", nil),
        ("Please change the wording of the selected text.", nil),
    ] + OwlQuickAction.allCases.map { ("Do it.", Optional($0)) }

    @Test func noToolResultCarriesTextFromOutsideTheSelection() async throws {
        let s = Self.snapshot()
        var offered = Set<OwlToolName>()
        var results: [String] = []
        for (q, action) in Self.questions {
            let ctx = OwlChatContext.build(s, scope: .selection, budget: 5_000)!
            let req = OwlChatRequest(question: q, action: action, context: ctx, snapshot: s, useTools: true, prose: true)
            offered.formUnion(req.tools)
            let engine = OwlSelectionToolsTests.ToolCaller(OwlToolName.allCases.map(Self.call))
            _ = try await OwlChatRunner.run(req, engine: engine, onEvent: { _ in })
            results += engine.results
        }
        // A selection Ask offers no tool that reads outside the selection (astra-786); a call for one anyway gets nothing.
        #expect(offered.isDisjoint(with: OwlTools.readsOutsideTheSelection), "offered: \(offered.map(\.rawValue).sorted())")
        #expect(results.count > 10)
        for r in results { #expect(!r.contains(Self.marker), "a tool result carried the outside marker: \(r.prefix(200))") }
        // The selected lines themselves are still readable.
        #expect(results.contains { $0.contains("selected one") })
    }

    private struct NoPicture: OwlImageSource {
        func render(maxPixels: Int) async throws -> OwlRenderedImage { throw OwlImageError.unreadable }
    }

    @Test func describeImageIsNotOfferedInSelectionScope() {
        let s = Self.snapshot()
        let sel = OwlChatContext.build(s, scope: .selection, budget: 5_000)!
        let whole = OwlChatContext.build(s, scope: .wholeDocument, budget: 5_000)!
        let a = OwlChatRequest(question: "What is drawn?", context: sel, snapshot: s, useTools: true, prose: true, imageSource: NoPicture())
        let b = OwlChatRequest(question: "What is drawn?", context: whole, snapshot: s, useTools: true, prose: true, imageSource: NoPicture())
        #expect(!a.tools.contains(.describeImage))
        #expect(b.tools.contains(.describeImage))
    }
}
