import Foundation
import Testing
@testable import CedricCore

/// "Which function calls retryTurn?" in a long file: "no calls to it appear elsewhere", or lines without a function.
@Suite struct CodeUsesTests {
    static func uses(_ name: String, _ text: String, _ language: String = "swift") -> CodeUses.Uses? {
        CodeUses.uses(of: name, in: text as NSString, lines: LineIndex(text as NSString), language: language)
    }

    @Test func theNameAskedAbout() {
        for (q, n) in [("Which function calls retryTurn?", "retryTurn"), ("who calls save()?", "save"), ("Where is `MAX_ITEMS` used?", "MAX_ITEMS"),
                       ("Where is the TAX constant used?", "TAX"), ("What are the callers of Foo::bar?", "Foo::bar"), ("Is parseLedger ever called?", "parseLedger"),
                       ("Which functions use the variable count?", "count"), ("Where is parse_row() called?", "parse_row")] {
            #expect(CodeUses.nameAsked(in: q) == n, "\(q)")
        }
        for q in ["What does retryTurn call?", "What is this file about?", "Fix the function called save.", "Where is the most memory used?", "What does save do?", ""] {
            #expect(CodeUses.nameAsked(in: q) == nil, "\(q) \(CodeUses.nameAsked(in: q) ?? "")")
        }
    }

    @Test func swiftCallersAreNamed() throws {
        let f = try #require(Self.uses("retry", """
        struct A {
            /// retry is explained here
            static func first(_ a: Int,
                              b: Int) async throws -> String? {
                if a > 0 {
                    return try await retry(a)
                }
                return nil
            }

            private static func retry(_ n: Int) -> String? { nil }

            init(x: Int) {
                _ = Self.retry(x)
            }
            let retrying = 1
        }
        """))
        #expect(f.text == """
        retry is used on 2 lines, in first (line 3), init (line 13).
        Defined: 11| private static func retry(_ n: Int) -> String? { nil }
        In first (line 3): 6| return try await retry(a)
        In init (line 13): 14| _ = Self.retry(x)
        """)
        #expect(f.lines == IndexSet([3, 6, 11, 13, 14]))
    }

    @Test func otherLanguages() throws {
        let py = try #require(Self.uses("load", "def load(p):\n    return p\n\nclass A:\n    def go(self):\n        # load is slow\n        for x in y:\n            load(x)\n\nload(1)\n", "python"))
        #expect(py.text.hasPrefix("load is used on 2 lines, in go (line 5).") && py.text.contains("In no function: 10| load(1)"))
        let js = try #require(Self.uses("load", "export const run = async (a) => {\n  await load(a);\n};\nfunction load(a) {\n  return a;\n}\n", "javascript"))
        #expect(js.text.contains("In run (line 1): 2| await load(a);"))
        let c = try #require(Self.uses("load", "static int load(int a)\n{\n    return a;\n}\n\nint main(int argc, char **argv) {\n    if (argc) {\n        load(argc);\n    }\n}\n", "c"))
        #expect(c.text.hasPrefix("load is used on 1 line, in main (line 6).") && c.text.contains("Defined: 1| static int load(int a)"))
    }

    @Test func noUseAndNoName() throws {
        #expect(try #require(Self.uses("load", "def load(p):\n    return p\n", "python")).text.hasPrefix("load is on no line but the one that defines it"))
        #expect(Self.uses("save", "def load(p):\n    return p\n", "python") == nil)
        #expect(Self.uses("save", "key: save\n", "yaml") == nil)
        #expect(Self.uses("save", "") == nil)
    }
}
