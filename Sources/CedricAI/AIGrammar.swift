import Foundation
import CedricCore

/// "Check Grammar with Cedric": asks the chat engine for grammar mistakes in
/// prose and turns its answer into the same `GrammarResult`s the system
/// checker produces, so they become the usual green underlines, the owl's
/// "Fix it" bubble and Fix Grammar… steps. Nothing is shown that can't be
/// found word for word in the text, or that rewrites more than a few words.
public enum AIGrammar {
    public static let maxIssues = 6
    public static let maxFind = 80
    /// Words that may differ between `find` and `replacement`.
    public static let maxWordChange = 4

    public static func messages(text: String, model: String = "", server: Bool = false) -> [OwlChatMessage] {
        var user = "Prose:\n```\n\(text)\n```"
        if model.lowercased().contains("qwen3") { user += "\n/no_think" }
        return [.system(OwlPrompts.persona(server: server) + "\n\n" + OwlPrompts.grammarTask + "\n\n" + OwlPrompts.untrustedDocument), .user(user)]
    }

    /// Asks `engine` about `text` (prose, already masked), capped to 8 KB of
    /// UTF-8 (the limit Cedric's notice promises for what automatic checks
    /// send; `HintPrompt.capped`, the same clamp the hints use, on a
    /// character boundary) and then to the engine's budget.
    /// `sendAllowed` (automatic passes only; nil for one the user asked for):
    /// asked right before the request goes out, and a no sends nothing.
    public static func check(_ text: String, engine: any OwlChatEngine,
                             sendAllowed: (@Sendable () -> Bool)? = nil,
                             consent: SendGate.Consent? = nil) async throws -> [GrammarResult] {
        let bounded = HintPrompt.capped(text)
        let ns = bounded as NSString
        var capped = bounded
        if ns.length > engine.contextBudget {
            var n = max(0, engine.contextBudget)
            if n > 0, CFStringIsSurrogateHighCharacter(ns.character(at: n - 1)) { n -= 1 }   // never half a pair
            capped = ns.substring(to: n)
        }
        if let allowed = sendAllowed, !allowed() { return [] }
        // An automatic pass: the server this engine POSTs to must be one the user confirmed, read from the consent record now
        // (not from a flag): the saved address may have moved since the pass began. The client asks again right before the POST.
        if let consent, let url = engine.serverBaseURL, !consent.ask(url) { return [] }
        // The client asks the same gate again after its name lookup, right before the POST (and before a retry).
        let check = sendAllowed.map { SendGate.Check($0) }
        let wire = messages(text: capped, model: engine.scoreKey, server: engine.usesServer)
        // Its tab was closed while the engine was made (astra-802).
        try Task.checkCancellation()
        let turn: OwlTurn
        do {
            turn = try await SendGate.$consent.withValue(consent) { try await SendGate.$current.withValue(check) {
                try await engine.turn(wire, tools: [], toolbox: nil, maxTokens: 500) { _ in }
            } }
        } catch LocalAIError.cutAtLimit {
            return []   // the 500-token budget is on purpose: a list cut at it is not used
        }
        guard case .answer(let raw) = turn else { return [] }
        return parse(raw, text: capped as NSString)
    }

    /// The model's JSON → verified results (sentence = the paragraph the
    /// words are in; detail range relative to it).
    public static func parse(_ raw: String, text: NSString) -> [GrammarResult] {
        let trimmed = OwlChatRunner.stripThinking(raw)
        guard let list = issueList(trimmed) else { return [] }
        var out: [GrammarResult] = []
        var used: [NSRange] = []
        // What each phrase should become, from every report that could be used. Only the correction
        // counts: reports that differ in "why" agree.
        var wanted: [String: [String]] = [:]
        for item in list {
            guard let find = item["find"]?.string, let rep = item["replacement"]?.string, verify(find: find, replacement: rep) else { continue }
            wanted[find, default: []].append(rep)
        }
        for item in list where out.count < maxIssues {
            guard let find = item["find"]?.string, let rep = item["replacement"]?.string else { continue }
            let why = item["why"]?.string ?? ""
            guard verify(find: find, replacement: rep) else { continue }
            // Count all whole-word matches before excluding earlier edits.
            // Reports that agree can cover every occurrence without guessing; two different
            // corrections of one phrase are a guess, even where it occurs once.
            let reports = wanted[find] ?? []
            guard reports.allSatisfy({ $0 == rep }) else { continue }
            var search = NSRange(location: 0, length: text.length)
            var matches: [NSRange] = []
            while search.length > 0, matches.count <= reports.count {
                let r = text.range(of: find, options: [], range: search)
                guard r.location != NSNotFound else { break }
                if isWordBounded(r, in: text) { matches.append(r) }
                let next = r.location + 1  // Include overlapping phrases.
                search = NSRange(location: next, length: text.length - next)
            }
            if matches.count > 1 {
                guard matches.count == reports.count else { continue }
            }
            guard let r = matches.first(where: { match in
                !used.contains { NSIntersectionRange($0, match).length > 0 }
            }) else { continue }
            used.append(r)
            let sentence = text.paragraphRange(for: r)
            out.append(GrammarResult(sentence: sentence, details: [GrammarDetail(
                range: NSRange(location: r.location - sentence.location, length: r.length),
                description: why.isEmpty ? String(localized: "Grammar suggestion from the AI.") : String(why.prefix(200)),
                corrections: [rep])]))
        }
        return out
    }

    /// `{"issues": [ … ]}`, or the list alone (Qwen4 with thinking off), with anything around it (a code fence).
    private static func issueList(_ s: String) -> [OwlJSON]? {
        guard let start = s.firstIndex(where: { $0 == "{" || $0 == "[" }),
              let end = s.lastIndex(of: s[start] == "{" ? "}" : "]"), start < end,
              let json = OwlJSON.parse(String(s[start...end])) else { return nil }
        if case .array(let list)? = s[start] == "{" ? json["issues"] : json { return list }
        return nil
    }

    /// A small, real change: one line, a few words, not just case or spacing.
    public static func verify(find: String, replacement: String) -> Bool {
        guard !find.isEmpty, find.count <= maxFind, replacement.count <= maxFind * 2,
              !find.contains("\n"), !replacement.contains("\n"), find != replacement else { return false }
        let a = find.split(whereSeparator: \.isWhitespace), b = replacement.split(whereSeparator: \.isWhitespace)
        guard a.count <= 8, b.count <= 10 else { return false }
        let changed = LineDiff.diff(a.map(String.init), b.map(String.init)).filter {
            if case .equal = $0 { return false }
            return true
        }.count
        return changed > 0 && changed <= maxWordChange * 2
    }

    static func isWordBounded(_ r: NSRange, in text: NSString) -> Bool {
        func isWord(_ c: unichar) -> Bool {
            guard let s = Unicode.Scalar(c) else { return false }
            return CharacterSet.alphanumerics.contains(s)
        }
        if r.location > 0, isWord(text.character(at: r.location - 1)), isWord(text.character(at: r.location)) { return false }
        let e = NSMaxRange(r)
        if e < text.length, isWord(text.character(at: e)), isWord(text.character(at: e - 1)) { return false }
        return true
    }
}
