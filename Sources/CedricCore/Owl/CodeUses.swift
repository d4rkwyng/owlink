import Foundation

/// Where a name is used in a source file, and in which functions, for a question that asks ("Which function calls
/// retryTurn?"). A model that sees a part of the file says that nothing calls it, or gives lines with no function.
public enum CodeUses {
    /// Longer files get none: this runs on the main thread when the question is asked.
    static let maxLength = 4_000_000
    static let maxRows = 20
    static let maxLine = 160

    private static let name = #"[`"'“]?([A-Za-z_$][\w$]*(?:(?:\.|::)[A-Za-z_$][\w$]*)*)"#
    private static let asked: [NSRegularExpression] = [
        #"\b(?:who|what|which|anything|anyone|everything|functions?|methods?|code|lines?|places?)\b[^?.\n]{0,40}?\s(?:calls?|uses?|references?|invokes?)\s+(?:the\s+)?(?:(?:function|method|constant|variable|class|type|property)\s+)?"# + name,
        #"\bcallers?\s+of\s+(?:the\s+)?(?:(?:function|method)\s+)?"# + name,
        #"\b(?:where|is|are)(?:\s+(?:is|are|else|the|function|method|constant|variable|class|type|property))*\s+"# + name + #"(?:\(\))?[`"'”]?\s+(?:(?:function|method|constant|variable|class|type|property|ever|still|being|actually|even|is|are|gets?)\s+){0,3}(?:called|used|referenced|invoked)\b"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    // "What does foo call?" asks for the opposite, and "called foo" is a name, not a call.
    private static let notNames: Set<String> = ["the", "a", "an", "it", "this", "that", "is", "are", "to", "for", "in", "of", "function", "method", "variable",
                                                "constant", "class", "type", "property", "called", "used", "and", "or", "any", "ever", "there", "here", "most", "least", "being"]

    /// The name whose uses `question` asks for.
    public static func nameAsked(in question: String) -> String? {
        let ns = question as NSString
        for r in asked {
            guard let m = r.firstMatch(in: question, range: NSRange(location: 0, length: ns.length)) else { continue }
            let found = ns.substring(with: m.range(at: 1))
            if !notNames.contains(found.lowercased()) { return found }
        }
        return nil
    }

    /// `text` is for the model; `lines` (from 1) are those it holds.
    public struct Uses: Equatable, Sendable {
        public var text: String
        public var lines: IndexSet
    }

    // `func name`, `def name`, `init(`; `name = (…) =>`; `type name(…) {`.
    private static let declarations: [NSRegularExpression] = [
        #"^\s*(?:[\w@]+(?:\([^)]*\))?\s+)*?(?:func|function\*?|def|fn|sub|proc|procedure)\s+(?:\([^)]*\)\s*)?([A-Za-z_$][\w$]*[?!]?)"#,
        #"^\s*(?:(?:public|private|internal|override|required|convenience|fileprivate|package)\s+)*(init|deinit|constructor)\b[?!]?\s*[(<{]"#,
        #"^\s*(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:async\s*)?(?:function\b|\([^)]*\)\s*(?::[^=]+)?=>|[\w$]+\s*=>)"#,
        #"^\s*(?!(?:if|for|while|switch|catch|return|else|guard|do|try|new|throw|await|with|using|lock)\b)(?:[\w$<>\[\],.&*:~]+\s+)*[*&]?([A-Za-z_$~][\w$]*)\s*\([^;]*\)\s*(?:const\s*|throws\s+[\w., ]+|->\s*[\w<>:&* ]+)?\{?\s*$"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// The function that `line` declares.
    static func declared(in line: String) -> String? {
        guard line.utf16.count <= 1_000 else { return nil }
        let ns = line as NSString, all = NSRange(location: 0, length: ns.length)
        for (i, d) in declarations.enumerated() {
            guard let m = d.firstMatch(in: line, range: all) else { continue }
            // The C form without a brace needs a type before it, at the start of the line: "save(x)" is a call.
            if i == 3, !line.contains("{"), m.range(at: 1).location == 0 || line.first == " " || line.first == "\t" { continue }
            return ns.substring(with: m.range(at: 1))
        }
        return nil
    }

    private static func isWord(_ c: unichar) -> Bool {
        c == 95 || c == 36 || Unicode.Scalar(c).map(CharacterSet.alphanumerics.contains) ?? true
    }

    /// Where `name` is, or nil: nowhere (another check answers that), or the file has no functions.
    public static func uses(of name: String, in text: NSString, lines: LineIndex, language: String?) -> Uses? {
        guard !name.isEmpty, text.length <= maxLength else { return nil }
        let last = name.components(separatedBy: CharacterSet(charactersIn: ".:")).last ?? name
        func line(_ i: Int) -> String { text.substring(with: lines.contentRange(ofLine: i)) }
        func indent(_ l: String) -> Int { l.prefix { $0 == " " || $0 == "\t" }.count }
        var at: [Int] = [], from = 0
        while from < text.length {
            let r = text.range(of: last, options: .literal, range: NSRange(location: from, length: text.length - from))
            guard r.location != NSNotFound else { break }
            from = NSMaxRange(r)
            guard r.location == 0 || !isWord(text.character(at: r.location - 1)), from == text.length || !isWord(text.character(at: from)) else { continue }
            let l = lines.line(containing: r.location)
            if at.last != l { at.append(l) }
            if at.count > 5_000 { return nil }
        }
        // A line of comment only talks about it.
        at.removeAll { l in
            let t = line(l).drop { $0 == " " || $0 == "\t" }
            return t.hasPrefix("//") || t.hasPrefix("/*") || t.hasPrefix("* ") || t.hasPrefix("--") || (t.hasPrefix("#") && language != "c" && language != "cpp")
        }
        guard !at.isEmpty else { return nil }
        let defined = at.filter { declared(in: line($0)) == last }
        let used = at.filter { !defined.contains($0) }
        var body: [String] = [], shown = IndexSet(), functions: [String] = []
        func row(_ l: Int) -> String { shown.insert(l + 1); return "\(l + 1)| " + String(line(l).trimmingCharacters(in: .whitespaces).prefix(maxLine)) }
        for l in defined.prefix(3) { body.append("Defined: " + row(l)) }
        for l in used.prefix(maxRows) {
            var depth = indent(line(l)), k = l - 1, inside: String?
            while k >= 0, l - k < 5_000, depth > 0 {
                let above = line(k), i = indent(above)
                if i < depth, i < above.count {
                    if let d = declared(in: above) { inside = "\(d) (line \(k + 1))"; shown.insert(k + 1); break }
                    // "    ) async throws -> String {": the end of a declaration over several lines stands as deep as its start.
                    depth = above[above.index(above.startIndex, offsetBy: i)] == ")" ? i + 1 : i
                }
                k -= 1
            }
            if let inside, !functions.contains(inside) { functions.append(inside) }
            body.append("In \(inside ?? "no function"): " + row(l))
        }
        guard !defined.isEmpty || !functions.isEmpty else { return nil }
        if used.count > maxRows { body.append("(\(used.count - maxRows) more lines, not shown)") }
        let title = used.isEmpty ? "\(last) is on no line but the one that defines it: nothing in this file uses it."
            : "\(last) is used on \(used.count) line\(used.count == 1 ? "" : "s")" + (functions.isEmpty ? "." : ", in \(functions.joined(separator: ", ")).")
        return Uses(text: ([title] + body).joined(separator: "\n"), lines: shown)
    }
}
