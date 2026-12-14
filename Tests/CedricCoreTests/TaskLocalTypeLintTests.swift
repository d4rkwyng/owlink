import Foundation
import Testing

/// No `@TaskLocal` in Sources/ or ios/ may hold a function-typed value
/// (`->` in its type, directly or through a typealias). The 0.7.2 candidate
/// bound two task-locals typed `(@Sendable () -> Bool)?` and was seen crashing in
/// `TaskLocal.Storage.pushValue` on macOS 14 and 15 (not with a nominal wrapper),
/// while every host test (on a newer runtime) passed. Wrap the closure in a nominal
/// type (`SendGate.Check`).
/// Static: reads the sources, builds nothing.
@Suite(.offPool) struct TaskLocalTypeLintTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// `name: type` of every @TaskLocal declaration in `text`, with 1-based line numbers.
    static func taskLocals(in text: String) -> [(line: Int, name: String, type: String)] {
        let lines = text.components(separatedBy: "\n")
        var found: [(Int, String, String)] = []
        for (i, raw) in lines.enumerated() {
            let code = raw.components(separatedBy: "//").first ?? raw
            guard let at = code.range(of: "@TaskLocal") else { continue }
            // The declaration is on this line, or the next one when the attribute stands alone.
            var decl = String(code[at.upperBound...])
            if !decl.contains("var "), i + 1 < lines.count { decl += " " + (lines[i + 1].components(separatedBy: "//").first ?? "") }
            guard let v = decl.range(of: "var ") else { continue }
            let rest = decl[v.upperBound...]
            guard let colon = rest.firstIndex(of: ":") else { continue }
            let name = rest[..<colon].trimmingCharacters(in: .whitespaces)
            var type = String(rest[rest.index(after: colon)...])
            if let eq = type.range(of: " = ") ?? type.range(of: "=") { type = String(type[..<eq.lowerBound]) }
            found.append((i + 1, name, type.trimmingCharacters(in: .whitespaces)))
        }
        return found
    }

    /// Names declared `typealias X = <something with ->>`.
    static func functionAliases(in text: String) -> Set<String> {
        let re = try! NSRegularExpression(pattern: #"typealias\s+(\w+)\s*=\s*[^\n]*->"#)
        let ns = text as NSString
        return Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
    }

    /// Problems in `files` (path -> text).
    static func problems(_ files: [String: String]) -> [String] {
        let aliases = files.values.reduce(into: Set<String>()) { $0.formUnion(functionAliases(in: $1)) }
        var out: [String] = []
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            for t in taskLocals(in: text) {
                let words = Set(t.type.components(separatedBy: CharacterSet.alphanumerics.union(["_"]).inverted))
                if t.type.contains("->") || !words.isDisjoint(with: aliases) {
                    out.append("\(path):\(t.line): @TaskLocal \(t.name) holds a function type (\(t.type)). The 0.7.2 candidate's function-typed task-locals were seen with an EXC_BAD_ACCESS in swift::TaskLocal::Storage::pushValue (OwlScheduler.start) on macOS 14 and 15; wrap the closure in a nominal Sendable struct, like SendGate.Check.")
                }
            }
        }
        return out
    }

    static func sources() throws -> [String: String] {
        var files: [String: String] = [:]
        for dir in ["Sources", "ios"] {
            let base = root.appendingPathComponent(dir)
            guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let u as URL in e where u.pathExtension == "swift" {
                files[String(u.path.dropFirst(root.path.count + 1))] = try String(contentsOf: u, encoding: .utf8)
            }
        }
        return files
    }

    @Test func noTaskLocalInTheCheckoutHoldsAFunctionType() throws {
        let files = try Self.sources()
        #expect(files.count > 50, "found only \(files.count) Swift files under Sources/ and ios/")
        // The lint must see the task-locals it guards, or it passes by reading nothing.
        let seen = files.values.flatMap { Self.taskLocals(in: $0).map(\.name) }
        #expect(seen.contains("current") && seen.contains("sameQuiet") && seen.contains("intent"), "task-locals seen: \(seen)")
        let p = Self.problems(files)
        #expect(p.isEmpty, "\(p.joined(separator: "\n"))")
    }

    @Test func theShapesThatCrashedAreCaught() {
        let old = """
        public enum SendGate {
            @TaskLocal public static var current: (@Sendable () -> Bool)?
            @TaskLocal
            public static var sameQuiet: (@Sendable () -> Bool)?
        }
        """
        let alias = """
        typealias Ask = @Sendable () -> Bool
        enum G { @TaskLocal static var ask: Ask? }
        """
        let p = Self.problems(["Old.swift": old, "Alias.swift": alias])
        #expect(p.count == 3, "\(p)")
        #expect(p.contains { $0.hasPrefix("Old.swift:2: @TaskLocal current") })
        #expect(p.contains { $0.hasPrefix("Old.swift:3: @TaskLocal sameQuiet") })
        #expect(p.contains { $0.hasPrefix("Alias.swift:2: @TaskLocal ask") })
    }

    /// astra-701: the type may stand on the line after `var x:`.
    @Test func multiLineTaskLocalTypeIsCaught_FIX() {
        let direct = """
        enum G {
            @TaskLocal static var x:
                (@Sendable () -> Bool)?
        }
        """
        let viaAlias = """
        typealias Callback = @Sendable () -> Void
        enum H {
            @TaskLocal
            static var y:
                Callback?
        }
        """
        let p = Self.problems(["Direct.swift": direct, "Via.swift": viaAlias])
        #expect(p.count == 2, "\(p)")
        #expect(p.contains { $0.hasPrefix("Direct.swift:2: @TaskLocal x") }, "\(p)")
        #expect(p.contains { $0.hasPrefix("Via.swift:3: @TaskLocal y") }, "\(p)")
    }

    /// astra-701: a generic typealias to a function type is still a function type.
    @Test func genericFunctionAliasIsCaught_FIX() {
        let src = """
        typealias GateCallback<T> = @Sendable (T) -> Void
        enum G { @TaskLocal static var cb: GateCallback<Int>? }
        """
        let p = Self.problems(["Gen.swift": src])
        #expect(p.count == 1, "\(p)")
        #expect(p.contains { $0.hasPrefix("Gen.swift:2: @TaskLocal cb") }, "\(p)")
    }

    @Test func nominalMultiLineTaskLocalStaysClean_GUARD() {
        let ok = """
        public enum SendGate {
            public struct Check: Sendable { public let ask: @Sendable () -> Bool }
            @TaskLocal public static var current:
                Check?
            @TaskLocal
            public static var other:
                Check?
        }
        """
        #expect(Self.problems(["Ok.swift": ok]).isEmpty)
    }

    @Test func nonFunctionGenericAliasStaysClean_GUARD() {
        let ok = """
        typealias Box<T> = [T]
        enum G { @TaskLocal static var b: Box<Int>? }
        """
        #expect(Self.problems(["Box.swift": ok]).isEmpty)
    }

    /// A one-line declaration must not borrow an arrow from the line below it.
    @Test func singleLineTaskLocalDoesNotReadTheNextLine_GUARD() {
        let ok = """
        enum G {
            @TaskLocal static var n: Int?
            static let f: @Sendable () -> Void = {}
        }
        """
        #expect(Self.problems(["One.swift": ok]).isEmpty)
    }

    @Test func nominalAndEnumTaskLocalsPass() {
        let ok = """
        public enum SendGate {
            public struct Check: Sendable { public let ask: @Sendable () -> Bool }
            @TaskLocal public static var current: Check?
            @TaskLocal public static var intent: BuiltInLoadIntent = .automatic
            @TaskLocal public static var contextTokensLimit: Int?   // a comment -> with an arrow
        }
        """
        #expect(Self.problems(["Ok.swift": ok]).isEmpty)
    }
}
