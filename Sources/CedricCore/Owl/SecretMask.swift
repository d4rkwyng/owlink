import Foundation

/// The shapes Owlink's own secret rule (`rules.secret`) flags, in one place,
/// and a mask built on them: text that matches is replaced with a stable
/// placeholder (`[secret-1]`) before it goes to an AI server.
///
/// Pattern-based and best effort: it finds the shapes listed in `patterns`
/// (and, for the mask, `namedPatterns`) and nothing else.
public enum SecretMask {
    /// One flagged span, as the rule reports it (a private key is its BEGIN
    /// line; a password in a URL is the password alone).
    public struct Match: Sendable, Equatable {
        public let range: NSRange
        public let kind: String
    }

    public static let privateKeyKind = String(localized: "a private key")
    public static let apiKeyKind = String(localized: "an OpenAI or Anthropic API key")
    public static let urlPasswordKind = String(localized: "a password in a URL")

    /// Shapes that are almost never anything but a credential. Built in
    /// pieces so this file doesn't look like one to a scanner.
    static let patterns: [(kind: String, regex: NSRegularExpression)] = {
        let dash = String(repeating: "-", count: 5)
        let raw: [(String, String)] = [
            (privateKeyKind, dash + "BEGIN ([A-Z]+ )?PRIVATE" + " KEY" + dash),
            (String(localized: "an AWS access key"), "\\b(AK" + "IA|AS" + "IA)[0-9A-Z]{16}\\b"),
            (String(localized: "a GitHub token"), "\\bgh[pousr]" + "_[A-Za-z0-9]{36,}\\b"),
            (String(localized: "a GitHub token"), "\\bgithub" + "_pat_[A-Za-z0-9_]{60,}"),
            (String(localized: "a Slack token"), "\\bxox[baprs]" + "-[0-9]{6,}-[0-9A-Za-z-]{10,}"),
            (String(localized: "a Stripe live key"), "\\b[sr]k" + "_live_[0-9A-Za-z]{20,}"),
            // sk-ant-…, sk-proj-… (hyphens and underscores in the key), or
            // a plain sk- and letters and digits only; either way checked
            // for a random-looking mix below (not "sk-learn-model-…").
            (apiKeyKind, "\\bsk-(ant|proj|svcacct|admin)-[A-Za-z0-9_-]{32,}"),
            (apiKeyKind, "\\bsk-[A-Za-z0-9]{32,}\\b"),
            // 0.3.0, from gitleaks' default rules: a fixed prefix and length.
            (String(localized: "a Google API key"), "\\bAI" + "za[0-9A-Za-z_-]{35}(?![0-9A-Za-z_-])"),
            (String(localized: "a GitLab token"), "\\bgl" + "pat-[0-9A-Za-z_-]{20,}(?![0-9A-Za-z_-])"),
            (String(localized: "an npm token"), "\\bnp" + "m_[A-Za-z0-9]{36}\\b"),
            (String(localized: "a Slack webhook"), "https://hooks\\.sl" + "ack\\.com/(services|workflows|triggers)/[A-Za-z0-9+/_-]{30,}"),
            (urlPasswordKind, "\\b[A-Za-z][A-Za-z0-9+.-]{1,20}://([^\\s:/?#@'\"`<>]{1,64}):([^\\s/?#@'\"`<>]{1,128})@[A-Za-z0-9_.-]+"),
        ]
        return raw.compactMap { name, p in (try? NSRegularExpression(pattern: p)).map { (name, $0) } }
    }()

    /// Placeholder passwords in docs and samples: `user:password@`,
    /// `${DB_PASS}`, `<pass>`, `****`, `%s`, `changeme`; or the user name
    /// again (`postgres:postgres@`, a local default).
    static let placeholderPasswords: Set<String> = ["password", "passwd", "pass", "pw", "pwd", "secret", "changeme", "change_me", "example",
                                                    "xxx", "xxxx", "xxxxx", "xxxxxx", "test", "testing", "foo", "bar", "baz", "token", "apikey",
                                                    "api_key", "your_password", "yourpassword", "mypassword", "my_password", "<password>",
                                                    "redacted", "hidden", "dummy", "fake", "sample", "placeholder", "admin", "root", "guest",
                                                    "anonymous", "user", "username", "secretpassword", "p@ssw0rd", "s3cret", "pa55word"]

    static func isRealURLPassword(user: String, password: String) -> Bool {
        let p = password.lowercased()
        if p.count < 4 || p == user.lowercased() || placeholderPasswords.contains(p) { return false }
        if p.contains("$") || p.contains("{") || p.contains("%") || p.contains("*") || p.contains("<") || p.contains("[") || p.contains("…") { return false }
        if Set(p).count <= 2 { return false }   // xxxx, ****, 1111
        if p.hasPrefix("your") || p.hasPrefix("my") || p.hasSuffix("password") || p.hasSuffix("pass") || p.hasSuffix("secret") { return false }
        if ["user", "username", "login", "name", "u", "x"].contains(user.lowercased()) { return false }
        return true
    }

    /// A generated key mixes upper case, lower case and digits; a slug or
    /// a sentence of words doesn't.
    static func looksRandom(_ s: Substring) -> Bool {
        var upper = 0, lower = 0, digit = 0
        for u in s.unicodeScalars {
            if ("A"..."Z").contains(u) { upper += 1 } else if ("a"..."z").contains(u) { lower += 1 } else if ("0"..."9").contains(u) { digit += 1 }
        }
        return upper >= 2 && lower >= 2 && digit >= 2
    }

    // MARK: Finding

    /// Every flagged span in `text`, in order, overlapping ones dropped
    /// (the earlier wins; at one position, the earlier pattern).
    public static func matches(in text: String) -> [Match] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var found: [(Match, Int)] = []
        for (index, p) in patterns.enumerated() {
            for m in p.regex.matches(in: text, range: all) {
                if p.kind == apiKeyKind, !looksRandom(ns.substring(with: m.range).dropFirst(3)) { continue }
                if p.kind == urlPasswordKind {
                    guard isRealURLPassword(user: ns.substring(with: m.range(at: 1)), password: ns.substring(with: m.range(at: 2))) else { continue }
                    // Only the password is the secret.
                    found.append((Match(range: m.range(at: 2), kind: p.kind), index))
                } else {
                    found.append((Match(range: m.range, kind: p.kind), index))
                }
            }
        }
        found.sort { $0.0.range.location != $1.0.range.location ? $0.0.range.location < $1.0.range.location : $0.1 < $1.1 }
        var out: [Match] = []
        for (m, _) in found where out.last.map({ NSMaxRange($0.range) <= m.range.location }) ?? true { out.append(m) }
        return out
    }

    // MARK: Named secrets

    /// Shapes that are a secret because of what is written before them (`password = …`, `Bearer …`): hidden from an AI
    /// server, not reported by the rule, which only names what is almost never anything else (astra-847).
    private static let namedPatterns: [NSRegularExpression] = {
        let name = "(?:pass(?:word|wd|phrase|code)|pwd|secret|token|credential|(?:api|access|account|private|secret|signing|encryption|shared|auth|client)[_-]?key)"
        return [
            // 1: a quoted value, 2: its quote; 3: one without quotes.
            "(?i)(" + name + ")[\"'`]?\\]?[ \\t]*(?:=>|:=|=|:)[ \\t]*(?:([\"'`])((?:(?!\\2)[^\\n\\r]){4,}?)\\2|([^\\s\"'`]{4,}))",
            "(?i)\\bBearer[ \\t]+([A-Za-z0-9._~+/-]{16,}=*)",
            "(?i)\\bAuthorization[\"']?[ \\t]*:[ \\t]*[\"']?Basic[ \\t]+([A-Za-z0-9+/]{8,}=*)",
            "\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}(?:\\.[A-Za-z0-9_-]*)?",
        ].map { try! NSRegularExpression(pattern: $0) }
    }()
    public static let namedKind = String(localized: "a password or token")

    /// The spans `namedPatterns` finds: the value alone, without its quotes.
    static func namedMatches(in text: String) -> [Match] {
        let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        var out: [Match] = []
        for (i, regex) in namedPatterns.enumerated() {
            for m in regex.matches(in: text, range: all) {
                guard i == 0 else {
                    let r = m.numberOfRanges > 1 ? m.range(at: 1) : m.range
                    if i != 1 || ns.substring(with: r).contains(where: \.isNumber) { out.append(Match(range: r, kind: namedKind)) }
                    continue
                }
                let quoted = m.range(at: 3).location != NSNotFound
                var r = quoted ? m.range(at: 3) : m.range(at: 4)
                // `KEY=value`, as in an .env file: everything up to the space is the value.
                let name = ns.substring(with: m.range(at: 1))
                let literal = name == name.uppercased() && r.location > 0 && ns.character(at: r.location - 1) == 61
                if !quoted, !literal {
                    while r.length > 0, let u = Unicode.Scalar(ns.character(at: NSMaxRange(r) - 1)), ",;.)}]".unicodeScalars.contains(u) { r.length -= 1 }
                }
                if isRealNamedValue(ns.substring(with: r), quoted: quoted, literal: literal) { out.append(Match(range: r, kind: namedKind)) }
            }
        }
        return out
    }

    /// Not a placeholder (`<password>`, `${TOKEN}`, `changeme`), nor, without quotes, code: a type, a variable, a call.
    static func isRealNamedValue(_ value: String, quoted: Bool, literal: Bool) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces), low = v.lowercased()
        if v.count < 4 || placeholderPasswords.contains(low) || Set(low).count <= 2 { return false }
        if low.hasPrefix("your") || low.hasPrefix("[secret-") || low.hasPrefix("env.") || low.hasPrefix("process.env") { return false }
        if v.hasPrefix("<") && v.hasSuffix(">") || v.hasPrefix("${") || v.hasPrefix("$(") || v.hasPrefix("{{") || v.hasPrefix("%(") { return false }
        if v.range(of: "^(\\$[A-Za-z_][A-Za-z0-9_]*|%[A-Za-z_]+%?|\\.{0,2}~?/[^=+]*)$", options: .regularExpression) != nil { return false }
        let signs = Set<Character>("!@#%^&*?~+")
        let mixed: Bool = v.contains(where: { (c: Character) -> Bool in c.isNumber || signs.contains(c) })
        // Words for people ("Enter your password") are no secret; a phrase of words with a digit or sign may be.
        if quoted { return !v.contains(" ") || mixed }
        if literal { return true }
        if v.range(of: "^(String|Data|URL|Any|Int|Bool|[A-Z][A-Za-z]*(Token|Key|Password|Secret|Credential))[?!]$", options: .regularExpression) != nil { return false }
        let brackets = Set<Character>("([{<")
        return mixed && !v.contains(where: { brackets.contains($0) })
    }

    /// Everything `mask` hides, as ranges of the original text, in order: what overlaps is hidden together.
    static func masked(in text: String) -> [Match] {
        let ns = text as NSString
        var found: [Match] = matches(in: text).map { Match(range: maskRange($0, in: ns), kind: $0.kind) }
        found += namedMatches(in: text)
        var out: [Match] = []
        for m in found.sorted(by: { $0.range.location < $1.range.location }) {
            if let last = out.last, NSMaxRange(last.range) > m.range.location {
                out[out.count - 1] = Match(range: NSUnionRange(last.range, m.range), kind: last.kind)
            } else { out.append(m) }
        }
        return out
    }

    public static func firstMatch(in text: String) -> Match? { matches(in: text).first }

    public static func containsSecret(_ text: String) -> Bool { firstMatch(in: text) != nil }

    /// What is masked for `m`: a private key goes from its BEGIN line to
    /// its END line (past every line that can be the key's body when the END
    /// isn't in it: the body must not go out either); anything else is `m.range`.
    static func maskRange(_ m: Match, in ns: NSString) -> NSRange {
        guard m.kind == privateKeyKind else { return m.range }
        let from = NSMaxRange(m.range)
        let rest = NSRange(location: from, length: ns.length - from)
        let end = ns.range(of: "-----END ", options: [], range: rest)
        guard end.location != NSNotFound else {
            return NSRange(location: m.range.location, length: openKeyEnd(ns, from: from) - m.range.location)
        }
        let close = ns.range(of: "-----", options: [], range: NSRange(location: NSMaxRange(end), length: ns.length - NSMaxRange(end)))
        let stop = close.location == NSNotFound ? ns.length : NSMaxRange(close)
        return NSRange(location: m.range.location, length: stop - m.range.location)
    }

    /// Where a private key without an END line stops: before the first line that can't be part of one. Masking to the
    /// end of the text took the rest of the document along, and the question asked about it (astra-848). In doubt a
    /// line is the key's: hiding too much is better than sending a part of a key.
    private static func openKeyEnd(_ ns: NSString, from: Int) -> Int {
        // The rest of the BEGIN line is always the key's: a key in a string has its lines there, after \n.
        var stop = 0, next = 0, strange = 0
        ns.getLineStart(nil, end: &next, contentsEnd: &stop, for: NSRange(location: from, length: 0))
        while next < ns.length {
            let start = next
            var contents = 0
            ns.getLineStart(nil, end: &next, contentsEnd: &contents, for: NSRange(location: start, length: 0))
            let line = ns.substring(with: NSRange(location: start, length: contents - start))
            if line.contains("-----BEGIN ") { return stop }
            switch keyLine(line) {
            case .empty: continue   // the key's only when more of it follows
            case .body where strange == 0, .longRun: stop = contents; strange = 0
            default:
                // Up to three lines of something else in the middle of a key don't end it.
                strange += 1
                if strange > 3 { return stop }
            }
        }
        return strange == 0 ? ns.length : stop
    }

    private enum KeyLine { case empty, body, longRun, other }

    /// What `line` can be in a key, without what may be in front of it: spaces, quote marks, comment signs, list and
    /// diff signs, line numbers, in any order, and HTML tags.
    private static func keyLine(_ line: String) -> KeyLine {
        func has(_ pattern: String, _ s: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
        let bare = line.replacingOccurrences(of: "<[^<>]*>|&[A-Za-z0-9#]+;", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "^([^A-Za-z0-9]|[0-9]+[\\s\\p{Z}]*[|:.)][\\s\\p{Z}]*|[0-9]{1,6}[\\s\\p{Z}]+)+", with: "",
                                  options: .regularExpression)
        if has("[A-Za-z0-9+/=]{30,}", bare) { return .longRun }
        if !has("[A-Za-z0-9]", bare) { return .empty }
        // Part of a line, one of an encrypted key's header lines, a short last line (one unbroken word), or base64
        // broken up by spaces.
        let body = has("[A-Za-z0-9+/=]{16,}|Proc-Type:|DEK-Info:", bare)
            || has("^[A-Za-z0-9+/=]+(\\\\[nr]|[^A-Za-z0-9.?!])*$", bare)
            || has("^(?=.*([0-9+/=]|[a-z][A-Z]))[A-Za-z0-9+/=\\s\\p{Z}]+$", bare)
        return body ? .body : .other
    }

    // MARK: One-shot mask

    /// One masked span: where it was in the input and where its placeholder is in the output.
    public struct Span: Sendable, Equatable {
        public let original: NSRange
        public let masked: NSRange
        public let placeholder: String
        public let kind: String
    }

    public struct Masked: Sendable, Equatable {
        public let text: String
        public let spans: [Span]

        /// The range in the original text of a range of the masked text,
        /// or nil when it overlaps a placeholder (a masked span is never
        /// part of a range that maps back).
        public func originalRange(ofMasked r: NSRange) -> NSRange? {
            var delta = 0
            for s in spans {
                if NSIntersectionRange(s.masked, r).length > 0 || (r.length == 0 && NSLocationInRange(r.location, s.masked) && r.location != s.masked.location) { return nil }
                if NSMaxRange(s.masked) <= r.location { delta = NSMaxRange(s.original) - NSMaxRange(s.masked) } else { break }
            }
            return NSRange(location: r.location + delta, length: r.length)
        }
    }

    /// `text` with every flagged span replaced by `[secret-N]` (N counts
    /// distinct secrets from 1; the same secret twice is the same
    /// placeholder), and where each one was.
    public static func mask(_ text: String) -> Masked {
        let session = Session()
        return session.maskWithSpans(text)
    }

    // MARK: Stable placeholders

    static func placeholder(_ n: Int) -> String { "[secret-\(n)]" }

    static let placeholderRegex = try! NSRegularExpression(pattern: "\\[secret-([0-9]{1,4})\\]")

    /// Whether `text` holds a placeholder.
    public static func containsPlaceholder(_ text: String) -> Bool {
        text.contains("[secret-") && placeholderRegex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// The masking of one request (or one answer): every secret gets one
    /// number for as long as the session lives, so a model can still say
    /// "[secret-2]" and the same one is meant each time. Thread-safe.
    public final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var byText: [String: Int] = [:]
        private var byNumber: [Int: String] = [:]

        public init() {}

        /// Distinct secrets masked so far.
        public var count: Int { lock.withLock { byNumber.count } }
        public var didMask: Bool { count > 0 }

        private func number(for secret: String) -> Int {
            if let n = byText[secret] { return n }
            let n = byNumber.count + 1
            byText[secret] = n
            byNumber[n] = secret
            return n
        }

        /// `text`, masked.
        public func mask(_ text: String) -> String { maskWithSpans(text).text }

        public func maskWithSpans(_ text: String) -> Masked {
            let ms = SecretMask.masked(in: text)
            guard !ms.isEmpty else { return Masked(text: text, spans: []) }
            let ns = text as NSString
            var out = ""
            var spans: [Span] = []
            var at = 0
            var outLength = 0
            lock.lock(); defer { lock.unlock() }
            for m in ms {
                let r = m.range
                let before = ns.substring(with: NSRange(location: at, length: r.location - at))
                out += before
                outLength += (before as NSString).length
                let p = SecretMask.placeholder(number(for: ns.substring(with: r)))
                spans.append(Span(original: r, masked: NSRange(location: outLength, length: (p as NSString).length), placeholder: p, kind: m.kind))
                out += p
                outLength += (p as NSString).length
                at = NSMaxRange(r)
            }
            out += ns.substring(from: at)
            return Masked(text: out, spans: spans)
        }

        /// `text` with the placeholders this session handed out replaced
        /// by the secrets they stand for; one it didn't hand out stays.
        public func restore(_ text: String) -> String {
            guard text.contains("[secret-") else { return text }
            let ns = text as NSString
            let found = SecretMask.placeholderRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !found.isEmpty else { return text }
            return lock.withLock {
                var out = ""
                var at = 0
                for m in found {
                    out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
                    let n = Int(ns.substring(with: m.range(at: 1))) ?? 0
                    out += byNumber[n] ?? ns.substring(with: m.range)
                    at = NSMaxRange(m.range)
                }
                return out + ns.substring(from: at)
            }
        }

        /// Masks every string in a JSON-shaped value (a request body's
        /// messages), except the value of a `role` key.
        public func maskJSON(_ value: Any) -> Any {
            switch value {
            case let s as String: return mask(s)
            case let a as [Any]: return a.map { maskJSON($0) }
            case let d as [String: Any]:
                return d.reduce(into: [String: Any]()) { $0[$1.key] = $1.key == "role" ? $1.value : maskJSON($1.value) }
            default: return value
            }
        }

        /// The same for a tool call's arguments, going the other way.
        public func restoreJSON(_ value: OwlJSON) -> OwlJSON {
            switch value {
            case .string(let s): return .string(restore(s))
            case .array(let a): return .array(a.map { restoreJSON($0) })
            case .object(let o): return .object(o.mapValues { restoreJSON($0) })
            default: return value
            }
        }
    }

    // MARK: Streamed text

    /// Masks text that arrives in pieces (an answer on screen): a piece
    /// that might be the start of a secret (the last word, or a private
    /// key's BEGIN line not yet closed) is held until the rest arrives.
    public final class StreamFilter: @unchecked Sendable {
        private let lock = NSLock()
        private let session: Session
        private var pending = ""

        public init(session: Session) { self.session = session }

        /// What can be shown now.
        public func feed(_ piece: String) -> String {
            lock.withLock {
                pending += piece
                let ns = pending as NSString
                var cut = 0
                for i in stride(from: ns.length - 1, through: 0, by: -1) {
                    if let u = Unicode.Scalar(ns.character(at: i)), CharacterSet.whitespacesAndNewlines.contains(u) { cut = i + 1; break }
                }
                // An open key block holds everything from its BEGIN line.
                if let open = Self.openKeyStart(ns) { cut = min(cut, open) }
                guard cut > 0 else { return "" }
                let out = session.mask(ns.substring(to: cut))
                pending = ns.substring(from: cut)
                return out
            }
        }

        /// The held rest, masked.
        public func finish() -> String {
            lock.withLock {
                let out = session.mask(pending)
                pending = ""
                return out
            }
        }

        static func openKeyStart(_ ns: NSString) -> Int? {
            let begin = ns.range(of: "-----BEGIN ", options: .backwards)
            guard begin.location != NSNotFound else { return nil }
            let tail = NSRange(location: begin.location, length: ns.length - begin.location)
            let end = ns.range(of: "-----END ", options: [], range: tail)
            if end.location == NSNotFound { return begin.location }
            let close = ns.range(of: "-----", options: [], range: NSRange(location: NSMaxRange(end), length: ns.length - NSMaxRange(end)))
            return close.location == NSNotFound ? begin.location : nil
        }
    }
}
