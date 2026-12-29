import Foundation
import Testing
import CedricCore
@testable import CedricAI

/// A count over a settings file, and a function's callers, go with the question.
@Suite struct OwlStructureRequestTests {
    private func extra(_ q: String, _ text: String, _ language: String, scope: OwlChatScope = .wholeDocument, tools: Bool) throws -> OwlChatRequest.FollowUp? {
        let snap = OwlDocumentSnapshot(text: text, generation: 1, selection: NSRange(location: 0, length: 60), fileName: "a.\(language)", language: language)
        let ctx = try #require(OwlChatRequest.documentContext(snap, scope: scope, engineBudget: 6_000, history: [], question: q, action: nil, tools: tools, server: false, prose: false))
        return OwlChatRequest(question: q, context: ctx, snapshot: snap, history: [], useTools: tools, prose: false).contextAdditions(engineBudget: 6_000).followUp
    }

    @Test(arguments: [true, false]) func aCountOverTheWholeFile(tools: Bool) throws {
        let yaml = "services:\n" + (1...900).map { "  svc-\($0):\n    port: \($0)\n    image: app:\($0)\n" }.joined()
        let count = try #require(try extra("How many services are there?", yaml, "yaml", tools: tools))
        #expect(count.text.contains("Number of services: 900") && count.lines.isEmpty)
        let named = try #require(try extra("What port does svc-800 use?", yaml, "yaml", tools: tools))
        #expect(named.text.contains("    port: 800") && named.lines == IndexSet(2_399...2_401))
        #expect(try extra("How many services are there?", yaml, "yaml", scope: .selection, tools: tools) == nil)
    }

    @Test(arguments: [true, false]) func aFunctionsCallers(tools: Bool) throws {
        let swift = "func load() {\n    fetch()\n}\n" + (1...900).map { "let value\($0) = \($0)\n" }.joined() + "func fetch() {}\n"
        let uses = try #require(try extra("Which function calls fetch?", swift, "swift", tools: tools))
        #expect(uses.text.contains("In load (line 1): 2|") && uses.lines.isSuperset(of: IndexSet([1, 2])))
    }
}
