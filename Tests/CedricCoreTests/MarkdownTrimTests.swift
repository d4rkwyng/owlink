import Testing
@testable import CedricCore

extension OwlFixesTests {
    // FIX
    @Test func fencedCodeDoesNotTriggerTrim() {
        let text = "```\na \nb \nc \nd \ne \n```\n"
        #expect(find(RulesHintProvider.trailingID, text, language: "markdown") == nil)
    }

    @Test func markdownTrimKeepsSingleSpacesInsideFences() throws {
        let text = "one \ntwo \n```\ncode \n```\nthree \nfour \nfive \n"
        let hint = try #require(find(RulesHintProvider.trailingID, text, language: "markdown"))
        #expect(apply(hint, to: text) == "one\ntwo\n```\ncode \n```\nthree\nfour\nfive\n")
    }

    // GUARD
    @Test func markdownTrimStillTrimsFiveProseLines() throws {
        let text = "one \ntwo \nthree \nfour \nfive \n"
        let hint = try #require(find(RulesHintProvider.trailingID, text, language: "markdown"))
        #expect(apply(hint, to: text) == "one\ntwo\nthree\nfour\nfive\n")
    }

    @Test func markdownTrimPreservesHardBreaksAndFencedSpaces() throws {
        let text = "one \ntwo  \nthree \n~~~\ncode  \n~~~\nfour \nfive \nsix \n"
        let hint = try #require(find(RulesHintProvider.trailingID, text, language: "markdown"))
        #expect(apply(hint, to: text) == "one\ntwo  \nthree\n~~~\ncode  \n~~~\nfour\nfive\nsix\n")
    }

    @Test func plainTextTrimStillTrimsBetweenFenceMarkers() throws {
        let text = "```\na \nb \nc \nd \ne \n```\n"
        let hint = try #require(find(RulesHintProvider.trailingID, text, language: "plain"))
        #expect(apply(hint, to: text) == "```\na\nb\nc\nd\ne\n```\n")
    }

    @Test func trimStillKeepsPowerShellHereStringSpaces() throws {
        let text = "a \nb \n$x = @'\nraw \n'@\nc \nd \ne \n"
        let hint = try #require(find(RulesHintProvider.trailingID, text, language: "powershell"))
        #expect(apply(hint, to: text) == "a\nb\n$x = @'\nraw \n'@\nc\nd\ne\n")
    }
}
