import Testing
@testable import CedricCore

@Suite struct OwlEditLineNumberTests {
    @Test func stripsPrefixesAroundAnInsertedLine() throws {
        let snapshot = OwlDocumentSnapshot(text: "first\nlast", generation: 1)
        let call = OwlToolCall(name: "propose_edit", arguments: .object([
            "find": .string("1| first\n2| last"),
            "replace": .string("1| first\n  inserted\n2|   last"),
            "reason": .string("Insert a line")
        ]))
        let proposal = try #require(OwlTools.run(call, on: snapshot).proposal)
        #expect(proposal.original == snapshot.text)
        #expect(proposal.replacement == "first\n  inserted\n  last")
    }

    @Test func stripsPrefixesWhenRetryingWithoutAFinalNewline() throws {
        let snapshot = OwlDocumentSnapshot(text: "old", generation: 1)
        let proposal = try OwlEditProposal.anchored(
            find: "1| old\n", replace: "intro\n\n1| new\n", in: snapshot
        ).get()
        #expect(proposal.replacement == "intro\n\nnew")
    }

    @Test func literalNumberedMatchKeepsItsPrefixes() throws {
        let snapshot = OwlDocumentSnapshot(text: "1| old", generation: 1)
        let replacement = "1| new\nextra"
        let proposal = try OwlEditProposal.anchored(
            find: snapshot.text, replace: replacement, in: snapshot
        ).get()
        #expect(proposal.original == snapshot.text)
        #expect(proposal.replacement == replacement)
    }

    @Test func plainFindKeepsNumberedReplacement() throws {
        let snapshot = OwlDocumentSnapshot(text: "old", generation: 1)
        let proposal = try OwlEditProposal.anchored(
            find: "old", replace: "1| new", in: snapshot
        ).get()
        #expect(proposal.replacement == "1| new")
    }

    @Test func mixedFindIsNotStripped() {
        let mixed = "1| first\nlast"
        #expect(OwlTools.stripLineNumbers(mixed) == mixed)
        let snapshot = OwlDocumentSnapshot(text: "first\nlast", generation: 1)
        let result = OwlEditProposal.anchored(find: mixed, replace: "new", in: snapshot)
        #expect(result == .failure(.notFound))
    }
}
