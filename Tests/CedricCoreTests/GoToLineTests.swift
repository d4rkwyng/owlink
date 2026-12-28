import Testing
import CedricCore

@Suite struct GoToLineTests {
    // FIX
    @Test(arguments: ["١٢:3", "１２:３", "12:٣"])
    func unicodeLineAndColumn(_ input: String) throws {
        let target = try #require(GoToLine.parse(input))
        #expect(target.line == 12)
        #expect(target.column == 3)
    }

    @Test func persianLine() throws {
        let target = try #require(GoToLine.parse("۱۲"))
        #expect(target.line == 12)
        #expect(target.column == nil)
    }

    @Test(arguments: [":3", "abc:3", "  :3"])
    func columnCannotReplaceLine(_ input: String) {
        #expect(GoToLine.parse(input) == nil)
    }

    // GUARD
    @Test func asciiLine() throws {
        let target = try #require(GoToLine.parse("12"))
        #expect(target.line == 12)
        #expect(target.column == nil)
    }

    @Test(arguments: ["12:3", " 12 : 3 "])
    func asciiLineAndColumn(_ input: String) throws {
        let target = try #require(GoToLine.parse(input))
        #expect(target.line == 12)
        #expect(target.column == 3)
    }

    @Test(arguments: ["12:3:", "12::3", "12:  :3", "12:3:4", "+12:3", "12:+3", " +１２ : +٣ "])
    func firstNonemptyColumnWithOptionalPlus(_ input: String) throws {
        let target = try #require(GoToLine.parse(input))
        #expect(target.line == 12)
        #expect(target.column == 3)
    }

    @Test(arguments: ["12::", "+12"])
    func lineWithNoNonemptyColumn(_ input: String) throws {
        let target = try #require(GoToLine.parse(input))
        #expect(target.line == 12)
        #expect(target.column == nil)
    }

    @Test(arguments: ["", "0", "abc", "²", "+", "++12", "+ 12", "+0", "\(Int.max)0"])
    func invalidTarget(_ input: String) {
        #expect(GoToLine.parse(input) == nil)
    }

    @Test(arguments: [
        "12:", "12:abc", "12:0", "12:-1", "12:\(Int.max)0",
        "12::abc:3", "12:0:3", "12:++3", "12:+\(Int.max)0:3"
    ])
    func invalidColumnKeepsLine(_ input: String) throws {
        let target = try #require(GoToLine.parse(input))
        #expect(target.line == 12)
        #expect(target.column == nil)
    }
}
