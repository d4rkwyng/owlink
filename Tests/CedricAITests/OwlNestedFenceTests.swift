import Foundation
import Testing
import CedricAI
import CedricCore

extension OwlRewriteFenceTests {
    @Test func commentKeepsWholeDocumentTail() async throws {
        let body = "let n = 1 // Write ```\nprint(n)"
        let outcome = try await run("```swift\n\(body)\n```", doc: "let n = 1\nprint(n)")
        #expect(outcome.proposal?.replacement == body)
    }

    @Test func taggedExampleKeepsSelectionTail() async throws {
        let selection = "Old introduction.\n```swift\nprint(1)\n```\nClosing line."
        let doc = "Before\n\(selection)\nAfter"
        let snapshot = OwlDocumentSnapshot(text: doc, generation: 1, selection: (doc as NSString).range(of: selection),
                                           language: "markdown")
        let context = try #require(OwlChatContext.build(snapshot, scope: .selection, budget: 6000))
        let request = OwlChatRequest(question: "Rewrite", action: .rewrite, context: context, snapshot: snapshot,
                                     useTools: false, prose: true)
        let body = "New introduction.\n```swift\nprint(1)\n```\nClosing line."
        let engine = Answering(answer: "```markdown\n\(body)\n```\nUpdated the introduction.")
        let outcome = try await OwlChatRunner.run(request, engine: engine) { _ in }
        let proposal = try #require(outcome.proposal)
        #expect(proposal.range == snapshot.selection)
        #expect(proposal.replacement == body)
    }

    @Test func ambiguousBareFencesGiveNoCard() async throws {
        let answer = "```markdown\nNew introduction.\n```\ncode sample\n```\nClosing line.\n```"
        let outcome = try await run(answer, doc: "Old introduction.\nClosing line.", language: "markdown", fileName: "a.md")
        #expect(outcome.proposal == nil)
        #expect(outcome.answer == answer)
    }

    @Test func longerFenceKeepsBareExample() throws {
        let body = "Intro.\n```\ncode sample\n```\nClosing line."
        let block = try #require(OwlChatRunner.fencedBlockInfo("````markdown\n\(body)\n````"))
        #expect(block.tag == "markdown")
        #expect(block.body == body)
    }

    @Test func missingOuterCloseGivesNoBlock() {
        #expect(OwlChatRunner.fencedBlock("```markdown\nIntro.\n```swift\nprint(1)\n```") == nil)
        #expect(OwlChatRunner.fencedBlock("```swift\nlet n = 1 // ```") == nil)
    }

    @Test func firstBlockKeepsTagAndWhitespace() throws {
        let answer = "Here it is.\n``` swift \n  first  \n\n```\nAnother example.\n```text\nsecond\n```"
        let block = try #require(OwlChatRunner.fencedBlockInfo(answer))
        #expect(block.tag == "swift")
        #expect(block.body == "  first  \n")
    }

    @Test func plainAndUnfinishedAnswersGiveNoBlock() {
        #expect(OwlChatRunner.fencedBlock("No change.") == nil)
        #expect(OwlChatRunner.fencedBlock("```text\nUnfinished") == nil)
    }

    @Test func unclosedWiderTaggedLineInsideOuterIsContent() throws {
        let body = "Intro.\n````swift\nlet n = 1"
        let block = try #require(OwlChatRunner.fencedBlockInfo("```markdown\n\(body)\n```\nDone."))
        #expect(block.tag == "markdown")
        #expect(block.body == body)
    }

    @Test func unclosedTaggedLineInsideLongerOuterIsContent() throws {
        let body = "Intro.\n`````swift\nlet n = 1"
        let block = try #require(OwlChatRunner.fencedBlockInfo("````markdown\n\(body)\n````\nDone."))
        #expect(block.tag == "markdown")
        #expect(block.body == body)
    }

    @Test func closedTaggedExampleInsideOuterIsExact() throws {
        let body = "Intro.\n```swift\nprint(1)\n```\nClosing line."
        let block = try #require(OwlChatRunner.fencedBlockInfo("```markdown\n\(body)\n```\nDone."))
        #expect(block.body == body)
        let wide = "Intro.\n````swift\nprint(1)\n````\nClosing line."
        let wideBlock = try #require(OwlChatRunner.fencedBlockInfo("`````markdown\n\(wide)\n`````"))
        #expect(wideBlock.body == wide)
    }
}
