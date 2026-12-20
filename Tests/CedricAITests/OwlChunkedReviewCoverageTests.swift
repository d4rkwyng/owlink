import Foundation
import Testing
import CedricAI
import CedricCore

/// astra-21 / astra-817: a stopped or failed whole-document review never says "Reviewed lines A-B" across a
/// too-long line it skipped; it counts the lines it did read.
@Suite struct OwlChunkedReviewCoverageTests {
    private func review(_ text: String, failAt: Int? = nil) async -> OwlChunkedReviewRunner.Result {
        let snapshot = OwlDocumentSnapshot(text: text, generation: 1)
        let request = OwlChunkedReviewTests.request(snapshot, action: .summarise)
        // "1| a\n2| b" is 9 units: two one-letter lines fit a part, "oversized" never does.
        let plan = OwlChunkedReview.plan(snapshot, budget: 9)
        let engine = OwlChunkedReviewTests.Engine(failAt: failAt, reply: "Summary.")
        return await OwlChunkedReviewRunner.run(request, plan: plan, engine: engine,
                                                describeError: { _ in "Offline" }) { _, _ in }
    }

    @Test func aStopAfterASkippedLineCountsTheLinesReadNotARange() async {
        let result = await review("a\noversized\nc")
        let stopped = result.published(cancelled: true)
        let skipped = OwlChunkedReview.tooLongNote(first: 2, last: 2)
        #expect(stopped.stopped && stopped.error == nil)
        #expect(stopped.outcome.answer.hasPrefix("Reviewed 2 of 3 lines.\n\n" + skipped))
        #expect(!stopped.outcome.answer.contains("Reviewed lines"))
    }

    @Test func aFailureCountsOverlappingPartsOnceAcrossTheGap() async {
        // Parts read: 1-2, 2-3 and 5-6. Line 4 was skipped and 6-7 failed.
        let result = await review("a\nb\nc\noversized\ne\nf\ng", failAt: 4)
        let skipped = OwlChunkedReview.tooLongNote(first: 4, last: 4)
        #expect(result.outcome.answer.hasPrefix("Reviewed 5 of 7 lines.\n\n" + skipped))
        #expect(result.outcome.answer.hasSuffix("The review stopped: Offline"))
    }

    @Test func aRunOfLinesAfterALeadingSkipStillKeepsItsRange() async {
        let result = await review("oversized\na\nb\nc", failAt: 2)
        let note = OwlChunkedReview.partialNote(first: 2, last: 3, total: 4)
        #expect(result.outcome.answer.hasPrefix(note + "\n\n" + OwlChunkedReview.tooLongNote(first: 1, last: 1)))
    }

    @Test func aFirstPartFailureReportsNoCoverage() async {
        let result = await review("a\nb\nc", failAt: 1)
        #expect(result.outcome.answer.hasPrefix("No document lines were reviewed."))
    }

    @Test func theCountNoteIsAStatusNoteNotEvidenceThatLinesWereRead() {
        let note = OwlChunkedReview.partialCountNote(reviewed: 2, total: 3)
        let blanked = OwlChunkedReview.withoutStatusNotes(note + "\nLine 2 says hi")
        #expect(blanked == String(repeating: "_", count: (note as NSString).length) + "\nLine 2 says hi")
    }
}
