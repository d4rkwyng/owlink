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
        #expect(outcome.answer == answer + "\n\n" + OwlChatOutcome.noEditNote)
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

    /// The outer block closes at the first bare line that is wide enough (CommonMark), here the 3-wide ```
    /// before "Tail". The 4-wide tagged line is content: the later 4-wide bare line is outside the outer block.
    @Test func taggedLineDoesNotBindToCloserOutsideOuterBlock() throws {
        let answer = "```markdown\nIntro\n````swift\nlet x = 1\n```\nTail\n````swift\nmore\n````"
        let block = try #require(OwlChatRunner.fencedBlockInfo(answer))
        #expect(block.tag == "markdown")
        #expect(block.body == "Intro\n````swift\nlet x = 1")
    }

    /// Same shape, but the trailing 4-wide line is bare: a second bare fence after the close stays ambiguous.
    @Test func bareFenceAfterOuterCloseStaysAmbiguous() {
        #expect(OwlChatRunner.fencedBlockInfo("```markdown\nIntro\n````swift\nlet x = 1\n```\nTail\n````") == nil)
    }

    /// Thread CPU time, min of 3, for N unclosed tagged lines inside one outer block. Input grows 20x: linear
    /// code read 19 to 26x and a quadratic scan 277 to 309x, so 80x leaves a busy Mac room and still catches a scan.
    @Test func unclosedTaggedLinesScaleLinearly() throws {
        func cpu(_ n: Int) throws -> Double {
            let body = String(repeating: "````swift\nx\n", count: n)
            let answer = "```markdown\n\(body)```"
            var best = Double.infinity
            for _ in 0..<3 {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let block = OwlChatRunner.fencedBlockInfo(answer)
                best = min(best, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9)
                #expect(block?.body == String(body.dropLast()))
            }
            return best
        }
        let small = try cpu(400), large = try cpu(8000)
        let ratio = large / max(small, 0.001)
        #expect(ratio < 80, "8000 vs 400 lines: \(large) s vs \(small) s, ratio \(ratio)")
    }
}
