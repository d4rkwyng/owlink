import Foundation
import Testing
@testable import CedricCore

@Suite struct OwlEditBoundaryTests {
    private func proposal(_ find: String, in text: String, replacingWith replacement: String) throws -> OwlEditProposal {
        let snapshot = OwlDocumentSnapshot(text: text, generation: 1)
        return try OwlEditProposal.anchored(find: find, replace: replacement, in: snapshot).get()
    }

    @Test func extendedNumberIsStale() throws {
        let p = try proposal("let n = 3", in: "let n = 3", replacingWith: "let n = 4")
        let live: NSString = "let n = 33"
        #expect(p.state(text: live, generation: 2) == .stale)
        #expect(!p.canApply(text: live, generation: 2))
        #expect(OwlEditProposal.refresh([p], text: live, generation: 2, readOnly: false).states == [.stale])
        #expect(p.revalidated(text: live, generation: 2, language: "swift", fileName: nil, script: nil) == p)
    }

    @Test func selectionCannotHideANewPrefix() throws {
        let text = "use(count)"
        var p = try proposal("count", in: text, replacingWith: "total")
        p.confine(to: p.range, in: text as NSString)
        let live: NSString = "use(_count)"
        #expect(p.state(text: live, generation: 2) == .stale)
        #expect(OwlEditProposal.refresh([p], text: live, generation: 2, readOnly: false).states == [.stale])
    }

    @Test func refreshChecksBoundariesPerCard() throws {
        let whole = try proposal("cat", in: "cat", replacingWith: "dog")
        let part = try proposal("cat", in: "cats", replacingWith: "dog")
        for (i, cards) in [[whole, part], [part, whole]].enumerated() {
            let result = OwlEditProposal.refresh(cards, text: "cats", generation: 2, readOnly: false)
            #expect(result.searches == 1)
            #expect(result.states[i] == .stale)
            #expect(result.states[1 - i] == .ready(part.range))
        }
    }

    @Test func movedPartialMatchStillApplies() throws {
        let p = try proposal("cat", in: "cats", replacingWith: "dog")
        let live: NSString = "🦉\n(cats)"
        let ready = OwlEditProposal.ApplyState.ready(live.range(of: "cat"))
        #expect(p.state(text: live, generation: 2) == ready)
        #expect(OwlEditProposal.refresh([p], text: live, generation: 2, readOnly: false).states == [ready])
    }

    @Test func embeddedCopyStillMakesMatchAmbiguous() throws {
        let p = try proposal("cat", in: "cat", replacingWith: "dog")
        let live: NSString = "cat cats"
        #expect(p.state(text: live, generation: 2) == .stale)
        #expect(OwlEditProposal.refresh([p], text: live, generation: 2, readOnly: false).states == [.stale])
    }
}
