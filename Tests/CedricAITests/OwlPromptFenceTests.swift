import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// fable-14: the document block in a chat turn is fenced one backtick longer than any run inside it, so a line of
/// the document cannot close it early; a document without a run of three keeps the plain three-backtick fence.
@Suite struct OwlPromptFenceTests {
    private func userTurn(_ text: String) throws -> String {
        let s = OwlDocumentSnapshot(text: text, generation: 1, selection: NSRange(location: 0, length: 0),
                                    visible: NSRange(location: 0, length: (text as NSString).length), fileName: "n.md", language: "markdown")
        let ctx = try #require(OwlChatContext.build(s, scope: .visible, budget: 6000))
        let m = OwlPrompts.chatMessages(question: "What is this?", context: ctx, language: "Markdown", fileName: "n.md",
                                        history: [], toolsOn: false, model: "x")
        guard case .user(let user) = m.last else { Issue.record("no user turn"); return "" }
        return user
    }

    @Test func aDocumentWithItsOwnFenceGetsALongerOne() throws {
        let user = try userTurn("intro\n```swift\nlet a = 1\n```\n````\nfour\n````\nafter")
        let lines = user.components(separatedBy: "\n")
        let fences = lines.filter { !$0.isEmpty && $0.allSatisfy { $0 == "`" } }
        // The document's own rows are numbered ("2| ```swift"), so only the block's two fences stand alone.
        #expect(fences == ["`````", "`````"], "\(fences)")
        #expect(user.contains("2| ```swift") && user.hasSuffix("What is this?"))
    }

    @Test func aPlainDocumentKeepsTheThreeBacktickFence() throws {
        let user = try userTurn("one\ntwo")
        #expect(user.contains("\n```\n1| one\n2| two\n```\n\nWhat is this?"), "\(user)")
    }

    @Test func fenceAroundCountsTheLongestRun() {
        #expect(OwlPrompts.fence(around: "no ticks") == "```")
        #expect(OwlPrompts.fence(around: "a `` b") == "```")
        #expect(OwlPrompts.fence(around: "a ``` b") == "````")
        #expect(OwlPrompts.fence(around: "x ```` y ``` z") == "`````")
    }
}
