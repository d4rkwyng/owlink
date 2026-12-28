import Foundation
import NaturalLanguage

/// Check for Private Info: personal details and secrets in a document,
/// found on this device with patterns, checksums and Apple's own detectors.
/// No AI, nothing sent anywhere. Pure.
///
/// Best effort: it finds common formats, misses some (names above all) and
/// is wrong about others, so nothing here may be worded as "safe".
public enum PrivateInfo {
    /// In order of who wins where two overlap (a secret over the email
    /// address its last part looks like).
    public enum Kind: Int, Sendable, CaseIterable {
        case secret, card, bankAccount, socialSecurity, email, phone, address, name

        /// What takes its place. Square brackets: `<email>` would be an
        /// HTML tag, invisible in a Markdown preview.
        public var placeholder: String {
            switch self {
            case .secret: return "[secret]"
            case .card: return "[card number]"
            case .bankAccount: return "[bank account]"
            case .socialSecurity: return "[social security number]"
            case .email: return "[email]"
            case .phone: return "[phone]"
            case .address: return "[address]"
            case .name: return "[name]"
            }
        }

        /// The finding's id in the list.
        public var id: String { "private.\(self)" }
    }

    public struct Item: Sendable, Equatable {
        public var kind: Kind
        public var range: NSRange
        /// What the list says. A secret, card, account or Social Security number is never written out in it.
        public var message: String
    }

    public struct Report: Sendable, Equatable {
        /// In document order; none overlaps another.
        public var findings: [OwlChecks.Finding]
        /// The last line looked at.
        public var lastLine: Int
        /// The whole text was looked at.
        public var whole: Bool
        /// Names were wanted, but the system's name finder finds none on this device: its language data isn't there.
        public var namesMissing = false

        /// Above the list. Never "nothing private here": only that nothing was found.
        public var summary: String {
            let found: String
            switch findings.count {
            case 0: found = String(localized: "Cedric found nothing. He can miss things, names above all.")
            case 1: found = String(localized: "Cedric found 1 thing. He can miss others.")
            default: found = String(localized: "Cedric found \(findings.count) things. He can miss others.")
            }
            var out = found
            if namesMissing { out += " " + String(localized: "He couldn’t look for names on this device.") }
            if !whole { out += " " + String(localized: "Only lines 1–\(lastLine) were checked: the file is too long.") }
            return out
        }
    }

    /// At most this much of a document is looked at (UTF-16 units).
    public static let maxLength = 2_000_000
    /// Apple's detectors get the text in pieces of about this size, so a
    /// check that is no longer wanted stops soon.
    static let pieceLength = 16 * 1024
    /// Each piece starts this far back in the one before, for what lies across the cut.
    static let pieceOverlap = 256

    /// Names are looked for only in text people write: in code most of what looks like a name isn't one.
    public static func looksForNames(in language: Language) -> Bool {
        switch language {
        case .plain, .markdown, .html, .csv, .calendar, .contact, .email: return true
        default: return false
        }
    }

    /// The findings of `text`, or nil when `cancelled` said so on the way.
    public static func check(_ text: String, language: Language, limit: Int = maxLength,
                             namesWork: () -> Bool = { findsNames }, cancelled: () -> Bool = { false }) -> Report? {
        let all = text as NSString
        var ns = all
        if all.length > limit {
            // Up to the last whole line, or a whole character of one very long line.
            let newline = all.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: limit))
            let end = newline.location != NSNotFound ? NSMaxRange(newline) : all.rangeOfComposedCharacterSequence(at: limit).location
            ns = all.substring(to: end) as NSString
        }
        let wanted = looksForNames(in: language), names = wanted && namesWork()
        guard let items = find(in: ns as String, names: names, cancelled: cancelled) else { return nil }
        var line = 1, at = 0
        func advance(to end: Int) {
            while at < end {
                let r = ns.range(of: "\n", options: .literal, range: NSRange(location: at, length: end - at))
                guard r.location != NSNotFound else { at = end; return }
                line += 1
                at = NSMaxRange(r)
            }
        }
        let findings = items.map { item in
            advance(to: item.range.location)
            return OwlChecks.Finding(line: line, rule: item.kind.id, message: item.message, range: item.range,
                                     expected: ns.substring(with: item.range), replacement: item.kind.placeholder, id: item.kind.id)
        }
        advance(to: max(at, ns.length - 1))
        return Report(findings: findings, lastLine: line, whole: ns.length == all.length, namesMissing: wanted && !names)
    }

    /// Whether the system's name finder works here. It says it can where its data is missing and then finds nothing, so
    /// it is asked about a sentence with a name in it.
    public static var findsNames: Bool {
        let sentence = "My friend John Smith met Mary Johnson in London yesterday.", tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        var found = false
        tagger.enumerateTags(in: sentence.startIndex..<sentence.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitPunctuation, .omitWhitespace]) { tag, _ in
            found = tag == .personalName
            return !found
        }
        return found
    }

    /// Everything found in `text`, in order. nil: cancelled.
    static func find(in text: String, names: Bool, cancelled: () -> Bool = { false }) -> [Item]? {
        let ns = text as NSString
        var found: [Item] = []
        func add(_ kind: Kind, _ range: NSRange, _ message: String) { found.append(Item(kind: kind, range: range, message: message)) }

        for m in SecretMask.masked(in: text) where !hidden.contains(ns.substring(with: m.range)) { add(.secret, m.range, String(localized: "Looks like \(m.kind)")) }
        if cancelled() { return nil }
        for r in cards(in: ns) { add(.card, r, String(localized: "Card number ending in \(lastFour(ns, r))")) }
        for r in bankAccounts(in: ns) { add(.bankAccount, r, String(localized: "Bank account (IBAN) ending in \(lastFour(ns, r))")) }
        for r in socialSecurityNumbers(in: ns) { add(.socialSecurity, r, String(localized: "Social Security number ending in \(lastFour(ns, r))")) }
        for r in emails(in: ns) { add(.email, r, String(localized: "Email: \(shown(ns, r))")) }
        for r in ranges(phoneRegex, in: ns) where isPhone(ns, r) { add(.phone, r, String(localized: "Phone number: \(shown(ns, r))")) }
        if cancelled() { return nil }

        let types: NSTextCheckingResult.CheckingType = [.phoneNumber, .address]
        let detector = try? NSDataDetector(types: types.rawValue)
        let tagger = names ? NLTagger(tagSchemes: [.nameType]) : nil
        for piece in pieces(of: ns) {
            if cancelled() { return nil }
            let part = ns.substring(with: piece)
            detector?.enumerateMatches(in: part, range: NSRange(location: 0, length: piece.length)) { m, _, _ in
                guard let m else { return }
                let r = NSRange(location: piece.location + m.range.location, length: m.range.length)
                if m.resultType == .phoneNumber {
                    if isPhone(ns, r) { add(.phone, r, String(localized: "Phone number: \(shown(ns, r))")) }
                } else if ns.substring(with: r).contains(where: \.isNumber) {
                    add(.address, r, String(localized: "Address: \(shown(ns, r))"))
                }
            }
            guard let tagger else { continue }
            tagger.string = part
            tagger.enumerateTags(in: part.startIndex..<part.endIndex, unit: .word, scheme: .nameType,
                                 options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
                guard tag == .personalName, isName(part[range]) else { return true }
                let local = NSRange(range, in: part)
                let r = NSRange(location: piece.location + local.location, length: local.length)
                add(.name, r, String(localized: "Possible name: \(shown(ns, r))"))
                return true
            }
        }
        if cancelled() { return nil }

        // Of two that overlap the more certain kind stays, and of one kind the longer.
        found.sort {
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            if $0.range.length != $1.range.length { return $0.range.length > $1.range.length }
            return $0.range.location < $1.range.location
        }
        var covered = IndexSet(), out: [Item] = []
        for item in found where item.range.length > 0 {
            let r = item.range.location..<NSMaxRange(item.range)
            guard !covered.intersects(integersIn: r) else { continue }
            covered.insert(integersIn: r)
            out.append(item)
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// What a secret hidden before looks like (here, and by the hint's Fix it).
    private static let hidden: Set<String> = [Kind.secret.placeholder, "<REDACTED>", "<password>"]

    // MARK: Pieces

    static func pieces(of ns: NSString) -> [NSRange] {
        var out: [NSRange] = [], start = 0
        while start < ns.length {
            var end = min(start + pieceLength, ns.length)
            if end < ns.length {
                // After a line break if there is one in the second half, else between two characters.
                let half = NSRange(location: start + pieceLength / 2, length: pieceLength / 2)
                let newline = ns.range(of: "\n", options: .backwards, range: half)
                end = newline.location != NSNotFound ? NSMaxRange(newline) : ns.rangeOfComposedCharacterSequence(at: end).location
                if end <= start + pieceOverlap { end = min(start + pieceLength, ns.length) }
            }
            out.append(NSRange(location: start, length: end - start))
            guard end < ns.length else { break }
            // Back to a space, so no piece starts inside a word or a number.
            let back = NSRange(location: end - pieceOverlap, length: pieceOverlap)
            let space = ns.rangeOfCharacter(from: .whitespacesAndNewlines, range: back)
            start = space.location != NSNotFound ? NSMaxRange(space) : end
        }
        return out
    }

    // MARK: Patterns

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static func ranges(_ regex: NSRegularExpression, in ns: NSString, group: Int = 0) -> [NSRange] {
        regex.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).map { $0.range(at: group) }
            .filter { $0.location != NSNotFound }
    }

    private static let emailRegex = regex("(?<![A-Za-z0-9._%+-])[A-Za-z0-9_%+-][A-Za-z0-9._%+-]{0,63}@(?:[A-Za-z0-9-]{1,63}\\.){1,8}[A-Za-z]{2,24}(?![A-Za-z0-9-])")
    /// `icon@2x.png` is a picture, not an address.
    private static let fileEndings: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "pdf", "heic", "js", "css", "json"]

    static func emails(in ns: NSString) -> [NSRange] {
        ranges(emailRegex, in: ns).filter { r in
            let s = ns.substring(with: r).lowercased()
            if let dot = s.lastIndex(of: "."), fileEndings.contains(String(s[s.index(after: dot)...])) { return false }
            // The user of a Git address (git@github.com:owner/repo) is nobody.
            return !s.hasPrefix("git@")
        }
    }

    /// 13 to 19 digits together, or in the groups printed on a card.
    private static let cardRegex = regex("(?<![A-Za-z0-9.+-])(?:[0-9]{4}([ -])[0-9]{4}\\1[0-9]{4}\\1[0-9]{4}|[0-9]{4}([ -])[0-9]{6}\\2[0-9]{4,5}|[0-9]{13,19})(?![A-Za-z0-9])")

    static func cards(in ns: NSString) -> [NSRange] {
        ranges(cardRegex, in: ns).filter { isCard(digits(ns, $0)) }
    }

    /// A number a card company gives out, with a right check digit (Luhn).
    static func isCard(_ d: [Int]) -> Bool {
        guard d.count >= 13, Set(d).count > 1 else { return false }
        let two = d[0] * 10 + d[1], four = two * 100 + d[2] * 10 + d[3]
        let issued: Bool
        switch d.count {
        case 13, 19: issued = d[0] == 4
        case 14: issued = two == 36 || two == 38 || (300...305).contains(four / 10)
        case 15: issued = two == 34 || two == 37
        case 16: issued = d[0] == 4 || (51...55).contains(two) || (2221...2720).contains(four)
            || four == 6011 || two == 65 || (644...649).contains(four / 10) || (3528...3589).contains(four)
        default: issued = false
        }
        guard issued else { return false }
        var sum = 0
        for (i, n) in d.reversed().enumerated() { sum += i % 2 == 0 ? n : (n * 2 > 9 ? n * 2 - 9 : n * 2) }
        return sum % 10 == 0
    }

    private static let ibanRegex = regex("(?<![A-Za-z0-9])[A-Z]{2}[0-9]{2}(?: ?[A-Z0-9]){11,30}(?![a-z0-9])")
    private static let ibanLengths: [String: Int] = [
        "AD": 24, "AE": 23, "AT": 20, "BE": 16, "BG": 22, "CH": 21, "CY": 28, "CZ": 24, "DE": 22, "DK": 18, "EE": 20, "ES": 24,
        "FI": 18, "FR": 27, "GB": 22, "GR": 27, "HR": 21, "HU": 28, "IE": 22, "IL": 23, "IS": 26, "IT": 27, "LI": 21, "LT": 20,
        "LU": 20, "LV": 21, "MC": 27, "MT": 31, "NL": 18, "NO": 15, "PL": 28, "PT": 25, "RO": 24, "SA": 24, "SE": 24, "SI": 19,
        "SK": 24, "SM": 27, "TR": 26, "UA": 29,
    ]

    /// An IBAN of its country's length with a right checksum (mod 97). Capitals written after one aren't part of it.
    static func bankAccounts(in ns: NSString) -> [NSRange] {
        ranges(ibanRegex, in: ns).compactMap { r in
            let units = Array(ns.substring(with: r).utf16)
            guard let length = ibanLengths[ns.substring(with: NSRange(location: r.location, length: 2))] else { return nil }
            var code: [Int] = [], end = 0
            for (i, u) in units.enumerated() where u != 32 {
                code.append(u >= 65 ? Int(u) - 55 : Int(u) - 48)
                if code.count == length { end = i + 1; break }
            }
            guard code.count == length, end == units.count || units[end] == 32 else { return nil }
            var rest = 0
            for v in code[4...] + code[..<4] { rest = (v > 9 ? rest * 100 + v : rest * 10 + v) % 97 }
            return rest == 1 ? NSRange(location: r.location, length: end) : nil
        }
    }

    private static let dashedSSN = regex("(?<![A-Za-z0-9-])(?!000|666|9)[0-9]{3}-(?!00)[0-9]{2}-(?!0000)[0-9]{4}(?![A-Za-z0-9-])")
    /// Without dashes only where the text says what it is.
    private static let namedSSN = regex("(?i)\\b(?:ssn|social security)(?: (?:number|no\\.?|#))?[\"']?[ \\t]*[:#=,]?[ \\t]*[\"']?((?!000|666|9)[0-9]{3}[ -]?(?!00)[0-9]{2}[ -]?(?!0000)[0-9]{4})(?![A-Za-z0-9])")

    static func socialSecurityNumbers(in ns: NSString) -> [NSRange] {
        ranges(dashedSSN, in: ns) + ranges(namedSSN, in: ns, group: 1)
    }

    /// North American numbers with their separators, and any written with a +. Apple's detector knows more ways to write
    /// one, but misses these in a table with a date in the next column.
    private static let phoneRegex = regex("(?:\\+?1[ .-]?)?(?:\\([2-9][0-9]{2}\\) ?|(?<![A-Za-z0-9_])[2-9][0-9]{2}[ .-])[2-9][0-9]{2}[ .-][0-9]{4}(?![0-9])|\\+[1-9][0-9]{0,2}(?:[ .-]?\\(?[0-9]{1,4}\\)?){2,6}(?![0-9])")

    /// Apple's detector also takes short numbers and parts of codes ("Build 555-0132").
    static func isPhone(_ ns: NSString, _ r: NSRange) -> Bool {
        let s = ns.substring(with: r)
        let count = s.filter(\.isNumber).count
        guard (s.hasPrefix("+") ? 8...15 : 10...15).contains(count) else { return false }
        if s.range(of: "^[0-9]{4}[-/.][0-9]{1,2}[-/.][0-9]{1,2}", options: .regularExpression) != nil { return false }
        // Letters that would make it part of a code; Chinese or Japanese before it doesn't.
        let letters = CharacterSet(charactersIn: "a"..."z").union(CharacterSet(charactersIn: "A"..."Z")).union(.decimalDigits)
        let joins = letters.union(CharacterSet(charactersIn: "_-/."))
        if r.location > 0, let u = Unicode.Scalar(ns.character(at: r.location - 1)), joins.contains(u) { return false }
        let end = NSMaxRange(r)
        if end < ns.length, let u = Unicode.Scalar(ns.character(at: end)), letters.contains(u) || u == "-" || u == "_" { return false }
        return true
    }

    /// "DOB" and "IBAN GB82" are not people.
    static func isName(_ s: Substring) -> Bool {
        guard s.count > 1, let first = s.first, !first.isLowercase else { return false }
        return !s.contains(where: \.isNumber) && (s.contains(where: \.isLowercase) || !s.contains(where: \.isUppercase))
    }

    // MARK: Showing

    private static func digits(_ ns: NSString, _ r: NSRange) -> [Int] {
        ns.substring(with: r).utf16.compactMap { (48...57).contains($0) ? Int($0) - 48 : nil }
    }

    private static func lastFour(_ ns: NSString, _ r: NSRange) -> String {
        String(ns.substring(with: r).filter { $0.isNumber || $0.isLetter }.suffix(4))
    }

    /// On one line, and not longer than the list is wide.
    private static func shown(_ ns: NSString, _ r: NSRange) -> String {
        let s = ns.substring(with: r).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return s.count > 80 ? s.prefix(79) + "…" : s
    }
}
