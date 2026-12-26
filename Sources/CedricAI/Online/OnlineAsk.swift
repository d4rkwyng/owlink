import Foundation
import CedricCore

/// What Cedric found in the text that is about to go to an online service.
public struct OnlineReview: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Hashable {
        public var kind: PrivateInfo.Kind
        /// The text as it stands in the document.
        public var text: String
        /// What the list says: a card, account or Social Security number is not written out.
        public var message: String
    }

    public enum Choice: Sendable, Equatable { case hide, sendAnyway, cancel }

    /// Who would get it.
    public var company: String
    /// Each thing once, in the order found.
    public var items: [Item]
    /// All of the text was looked at.
    public var whole: Bool = true

    public var title: String {
        items.isEmpty ? String(localized: "This text is too long to check for private info")
            : items.count == 1 ? String(localized: "Cedric found something private")
                         : String(localized: "Cedric found \(items.count) things that look private")
    }

    /// Something was found that can be hidden.
    public var canHide: Bool { !items.isEmpty }
    /// The button that sends the text as it is.
    public var sendTitle: String { canHide ? String(localized: "Send Anyway") : String(localized: "Send") }

    /// At most `limit` of them, then how many more.
    public func message(limit: Int = 8) -> String {
        guard !items.isEmpty else {
            return String(localized: "Cedric found nothing in the part he checked. Nothing has been sent to \(company) yet.")
        }
        var lines = items.prefix(limit).map { "• " + $0.message }
        if items.count > limit { lines.append(String(localized: "…and \(items.count - limit) more")) }
        let end = String(localized: "Nothing has been sent to \(company) yet. Hide and Send puts a placeholder such as [email-1] in place of each one. He can miss others.")
        let part = whole ? "" : "\n\n" + String(localized: "The text is too long to check all of it.")
        return lines.joined(separator: "\n") + "\n\n" + end + part
    }
}

/// One question asked in Ask Cedric, and leave to send it online. The Ask
/// view sets `current` around its request; without it `OnlineChatEngine`
/// sends nothing, so work that starts by itself can't reach a service.
///
/// Everything that goes out passes `outgoing`: private info in it is shown
/// to the person first (`review`), then hidden or sent as they chose.
public actor OnlineAsk {
    @TaskLocal public static var current: OnlineAsk?

    private let review: @Sendable (OnlineReview) async -> OnlineReview.Choice
    private let memory: OnlineMemory
    private let namesWork: @Sendable () -> Bool
    let secrets = SecretMask.Session()
    private let mask = PrivateMask()
    /// Text sent once goes out the same way again: Claude checks that what came before its own words is unchanged.
    private var sent: [String: String] = [:]
    /// Hide and Send was chosen: what else this question's lookups bring up is hidden without asking again.
    private var hidesAll = false
    /// Send Anyway was chosen for text that couldn't be checked to its end.
    private var allowsUnchecked = false
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// What Claude wrote with a tool call, by the first call's id: its thinking goes back with the results, unchanged.
    private var turns: [String: ClaudeTurn] = [:]
    /// The tools of this question's first request (Claude's thinking is tied to them too).
    private(set) var tools: [OwlToolSpec] = []

    public init(memory: OnlineMemory = .shared, namesWork: @escaping @Sendable () -> Bool = { PrivateInfo.findsNames },
                review: @escaping @Sendable (OnlineReview) async -> OnlineReview.Choice) {
        self.review = review
        self.memory = memory
        self.namesWork = namesWork
    }

    func remember(_ turn: ClaudeTurn, for id: String) { turns[id] = turn }
    func turn(for id: String) -> ClaudeTurn? { turns[id] }
    func offer(_ specs: [OwlToolSpec]) -> [OwlToolSpec] {
        if tools.isEmpty { tools = specs }
        return tools
    }

    /// `texts` as they may be sent to `destination`. Throws `OwlAskStopped` when the person says no.
    func outgoing(_ texts: [String], to destination: String, company: String) async throws -> [String] {
        // One at a time: two parts of a long document never ask at once.
        while busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer {
            busy = false
            let next = waiting
            waiting = []
            next.forEach { $0.resume() }
        }
        let new = texts.filter { sent[$0] == nil }
        var asks: [OnlineReview.Item] = [], seen = Set<String>(), whole = true
        let names = new.isEmpty ? false : namesWork()
        for text in new {
            guard let report = PrivateInfo.check(text, language: .plain, namesWork: { names },
                                                 cancelled: { Task.isCancelled }) else { throw LocalAIError.cancelled }
            whole = whole && report.whole
            for f in report.findings {
                // A password or key is always hidden (`secrets`).
                guard let kind = PrivateInfo.Kind.allCases.first(where: { $0.id == f.id }), kind != .secret,
                      let found = f.expected, !(kind == .name && Self.notPeople.contains(found.lowercased())),
                      seen.insert(found).inserted else { continue }
                switch memory.choice(for: found, at: destination) {
                case .hide?: mask.hide(found, as: kind)
                case .sendAnyway?: continue
                default:
                    if hidesAll { mask.hide(found, as: kind) } else { asks.append(.init(kind: kind, text: found, message: f.message)) }
                }
            }
        }
        if !asks.isEmpty || (!whole && !allowsUnchecked) {
            let choice = await review(OnlineReview(company: company, items: asks, whole: whole))
            try Task.checkCancellation()
            switch choice {
            case .cancel:
                throw OwlAskStopped(reason: sent.isEmpty ? String(localized: "Canceled; nothing was sent.")
                                                         : String(localized: "Canceled; nothing more was sent."))
            case .hide:
                hidesAll = true
                asks.forEach { mask.hide($0.text, as: $0.kind) }
            case .sendAnyway: break
            }
            if !whole { allowsUnchecked = true }
            asks.forEach { memory.remember(choice, for: $0.text, at: destination) }
        }
        for text in new { sent[text] = secrets.mask(mask.mask(text)) }
        return texts.map { sent[$0] ?? "" }
    }

    /// The model's words with what was hidden put back.
    nonisolated func restored(_ text: String) -> String { secrets.restore(mask.restore(text)) }
    nonisolated func restored(_ value: OwlJSON) -> OwlJSON {
        switch value {
        case .string(let s): return .string(restored(s))
        case .array(let a): return .array(a.map { restored($0) })
        case .object(let o): return .object(o.mapValues { restored($0) })
        default: return value
        }
    }

    /// Owlink's own words that look like a name.
    private static let notPeople: Set<String> = ["cedric", "owlink"]
}

/// What the person chose for something found, until Owlink quits. Never written down.
public final class OnlineMemory: @unchecked Sendable {
    public static let shared = OnlineMemory()
    private let lock = NSLock()
    private var choices: [String: OnlineReview.Choice] = [:]
    public init() {}

    func choice(for text: String, at destination: String) -> OnlineReview.Choice? {
        lock.withLock { choices[destination + "\n" + text] }
    }
    func remember(_ choice: OnlineReview.Choice, for text: String, at destination: String) {
        lock.withLock { choices[destination + "\n" + text] = choice }
    }
    public func forgetAll() { lock.withLock { choices = [:] } }
}

/// Puts `[email-1]` in place of what the person chose to hide, and back. The same text always gets the same number.
final class PrivateMask: @unchecked Sendable {
    private let lock = NSLock()
    private var placeholders: [String: String] = [:]
    private var originals: [String: String] = [:]
    private var counts: [PrivateInfo.Kind: Int] = [:]
    private var regex: NSRegularExpression?
    /// The names among `placeholders` written in letters with spaces between words.
    private var wholeWords = Set<String>()
    private static let placeholder = try! NSRegularExpression(pattern: "\\[(?:card|account|ssn|email|phone|address|name)-[0-9]{1,6}\\]")

    private static func word(_ kind: PrivateInfo.Kind) -> String {
        switch kind {
        case .secret: return "secret"
        case .card: return "card"
        case .bankAccount: return "account"
        case .socialSecurity: return "ssn"
        case .email: return "email"
        case .phone: return "phone"
        case .address: return "address"
        case .name: return "name"
        }
    }

    func hide(_ text: String, as kind: PrivateInfo.Kind) {
        lock.withLock {
            guard !text.isEmpty, placeholders[text] == nil else { return }
            counts[kind, default: 0] += 1
            let p = "[\(Self.word(kind))-\(counts[kind]!)]"
            placeholders[text] = p
            originals[p] = text
            if kind == .name, text.range(of: "[\\p{Han}\\p{Hiragana}\\p{Katakana}\\p{Hangul}\\p{Thai}]", options: .regularExpression) == nil {
                wholeWords.insert(text)
            }
            regex = nil
        }
    }

    func mask(_ text: String) -> String {
        lock.withLock {
            guard !placeholders.isEmpty else { return text }
            if regex == nil {
                // Longest first ("John Smith" before "John"). A name is a whole word ("Al" is not in "Also"); anything else
                // is hidden wherever it stands, as in Japanese, where the next word follows an address with no space.
                let all = placeholders.keys.sorted { $0.utf16.count > $1.utf16.count }.map {
                    let p = NSRegularExpression.escapedPattern(for: $0)
                    return wholeWords.contains($0) ? "(?<![\\p{L}\\p{N}])\(p)(?![\\p{L}\\p{N}])" : p
                }
                regex = try? NSRegularExpression(pattern: all.joined(separator: "|"))
            }
            return replacing(text, regex) { placeholders[$0] }
        }
    }

    func restore(_ text: String) -> String {
        lock.withLock { originals.isEmpty ? text : replacing(text, Self.placeholder) { originals[$0] } }
    }

    private func replacing(_ text: String, _ regex: NSRegularExpression?, _ with: (String) -> String?) -> String {
        guard let regex else { return text }
        let ns = text as NSString
        var out = "", at = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let new = with(ns.substring(with: m.range)) else { continue }
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + new
            at = NSMaxRange(m.range)
        }
        return out + ns.substring(from: at)
    }
}
