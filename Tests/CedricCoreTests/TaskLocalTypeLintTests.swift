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

    /// Following lines joined onto a wrapped declaration, and the type text standing in for "never closed".
    static let maxJoin = 4
    static let unclosedMarker = "<unclosed>"

    /// `name: type` of every @TaskLocal declaration in `text`, with 1-based line numbers
    /// of the `@TaskLocal` line. An attribute alone on its line joins the next line.
    /// While the text after `:` is blank (trimmed, and still blank after a ` = ` or `=`
    /// strip), up to four following lines are joined so a wrapped type is visible.
    /// A type already on the declaration line is not read ahead.
    static func taskLocals(in text: String) -> [(line: Int, name: String, type: String)] {
        // Name and the text after `:`, with a ` = ` or `=` value removed and whitespace trimmed.
        // Nil when `decl` has no `var ` or no colon (nothing to join onto yet).
        func parsed(_ decl: String) -> (name: String, type: String)? {
            guard let v = decl.range(of: "var ") else { return nil }
            let rest = decl[v.upperBound...]
            guard let colon = rest.firstIndex(of: ":") else { return nil }
            let name = rest[..<colon].trimmingCharacters(in: .whitespaces)
            var type = String(rest[rest.index(after: colon)...])
            if let eq = type.range(of: " = ") ?? type.range(of: "=") { type = String(type[..<eq.lowerBound]) }
            return (name, type.trimmingCharacters(in: .whitespaces))
        }

        // True while the type is blank or has more `(` than `)`, so a wrapped function type is joined.
        func wantsMore(_ decl: String) -> Bool {
            guard let t = parsed(decl)?.type else { return false }
            return t.isEmpty || t.filter { $0 == "(" }.count > t.filter { $0 == ")" }.count
        }

        let lines = text.components(separatedBy: "\n")
        var found: [(Int, String, String)] = []
        for (i, raw) in lines.enumerated() {
            let code = raw.components(separatedBy: "//").first ?? raw
            guard let at = code.range(of: "@TaskLocal") else { continue }
            // The declaration is on this line, or the next one when the attribute stands alone.
            var decl = String(code[at.upperBound...])
            var next = i + 1
            if !decl.contains("var "), next < lines.count {
                decl += " " + (lines[next].components(separatedBy: "//").first ?? "")
                next += 1
            }
            // A wrapped type leaves nothing after `:`, or an unclosed `(`. Join following lines
            // while that holds, at most four. A one-line type does not read ahead.
            // If it is still open after that, the lint reports it instead of passing a partial type.
            var joined = 0
            while joined < Self.maxJoin, next < lines.count, wantsMore(decl) {
                decl += " " + (lines[next].components(separatedBy: "//").first ?? "")
                next += 1
                joined += 1
            }
            guard let item = parsed(decl) else { continue }
            found.append((i + 1, item.name, wantsMore(decl) ? Self.unclosedMarker : item.type))
        }
        return found
    }

    /// Names declared `typealias Name = <something with ->>`, including an optional
    /// generic parameter clause (`typealias Name<T> = ... -> ...`).
    static func functionAliases(in text: String) -> Set<String> {
        let re = try! NSRegularExpression(pattern: #"typealias\s+(\w+)(?:\s*<[^>\n]*>)?\s*=\s*[^\n]*->"#)
        let ns = text as NSString
        return Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
    }

    /// Problems in `files` (path -> text).
    static func problems(_ files: [String: String]) -> [String] {
        let aliases = files.values.reduce(into: Set<String>()) { $0.formUnion(functionAliases(in: $1)) }
        var out: [String] = []
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            for t in taskLocals(in: text) {
                if t.type == Self.unclosedMarker {
                    out.append("\(path):\(t.line): @TaskLocal \(t.name): type not closed within \(Self.maxJoin) lines")
                    continue
                }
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

    /// astra-701 follow-up: the `->` may fall on a later line than the first type text.
    @Test func wrappedArrowOnLaterLineIsCaught_FIX() {
        let src = """
        enum G {
            @TaskLocal static var x:
                (@Sendable ()
                    -> Bool)?
        }
        """
        let p = Self.problems(["Wrap.swift": src])
        #expect(p.count == 1, "\(p)")
        #expect(p.contains { $0.hasPrefix("Wrap.swift:2: @TaskLocal x") }, "\(p)")
        // Never closed within the cap: reported, not passed as a partial type.
        let open = """
        enum G {
            @TaskLocal static var y:
                (Int,
                 Int,
                 Int,
                 Int,
                 Int
        }
        """
        let q = Self.problems(["Open.swift": open])
        #expect(q.count == 1 && q[0].contains("type not closed within 4 lines"), "\(q)")
    }

    /// A wrapped declaration whose type never shows up within the cap is a problem, not a pass.
    @Test func unclosedWrappedTypeIsReported_GUARD() {
        let blank = """
        enum G {
            @TaskLocal static var z:




        }
        """
        let p = Self.problems(["Blank.swift": blank])
        #expect(p.count == 1 && p[0].hasPrefix("Blank.swift:2: @TaskLocal z: type not closed within 4 lines"), "\(p)")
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
        let seen = Self.taskLocals(in: ok)
        #expect(seen.map(\.name) == ["current", "other"], "\(seen)")
        #expect(seen.map(\.type) == ["Check?", "Check?"], "\(seen)")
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
