import Foundation
import Testing
@testable import CedricCore

#if os(macOS)
/// An entity-reference loop (a "billion laughs" DOCTYPE) needs its own
/// sentence. The unknown-entity advice stays on the other three codes.
@Suite struct Xml02EntityLoopTests {
    /// A "billion laughs" DOCTYPE: a0 is ten x's, each next entity is ten
    /// references to the one before, so a<levels> expands to 10^(levels+1).
    static func laughs(levels: Int) -> String {
        var dtd = "<!DOCTYPE r [<!ENTITY a0 \"xxxxxxxxxx\">"
        if levels > 0 { for i in 1...levels { dtd += "<!ENTITY a\(i) \"" + String(repeating: "&a\(i - 1);", count: 10) + "\">" } }
        return dtd + "]><r>&a\(levels);</r>"
    }

    /// A loop is stopped by XML. The message must not suggest “&amp;” or say the name is unknown.
    @Test func xml02LoopMessageDoesNotAdviseAmpersand_FIX() throws {
        let problem = try #require(ConfigRules.xmlProblem(Self.laughs(levels: 5)))
        #expect(!problem.message.contains("&amp;"))
        #expect(!problem.message.contains("doesn’t know"))
    }

    /// A loop and an undeclared entity are different faults, so their messages differ.
    @Test func xml02LoopMessageDiffersFromUnknownEntity_FIX() throws {
        let loop = try #require(ConfigRules.xmlProblem(Self.laughs(levels: 5)))
        let unknown = try #require(ConfigRules.xmlProblem("<r>&nope;</r>"))
        #expect(loop.message != unknown.message)
    }

    /// The existing configXMLProblemReturns check still needs the word “entity”.
    @Test func xml02LoopStillNamesAnEntity_GUARD() throws {
        let problem = try #require(ConfigRules.xmlProblem(Self.laughs(levels: 5)))
        #expect(problem.message.localizedCaseInsensitiveContains("entity"))
    }

    /// An undeclared entity keeps today’s ampersand advice, reported on line 1.
    @Test func xml02UndeclaredEntityKeepsOldMessage_GUARD() throws {
        let problem = try #require(ConfigRules.xmlProblem("<r>&nope;</r>"))
        #expect(problem.message == "an “&” starts an entity XML doesn’t know (write “&amp;” for a plain &)")
        #expect(problem.line == 1)
    }

    /// The loop still names a line. Only the wording changes.
    @Test func xml02LoopReportsALine_GUARD() throws {
        let problem = try #require(ConfigRules.xmlProblem(Self.laughs(levels: 5)))
        #expect(problem.line >= 1)
    }

    /// A written-out ampersand is well-formed and stays quiet.
    @Test func xml02WellFormedStillNil_GUARD() {
        #expect(ConfigRules.xmlProblem("<r>a &amp; b</r>") == nil)
    }
}
#endif
