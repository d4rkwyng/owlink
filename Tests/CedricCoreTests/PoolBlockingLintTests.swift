import Foundation
import Testing

/// A test that blocks a thread of Swift's cooperative pool (a semaphore wait, `Thread.sleep`,
/// `usleep`, `Process.waitUntilExit`, or the `Waits` helpers that wrap them) takes that thread from every other test.
/// The pool has one thread per core, three on a CI runner, so a few such tests started together
/// stall the whole run: CI run 49203532714 (test-swift61) started 3343 tests in four seconds and
/// then none for 55 s (r1213-10). `.offPool` (OffPool.swift) runs a test on GCD threads instead,
/// which the system adds to while one is blocked; `.serialized` at least stops them piling up.
///
/// This lint reads Tests/CedricCoreTests and reports every blocking call that sits in a test (or a
/// helper of a test suite) which is neither covered by `.offPool` / `.serialized` on its suite
/// (or the test itself) nor inside a thread of its own (`Thread.detachNewThread`, `Thread { }`,
/// `DispatchQueue.global().async`, `onLargeStack`).
///
/// Known limits (the lint is a token scan, not a compiler):
/// - Not read: a `///` comment line between an attribute and its `func` (masked to blank, it ends the
///   header), code inside a string interpolation, an immediately invoked closure, two types of one name
///   (coverage is by name), and `wait(timeout: .now(),)` or `DispatchTime.now()` spellings of a zero wait.
/// - A call inside any other closure is not reported: the closure may run on a thread of its own
///   (`BoundedRead(work: { gate.wait() })` does), and telling the two apart takes types. A closure
///   the test runs inline can hide a bad call.
/// - Calls inside helper types that are not suites (like `Waits`) are not attributed; their callers
///   are, through the `Waits.signal` / `Waits.poll` patterns.
/// - A suite extension is covered when a type of that name is covered somewhere in the same scan.
/// - `Task.sleep`, a `Process` read that blocks without `waitUntilExit`, CPU-bound work (the ratio and
///   scale tests) and the CedricAITests target are not scanned.
/// - A `@MainActor` test or suite is not reported: it blocks the main thread, not a pool thread.
/// - A zero-timeout poll `wait(timeout: .now())` does not block and is skipped.
/// Static: reads the sources, builds nothing.
@Suite(.offPool) struct PoolBlockingLintTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    // MARK: masking

    /// `text` with every comment and string literal blanked out (newlines kept), so a call named in a
    /// comment or in a code sample inside a string is never read as code.
    static func mask(_ text: String) -> [UInt8] {
        let b = Array(text.utf8), n = b.count
        var m = b
        func blank(_ from: Int, _ to: Int) { var k = from; while k < min(to, n) { if b[k] != 10 { m[k] = 32 }; k += 1 } }
        let slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), quote = UInt8(ascii: "\""), hash = UInt8(ascii: "#"), back = UInt8(ascii: "\\")
        var i = 0
        while i < n {
            let c = b[i]
            if c == slash, i + 1 < n, b[i + 1] == slash {
                var j = i; while j < n, b[j] != 10 { j += 1 }
                blank(i, j); i = j
            } else if c == slash, i + 1 < n, b[i + 1] == star {
                var j = i + 2, depth = 1
                while j < n, depth > 0 {
                    if b[j] == slash, j + 1 < n, b[j + 1] == star { depth += 1; j += 2 }
                    else if b[j] == star, j + 1 < n, b[j + 1] == slash { depth -= 1; j += 2 }
                    else { j += 1 }
                }
                blank(i, j); i = j
            } else if c == quote || (c == hash && { var k = i; while k < n, b[k] == hash { k += 1 }; return k < n && b[k] == quote }()) {
                var h = 0, j = i
                while j < n, b[j] == hash { h += 1; j += 1 }                       // raw string: #"..."#
                let multi = j + 2 < n && b[j + 1] == quote && b[j + 2] == quote
                j += multi ? 3 : 1
                func closes(at k: Int) -> Bool {
                    let need = multi ? 3 : 1
                    guard k + need + h <= n else { return false }
                    for t in 0..<need where b[k + t] != quote { return false }
                    for t in 0..<h where b[k + need + t] != hash { return false }
                    return true
                }
                while j < n {
                    if b[j] == back, j + h < n, (0..<h).allSatisfy({ b[j + 1 + $0] == hash }) {
                        let after = j + 1 + h
                        if after < n, b[after] == UInt8(ascii: "(") {              // interpolation: skip its parentheses
                            var depth = 0, k = after
                            while k < n {
                                if b[k] == UInt8(ascii: "(") { depth += 1 }
                                else if b[k] == UInt8(ascii: ")") { depth -= 1; if depth == 0 { k += 1; break } }
                                else if b[k] == quote { k += 1; while k < n, b[k] != quote { if b[k] == back { k += 1 }; k += 1 } }
                                k += 1
                            }
                            j = k
                        } else { j = after + 1 }
                    } else if closes(at: j) { j += (multi ? 3 : 1) + h; break }
                    else { j += 1 }
                }
                blank(i, j); i = j
            } else { i += 1 }
        }
        return m
    }

    // MARK: frames

    struct Frame {
        enum Kind { case type, function, thread, closure, transparent }
        var kind: Kind
        var header: String
        var parent: Int?
        var name = ""
        var isTest = false
        var hasTest = false
    }

    struct Hit { var offset: Int; var call: String; var frame: Int? }

    static let typeRE = try! NSRegularExpression(pattern: #"(?:^|[\s\)])(?:struct|class|enum|actor|extension)\s+(\w+)"#)
    static let funcRE = try! NSRegularExpression(pattern: #"\b(?:func\s+(\w+)|init|deinit|subscript)\b"#)
    static let threadRE = try! NSRegularExpression(pattern: #"detachNewThread|\bThread\s*$|\bThread\s*\(\s*block|DispatchQueue\.global|\.async\b|\.asyncAfter\b|onLargeStack"#)
    static let controlRE = try! NSRegularExpression(pattern: #"^(?:if|else|for|while|guard|do|switch|defer|repeat|catch|case|default)\b|#expect|#require|withKnownIssue|\.sync\b"#)
    static let callRE = try! NSRegularExpression(pattern: #"\.wait\s*\((?!\s*timeout:\s*\.now\(\)\s*\))|\bThread\.sleep\s*\(|(?<![\.\w])u?sleep\s*\(|\bWaits\.(?:signal|poll)\s*\(|\.waitUntilExit\s*\("#)

    static func first(_ re: NSRegularExpression, in s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    /// An attribute line (`@Test(.offPool)`) that is not itself a one-line declaration.
    static func isAttributeLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("@"), let last = t.last else { return false }
        return !"{};".contains(last)
    }

    static func covered(_ header: String) -> Bool { header.contains(".offPool") || header.contains(".serialized") }

    struct Parsed { var frames: [Frame]; var hits: [Hit]; var masked: [UInt8] }

    static func parse(_ text: String) -> Parsed {
        // Non-ASCII bytes survive masking only in identifiers; make them ASCII so that UTF-16 offsets from
        // NSRegularExpression are byte offsets and the scan stays linear.
        let m = mask(text).map { $0 < 128 ? $0 : UInt8(ascii: "x") }, n = m.count
        let s = String(decoding: m, as: UTF8.self)
        var frames: [Frame] = [], stack: [Int] = [], hits: [Hit] = []
        // blocking calls, by byte offset
        let ns = s as NSString
        var callAt: [(Int, String)] = []
        for r in callRE.matches(in: s, range: NSRange(location: 0, length: ns.length)) { callAt.append((r.range.location, ns.substring(with: r.range).trimmingCharacters(in: .whitespaces))) }
        let callBytes = callAt
        var ci = 0
        var lineStarts = [0]
        for (k, byte) in m.enumerated() where byte == 10 { lineStarts.append(k + 1) }
        func lineIndex(_ off: Int) -> Int { var lo = 0, hi = lineStarts.count - 1; while lo < hi { let mid = (lo + hi + 1) / 2; if lineStarts[mid] <= off { lo = mid } else { hi = mid - 1 } }; return lo }
        func indent(_ line: Int) -> Int { var k = lineStarts[line], c = 0; while k < n, m[k] == 32 { c += 1; k += 1 }; return c }
        func blank(_ line: Int) -> Bool { var k = lineStarts[line]; while k < n, m[k] != 10 { if m[k] != 32 { return false }; k += 1 }; return true }
        /// The statement a `{` at `i` opens: since the last `{`, `}` or `;` on its line, extended upward over
        /// continuation lines, an unbalanced parenthesis, and attribute lines.
        func headerText(at i: Int) -> String {
            let li = lineIndex(i)
            var cut = lineStarts[li], k = i - 1, depth = 0
            while k >= lineStarts[li] {
                let ch = m[k]
                if ch == UInt8(ascii: ")") { depth += 1 }
                else if ch == UInt8(ascii: "("), depth > 0 { depth -= 1 }
                else if depth == 0, ch == UInt8(ascii: "{") || ch == UInt8(ascii: "}") || ch == UInt8(ascii: ";") { cut = k + 1; break }   // not inside `f({ ... })`
                k -= 1
            }
            var text = String(decoding: m[cut..<i], as: UTF8.self)
            guard cut == lineStarts[li] else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
            var up = li - 1
            func balance(_ t: String) -> Int { t.reduce(0) { $0 + ($1 == ")" ? 1 : ($1 == "(" ? -1 : 0)) } }
            let own = indent(li)
            while up >= 0, !blank(up) {
                let lineText = String(decoding: m[lineStarts[up]..<(up + 1 < lineStarts.count ? lineStarts[up + 1] - 1 : n)], as: UTF8.self)
                if indent(up) > own || balance(text) > 0 || Self.isAttributeLine(lineText) || lineText.trimmingCharacters(in: .whitespaces).hasPrefix(")") {
                    text = lineText + "\n" + text; up -= 1
                } else { break }
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var i = 0
        func innermostFrame() -> Int? { stack.last }
        while i < n {
            while ci < callBytes.count, callBytes[ci].0 <= i {
                hits.append(Hit(offset: callBytes[ci].0, call: callBytes[ci].1, frame: innermostFrame())); ci += 1
            }
            let c = m[i]
            if c == UInt8(ascii: "{") {
                let header = headerText(at: i)
                var f = Frame(kind: .closure, header: header, parent: stack.last)
                if let t = first(typeRE, in: header), !header.contains("func ") {
                    f.kind = .type; f.name = (header as NSString).substring(with: t.range(at: 1))
                } else if let fn = first(funcRE, in: header) {
                    f.kind = .function
                    f.name = fn.range(at: 1).location != NSNotFound ? (header as NSString).substring(with: fn.range(at: 1)) : "init"
                    f.isTest = header.contains("@Test")
                } else if first(threadRE, in: header) != nil, !header.contains(".sync") {
                    f.kind = .thread
                } else if first(controlRE, in: header) != nil {
                    f.kind = .transparent
                }
                frames.append(f); stack.append(frames.count - 1)
                if f.isTest { var p = f.parent; while let q = p { frames[q].hasTest = true; p = frames[q].parent } }
            } else if c == UInt8(ascii: "}") {
                if !stack.isEmpty { stack.removeLast() }
            }
            i += 1
        }
        while ci < callBytes.count { hits.append(Hit(offset: callBytes[ci].0, call: callBytes[ci].1, frame: nil)); ci += 1 }
        return Parsed(frames: frames, hits: hits, masked: m)
    }

    /// Names of types a file's `@Suite` or type header covers with `.offPool` / `.serialized`.
    static func coveredTypeNames(_ parsed: [Parsed]) -> Set<String> {
        var names = Set<String>()
        for p in parsed { for f in p.frames where f.kind == .type && covered(f.header) { names.insert(f.name) } }
        return names
    }

    /// Problems in `files` (path -> text), one line each, `path:line: ...`.
    static func problems(_ files: [String: String]) -> [String] {
        let parsed = files.mapValues { parse($0) }
        let coveredNames = coveredTypeNames(Array(parsed.values))
        var out: [String] = []
        for (path, p) in parsed.sorted(by: { $0.key < $1.key }) {
            for h in p.hits {
                guard let start = h.frame else { continue }
                var chain: [Frame] = [], cur: Int? = start
                while let q = cur { chain.append(p.frames[q]); cur = p.frames[q].parent }
                // chain is innermost first
                var exempt = false, fnFrame: Frame?, typeFrames: [Frame] = []
                for f in chain {
                    switch f.kind {
                    case .thread, .closure: if fnFrame == nil { exempt = true }
                    case .function:
                        if fnFrame == nil { fnFrame = f }
                        if f.isTest && covered(f.header) { exempt = true }
                        if f.header.contains("@MainActor") { exempt = true }           // blocks the main thread, not a pool thread
                    case .type:
                        typeFrames.append(f)
                        if f.header.contains("@MainActor") { exempt = true }
                    case .transparent: break
                    }
                }
                guard !exempt, let fn = fnFrame, fn.isTest || !typeFrames.isEmpty else { continue }
                if typeFrames.contains(where: { covered($0.header) || coveredNames.contains($0.name) }) { continue }
                let suiteLike = fn.isTest || typeFrames.contains { $0.header.contains("@Suite") || $0.hasTest }
                guard suiteLike else { continue }
                let line = p.masked[0..<h.offset].reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
                let owner = (typeFrames.reversed().map(\.name) + [fn.name]).joined(separator: ".")
                out.append("\(path):\(line): \(h.call) in \(owner) blocks a cooperative-pool thread; mark the suite or test .offPool (or .serialized), or run the wait on a Thread of its own")
            }
        }
        return out
    }

    static func tests() throws -> [String: String] {
        var files: [String: String] = [:]
        let base = root.appendingPathComponent("Tests/CedricCoreTests")
        guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return files }
        for case let u as URL in e where u.pathExtension == "swift" {
            files[String(u.path.dropFirst(root.path.count + 1))] = try String(contentsOf: u, encoding: .utf8)
        }
        return files
    }

    // MARK: the real tree

    @Test func noCedricCoreTestBlocksTheCooperativePool() throws {
        let files = try Self.tests()
        #expect(files.count > 100, "found only \(files.count) Swift files under Tests/CedricCoreTests")
        // The lint must see the waits it guards, or it passes by reading nothing.
        let parsed = files.values.map { Self.parse($0) }
        let calls = parsed.reduce(0) { $0 + $1.hits.count }
        #expect(calls > 30, "blocking calls seen: \(calls)")
        let covered = Self.coveredTypeNames(parsed)
        #expect(covered.contains("EditorBugPattern8LargeFileTests") && covered.contains("SecurityReviewTests"), "covered suites seen: \(covered.count)")
        let p = Self.problems(files)
        #expect(p.isEmpty, "\(p.joined(separator: "\n"))")
    }

    // MARK: the lint itself

    @Test func aBareWaitOrSleepInAPlainSuiteIsCaught() {
        let bad = """
        import Testing
        @Suite struct Plain {
            @Test func waits() {
                let s = DispatchSemaphore(value: 0)
                _ = s.wait(timeout: .now() + 5)
            }
            @Test func sleeps() { Thread.sleep(forTimeInterval: 1); usleep(10) }
            static func helper() { Waits.poll("x") { true } }
        }
        struct Implicit {
            @Test func sleeps() { sleep(1) }
        }
        @Test func free() { Thread.sleep(forTimeInterval: 1) }
        @Test func spawns() { let p = Process(); try? p.run(); p.waitUntilExit() }
        """
        let p = Self.problems(["Bad.swift": bad])
        #expect(p.count == 7, "\(p)")
        #expect(p.contains { $0.hasPrefix("Bad.swift:14: .waitUntilExit( in spawns") })
        #expect(p.contains { $0.hasPrefix("Bad.swift:5: .wait( in Plain.waits") })
        #expect(p.contains { $0.hasPrefix("Bad.swift:7: Thread.sleep( in Plain.sleeps") })
        #expect(p.contains { $0.hasPrefix("Bad.swift:7: usleep( in Plain.sleeps") })
        #expect(p.contains { $0.hasPrefix("Bad.swift:8: Waits.poll( in Plain.helper") })
        #expect(p.contains { $0.hasPrefix("Bad.swift:11: sleep( in Implicit.sleeps") })
        #expect(p.contains { $0.hasPrefix("Bad.swift:13: Thread.sleep( in free") })
    }

    @Test func offPoolSerializedAndOwnThreadsAreClean() {
        let ok = """
        @Suite(.offPool) struct A { @Test func w() { Thread.sleep(forTimeInterval: 1) } }
        @Suite(.serialized) struct B { @Test func w() { usleep(5) } }
        @Suite(.serialized, .offPool) struct C { @Test func w() { Waits.signal(DispatchSemaphore(value: 0), "x") } }
        @Suite struct D {
            @Test(.offPool) func w() { Thread.sleep(forTimeInterval: 1) }
            @Test func detached() {
                let done = DispatchSemaphore(value: 0)
                Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.2); done.signal() }
                Thread { usleep(5) }.start()
                DispatchQueue.global().async { usleep(5) }
            }
        }
        extension A { @Test func more() { sleep(1) } }
        """
        #expect(Self.problems(["Ok.swift": ok]).isEmpty, "\(Self.problems(["Ok.swift": ok]))")
    }

    @Test func commentsStringsAndNonBlockingPollsAreIgnored() {
        let ok = #"""
        @Suite struct E {
            // Thread.sleep(forTimeInterval: 1) in a comment
            /* usleep(5) in a block comment */
            let sample = """
            @Test func inner() { Thread.sleep(forTimeInterval: 1) }
            """
            let raw = #"sleep(1) Thread.sleep(forTimeInterval: 1)"#
            @Test func polls() {
                let s = DispatchSemaphore(value: 0)
                #expect(s.wait(timeout: .now()) == .timedOut, "Thread.sleep(1) \("x")")
            }
        }
        """#
        #expect(Self.problems(["Ok.swift": ok]).isEmpty, "\(Self.problems(["Ok.swift": ok]))")
    }

    @Test func aMainActorTestBlocksTheMainThreadNotThePool() {
        let main = """
        @Suite struct G {
            @MainActor @Test func onMain() { Thread.sleep(forTimeInterval: 1) }
            @Test func notOnMain() { Thread.sleep(forTimeInterval: 1) }
        }
        @MainActor @Suite struct H { @Test func onMain() { usleep(5) } }
        """
        let p = Self.problems(["Main.swift": main])
        #expect(p.count == 1, "\(p)")
        #expect(p.first?.hasPrefix("Main.swift:3: Thread.sleep( in G.notOnMain") == true, "\(p)")
    }

    @Test func wrappedTraitsClosureArgumentsAndSyncAreRead() {
        let src = """
        @Suite struct W {
            @Test(
                .offPool
            )
            func wrapped() { Thread.sleep(forTimeInterval: 1) }
            @Test func closureInTheCondition() {
                if let x = [1].filter({ $0 > 0 }).first {
                    _ = x; Thread.sleep(forTimeInterval: 1)
                }
            }
            @Test func syncBlocksTheCaller() {
                DispatchQueue.global().sync { Thread.sleep(forTimeInterval: 5) }
            }
        }
        """
        let p = Self.problems(["Wrap.swift": src])
        #expect(p.count == 2, "\(p)")
        #expect(p.contains { $0.hasPrefix("Wrap.swift:8: Thread.sleep( in W.closureInTheCondition") }, "\(p)")
        #expect(p.contains { $0.hasPrefix("Wrap.swift:12: Thread.sleep( in W.syncBlocksTheCaller") }, "\(p)")
    }

    @Test func aWaitInsideAnotherClosureIsAKnownLimitNotAFinding() {
        let known = """
        @Suite struct F {
            @Test func gate() {
                let gate = DispatchSemaphore(value: 0)
                let read = BoundedRead<Data>(timeout: 0.15, work: { _ = gate.wait(timeout: .now() + 30); return Data() })
                read.start()
            }
        }
        """
        #expect(Self.problems(["Known.swift": known]).isEmpty)
    }

    @Test func helpersOutsideSuitesAreNotAttributed() {
        let helper = """
        enum Waits2 {
            static func poll() { Thread.sleep(forTimeInterval: 0.02) }
        }
        """
        #expect(Self.problems(["Helper.swift": helper]).isEmpty)
    }
}
