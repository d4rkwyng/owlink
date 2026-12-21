import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// opus-16: parallel propose_edit calls (the Apple model's tool runner issues them together) must never get a sixth
/// or an overlapping proposal past the limits: the last look and the append are one locked step.
@Suite struct OwlProposalRaceTests {
    private static let text = (0..<12).map { "item-\($0) is here" }.joined(separator: "\n")

    private func edit(_ find: String, _ replace: String) -> OwlToolCall {
        OwlToolCall(name: "propose_edit", arguments: .object(["find": .string(find), "replace": .string(replace), "reason": .string("r")]))
    }

    @Test func parallelEditsNeverPassTheLimit() {
        for round in 0..<150 {
            let s = OwlDocumentSnapshot(text: Self.text, generation: 1, fileName: "n.md", language: "markdown")
            let box = OwlToolbox(snapshot: s, allowed: [.proposeEdit])
            DispatchQueue.concurrentPerform(iterations: 12) { i in
                _ = box.run(edit("item-\(i) is here", "item-\(i) is there"))
            }
            #expect(box.proposals.count == OwlTools.maxProposals, "round \(round): \(box.proposals.count) proposals")
            if box.proposals.count != OwlTools.maxProposals { return }
        }
    }

    @Test func parallelOverlappingEditsAdmitOnlyOne() {
        for round in 0..<150 {
            let s = OwlDocumentSnapshot(text: Self.text, generation: 1, fileName: "n.md", language: "markdown")
            let box = OwlToolbox(snapshot: s, allowed: [.proposeEdit])
            // Eight different edits of the same text: they all overlap one another.
            DispatchQueue.concurrentPerform(iterations: 8) { i in
                _ = box.run(edit("item-3 is here", "item-3 is there \(i)"))
            }
            #expect(box.proposals.count == 1, "round \(round): \(box.proposals.count) overlapping proposals")
            if box.proposals.count != 1 { return }
        }
    }

    @Test func sequentialBehaviourIsUnchanged() {
        let s = OwlDocumentSnapshot(text: Self.text, generation: 1, fileName: "n.md", language: "markdown")
        let box = OwlToolbox(snapshot: s, allowed: [.proposeEdit])
        for i in 0..<7 { _ = box.run(edit("item-\(i) is here", "item-\(i) is there")) }
        #expect(box.proposals.count == OwlTools.maxProposals)
        #expect(!box.run(edit("item-9 is here", "x")).ok)
    }
}
