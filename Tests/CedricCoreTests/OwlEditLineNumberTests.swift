import Testing
@testable import CedricCore

@Suite struct OwlEditLineNumberTests {
    // GUARD: An unnumbered insertion makes the whole replacement literal.
    @Test func preservesPrefixesAroundAnInsertedLine() throws {
        let snapshot = OwlDocumentSnapshot(text: "first\nlast", generation: 1)
        let call = OwlToolCall(name: "propose_edit", arguments: .object([
            "find": .string("1| first\n2| last"),
            "replace": .string("1| first\n  inserted\n2|   last"),
            "reason": .string("Insert a line")
        ]))
        let proposal = try #require(OwlTools.run(call, on: snapshot).proposal)
        #expect(proposal.original == snapshot.text)
        #expect(proposal.replacement == "1| first\n  inserted\n2|   last")
    }

    // GUARD: Retrying without the final newline still preserves mixed prefixes.
    @Test func preservesMixedPrefixesWhenRetryingWithoutAFinalNewline() throws {
        let snapshot = OwlDocumentSnapshot(text: "old", generation: 1)
        let proposal = try OwlEditProposal.anchored(
            find: "1| old\n", replace: "intro\n\n1| new\n", in: snapshot
        ).get()
        #expect(proposal.replacement == "intro\n\n1| new")
    }

    // GUARD: A year followed by a pipe can be literal data.
    @Test func preservesLiteralYearInReplacement() throws {
        let snapshot = OwlDocumentSnapshot(text: "foo", generation: 1)
        let replacement = "heading\n2024| keep"
        let proposal = try OwlEditProposal.anchored(
            find: "1| foo", replace: replacement, in: snapshot
        ).get()
        #expect(proposal.replacement == replacement)
    }

    // GUARD: An unnumbered tail protects both preceding prefixes.
    @Test func preservesMixedReplacementWithNumberedFirstLine() throws {
        let snapshot = OwlDocumentSnapshot(text: "foo", generation: 1)
        let replacement = "1| foo\n2024| keep\ntail"
        let proposal = try OwlEditProposal.anchored(
            find: "1| foo", replace: replacement, in: snapshot
        ).get()
        #expect(proposal.original == "foo")
        #expect(proposal.replacement == replacement)
    }

    // FIX: An unnumbered line after a carriage return also protects literal data.
    @Test func preservesMixedReplacementWithCarriageReturns() throws {
        let snapshot = OwlDocumentSnapshot(text: "foo", generation: 1)
        let replacement = "1| foo\r2024| keep\rtail"
        let proposal = try OwlEditProposal.anchored(
            find: "1| foo", replace: replacement, in: snapshot
        ).get()
        #expect(proposal.replacement == replacement)
    }

    // FIX: Empty CRLF lines do not disqualify an otherwise numbered replacement.
    @Test func stripsNumberedReplacementAcrossEmptyCRLFLines() throws {
        let snapshot = OwlDocumentSnapshot(text: "foo", generation: 1)
        let proposal = try OwlEditProposal.anchored(
            find: "1| foo", replace: "1| first\r\n\r\n2|   last", in: snapshot
        ).get()
        #expect(proposal.replacement == "first\r\n\r\n  last")
    }

    // GUARD: An exact literal match takes precedence over stripped matching.
    @Test func literalNumberedMatchKeepsItsPrefixes() throws {
        let snapshot = OwlDocumentSnapshot(text: "1| old", generation: 1)
        let replacement = "1| new\nextra"
        let proposal = try OwlEditProposal.anchored(
            find: snapshot.text, replace: replacement, in: snapshot
        ).get()
        #expect(proposal.original == snapshot.text)
        #expect(proposal.replacement == replacement)
    }

    // GUARD: A plain find gives no reason to strip replacement prefixes.
    @Test func plainFindKeepsNumberedReplacement() throws {
        let snapshot = OwlDocumentSnapshot(text: "old", generation: 1)
        let proposal = try OwlEditProposal.anchored(
            find: "old", replace: "1| new", in: snapshot
        ).get()
        #expect(proposal.replacement == "1| new")
    }

    // GUARD: A mixed find cannot trigger stripped matching.
    @Test func mixedFindIsNotStripped() {
        let mixed = "1| first\nlast"
        #expect(OwlTools.stripLineNumbers(mixed) == mixed)
        let snapshot = OwlDocumentSnapshot(text: "first\nlast", generation: 1)
        let result = OwlEditProposal.anchored(find: mixed, replace: "new", in: snapshot)
        #expect(result == .failure(.notFound))
    }
}
