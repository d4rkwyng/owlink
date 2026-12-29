import Foundation
import CedricCore

/// Asked for problems, a small model often says there are none (eval-02: on 18 of 24 texts with planted mistakes, some of
/// which Owlink's own checks had already found). So "no problems" isn't the last word: the offline checks' findings are
/// listed instead, with what the same model finds when asked one narrow thing at a time, which it does far better
/// (grammar, tone and wording in prose, comments that are wrong in code).
enum OwlProblemsSecondLook {
    private static let none = try! NSRegularExpression(pattern: [
        #"\bnone\s+found\b"#,
        #"(?:\bno|(?:\bnot|n['’]t)\s+(?:\w+\s+){0,3}?any|without\s+any)\s+(?:(?:real|obvious|significant|major|serious|clear|likely|grammar|grammatical|spelling|actual)\s+)*(?:problems?|issues?|errors?|mistakes?|bugs?)\b"#,
        #"\bnothing\s+(?:is\s+)?wrong\b"#,
        #"\bfree\s+(?:of|from)\s+(?:errors?|mistakes?|problems?|issues?|contradictions?)\b"#,
    ].joined(separator: "|"), options: [.caseInsensitive])
    /// A finding in a list, or one that names its line: the model did find something.
    private static let finding = try! NSRegularExpression(
        pattern: #"^\s*(?:[-*•]|\d+[.)])\s+\S|^\s*(?:\*\*)?lines?\s+\d+(?:\s*[-–]\s*\d+)?(?:\*\*)?\s*(?::|\bhas\b|\bcontains\b)"#,
        options: [.caseInsensitive, .anchorsMatchLines])

    /// The answer says there are no problems, and names none.
    static func claimsNone(_ answer: String) -> Bool {
        let all = NSRange(location: 0, length: (answer as NSString).length)
        return none.firstMatch(in: answer, range: all) != nil && finding.firstMatch(in: answer, range: all) == nil
    }

    static func applies(_ req: OwlChatRequest) -> Bool {
        guard req.inlineSelection == nil, !req.reworksLastAnswer else { return false }
        return req.action == .findProblems || (req.action == nil && asksInGeneral(req.question))
    }

    private static let generalWords: Set<String> = [
        "problem", "problems", "error", "errors", "issue", "issues", "mistake", "mistakes", "wrong", "proofread", "bug", "bugs",
        "is", "are", "there", "any", "anything", "something", "what", "whats", "which", "does", "do", "has", "have", "can", "could", "would",
        "you", "please", "me", "i", "it", "find", "check", "list", "show", "see", "tell", "look", "for", "in", "with", "of", "and", "or",
        "the", "this", "that", "my", "all", "real", "s", "if", "a", "here", "cedric",
        "document", "file", "text", "code", "note", "notes", "letter", "page", "email", "script", "draft",
    ]
    /// "Is anything wrong with this document?", not "any broken links?" or "what's wrong with the date?": the second look
    /// would answer something that wasn't asked.
    static func asksInGeneral(_ question: String) -> Bool {
        let words = question.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        return OwlChecks.asksAboutProblems(question) && words.allSatisfy(generalWords.contains)
    }

    /// One narrow question for the model.
    enum Pass: CaseIterable {
        case tone, wording, comments

        private static let reply = #""find" is copied character for character. If there are none, reply {"issues":[]}."#
        private static let plain = #"Reply with JSON only: {"issues":[{"find":"exact words from the text","why":"one short sentence"}]} "#

        var task: String {
            switch self {
            case .tone:
                return "Task: find sentences in the text below whose tone is wrong for its reader. Kinds: insult, threat, condescending, dismissive, "
                    + "sarcastic, slang, over-hedged. Most sentences are fine; list only clear cases. At most 5. "
                    + #"Reply with JSON only: {"issues":[{"find":"exact words from the text","kind":"one of the kinds","why":"one short sentence"}]} "#
                    + Self.reply
            case .wording:
                return "Task: find sentences in the text below that are hard to read: far too long, wordy (\"in the event that\" for \"if\"), or passive "
                    + "so that nobody knows who acts. Most sentences are fine; list only clear cases. At most 5. " + Self.plain + Self.reply
            case .comments:
                return "Task: compare each comment in the code below with the code it describes. Find comments that are wrong: they say something "
                    + "the code does not do (another unit, order, value, name or result). A comment that is right is fine. At most 4. " + Self.plain + Self.reply
            }
        }

        func messages(_ text: String, model: String, server: Bool) -> [OwlChatMessage] {
            var user = "Text:\n```\n\(text)\n```"
            if model.lowercased().contains("qwen3") { user += "\n/no_think" }
            return [.system(OwlPrompts.persona(server: server) + "\n\n" + task + "\n\n" + OwlPrompts.untrustedDocument), .user(user)]
        }

        /// The model's list, each at the words it names. One whose words aren't in the text is dropped.
        static func parse(_ answer: String, text: NSString) -> [(range: NSRange, why: String)] {
            var out: [(range: NSRange, why: String)] = []
            for item in AIGrammar.issueList(OwlChatRunner.stripThinking(answer)) ?? [] {
                guard let find = item["find"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), find.count >= 8,
                      let why = item["why"]?.string, !why.isEmpty else { continue }
                let r = text.range(of: find)
                guard r.location != NSNotFound, !out.contains(where: { NSIntersectionRange($0.range, r).length > 0 }) else { continue }
                out.append((r, String(why.prefix(200))))
                if out.count == 5 { break }
            }
            return out
        }
    }

    /// The findings as a list, or nil: nothing found, so the model's answer stands.
    /// `ask` is one turn of the model without tools: its text, or nil.
    static func findings(_ req: OwlChatRequest, model: String, server: Bool,
                         ask: ([OwlChatMessage]) async throws -> String?) async throws -> String? {
        let ns = req.snapshot.text as NSString
        let range = NSIntersectionRange(req.context.range, NSRange(location: 0, length: ns.length))
        let asked = req.context.firstLine...max(req.context.firstLine, req.context.lastLine)
        var found: [(line: Int, range: NSRange?, text: String)] = []
        // A part of a long file, a selection or the visible text: only what is on those lines.
        let everywhere = req.context.scope == .wholeDocument && req.reviewPartHeader == nil
        for f in req.problemReport().findings where everywhere || asked.contains(f.line) { found.append((f.line, f.range, f.message)) }
        func taken(_ r: NSRange) -> Bool { found.contains { $0.range.map { NSIntersectionRange($0, r).length > 0 } ?? false } }
        var text = ns.substring(with: range)
        if req.prose, range.length > 0 {
            let language = Language(rawValue: req.snapshot.language) ?? .plain
            // Masked from the top, so that a part that starts inside a code block isn't read as prose.
            text = ns.length <= 256_000
                ? (ProseMask.masked(ns, language: language) as NSString).substring(with: range)
                : ProseMask.masked(ns.substring(with: range) as NSString, language: language)
            let reply = try await ask(AIGrammar.messages(text: text, model: model, server: server))
            for g in reply.map({ AIGrammar.parse($0, text: text as NSString) }) ?? [] {
                for d in g.details {
                    let r = NSRange(location: range.location + g.sentence.location + d.range.location, length: d.range.length)
                    guard NSMaxRange(r) <= NSMaxRange(range), let to = d.corrections.first, !taken(r) else { continue }
                    let was = ns.substring(with: r)
                    found.append((req.snapshot.lineNumber(at: r.location), r, String(localized: "“\(was)” should be “\(to)”.")
                                  + (req.reviewPartHeader == nil ? " " + d.description : "")))   // a part's go into one answer: short
                }
            }
        }
        // A long file has many parts: only the pass that finds most.
        let passes: [Pass] = !req.prose ? [.comments] : req.reviewPartHeader == nil ? [.tone, .wording] : [.tone]
        for pass in passes where !text.allSatisfy(\.isWhitespace) {
            guard let reply = try await ask(pass.messages(text, model: model, server: server)) else { continue }
            for f in Pass.parse(reply, text: text as NSString) {
                let r = NSRange(location: range.location + f.range.location, length: f.range.length)
                guard !taken(r) else { continue }
                let words = ns.substring(with: r).replacingOccurrences(of: "\n", with: " ")
                found.append((req.snapshot.lineNumber(at: r.location), r, "“\(words.count > 90 ? words.prefix(90) + "…" : words[...])”: \(f.why)"))
            }
        }
        guard !found.isEmpty else { return nil }
        found.sort { $0.line < $1.line }
        var rows = found.prefix(8).map { "- " + String(localized: "Line \($0.line): \($0.text)") }
        if found.count > 8 { rows.append(String(localized: "And \(found.count - 8) more.")) }
        return rows.joined(separator: "\n")
    }
}
