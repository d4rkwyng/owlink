import Foundation

// cedric-use-19: "Add a row ... right after the Pro row" came back from Apple's on-device model as a
// REPLACE of the Pro row with the new row. The structure check passes that (the new row is a valid row),
// and applying it deletes a plan. For a request that asks to ADD lines, the proposal may only add: the text
// of every line the edit touches stays, in order. This file holds the (conservative) request classifier and
// the check; the gate (`OwlEditGate.insertionOnly`) wires them in.

public enum OwlInsertionIntent {
    /// Whether the user's words ask to add new lines (a row, line, item, bullet, ...) and nothing else: an add
    /// verb whose object is a line-like noun ("add a row", not "add a comma to the row"), and no verb that changes
    /// or removes existing text. Conservative on purpose: a request this does not recognize gets no extra check.
    public static func isInsertion(_ request: String) -> Bool {
        let t = request.lowercased()
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        // Not "line breaks", "row numbers", "each item's total": those go into lines that are there.
        let unit = #"(?:rows?|lines?|items?|entr(?:y|ies)|bullets?|paragraphs?|headings?|sections?|steps?|records?)\b"#
            + #"(?!['’]|\s+(?:numbers?|numbering|breaks?|endings?|feeds?|spacing|lengths?|heights?|counts?|totals?|types?|titles?|names?|labels?|styles?|levels?|markers?|separators?|wrapping)\b)"#
        // The words between the verb and its object: "a", "two new", never past a preposition.
        let words = #"(?:(?!(?:up|to|at|on|in|of|for|with|after|before|from|into|onto|under|above|below|around|between|and|or)\b)[\p{L}\p{N}'’"“”-]+\s+){0,5}"#
        // "put the last row first" moves one: only "put a row", "include two items".
        let some = #"(?:an?|another|one|two|three|some|\d{1,2})\s+"#
        // "Is there another row for Team?" asks, it doesn't add.
        let asks = has(#"^\s*(?:is|are|was|were|do|does|did|has|have|why|what|which|who|where|when|how)\b"#)
        guard has(#"\b(?:add|adds|insert|append|prepend)\s+"# + words + unit)
                || has(#"\b(?:create|write|make)\s+(?:a\s+|an\s+|the\s+)?new\s+"# + unit)
                || has(#"\b(?:put|include)\s+(?:in\s+)?"# + some + words + unit)
                || (!asks && has(#"\b(?:another|(?:one|two|three|\d{1,2})\s+more)\s+"# + words + unit))
                || has(#"^\s*(?:and\s+)?(?:an?\s+)?new\s+"# + unit + #"\s*(?:[:,–—-]|for\b|with\b|after\b|before\b|at\b|$)"#)
                || isInsertionElsewhere(t) else { return false }
        // Also changing or removing something: no insertion-only rule.
        let changes = #"\b(?:change|changes|replace|replaces|rename|fix|update|rewrite|swap|remove|delete|correct|modify|move|convert|turn|split|merge|combine|sort|reorder|reformat|shorten|translate|instead|edit\s+(?:the|line|row))\b"#
        return !has(changes)
    }

    /// The same in German, French, Spanish and Italian: "Füge eine Zeile für Team hinzu", "Ajoute une ligne".
    private static func isInsertionElsewhere(_ t: String) -> Bool {
        let s = t.precomposedStringWithCanonicalMapping
        func has(_ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
        let between = #"(?:neuen?\s+|weiteren?\s+|nouvelle\s+|nouvel\s+|autre\s+|nueva\s+|nuevo\s+|otra\s+|otro\s+|nuova\s+|nuovo\s+|altra\s+|altro\s+)?"#
        guard has(#"\bfügen?\s+(?:sie\s+)?(?:bitte\s+)?(?:eine?n?\s+)"# + between + #"(?:zeile|eintrag|punkt|absatz|abschnitt|schritt)\b.*\b(?:hinzu|ein)\b"#)
                || has(#"\b(?:ajoute[rz]?|insère|insérer|insérez)\s+(?:une?\s+)"# + between + #"(?:ligne|élément|entrée|puce|paragraphe|section|étape)\b"#)
                || has(#"\b(?:añade|añadir|añada|agrega|agregar|agregue|inserta|insertar|inserte)\s+(?:una?\s+)"# + between + #"(?:fila|línea|linea|elemento|entrada|viñeta|párrafo|sección|paso)\b"#)
                || has(#"\b(?:aggiungi|aggiungere|aggiunga|inserisci|inserire)\s+(?:una?\s+|un['’]\s*)"# + between + #"(?:riga|elemento|voce|paragrafo|sezione|passaggio)\b"#) else { return false }
        return !has(#"\b(?:ersetz\w*|änder\w*|lösch\w*|entfern\w*|verschieb\w*|remplac\w*|modifi\w*|chang\w*|supprim\w*|déplac\w*|reemplaz\w*|cambi\w*|elimin\w*|borr\w*|muev\w*|mover|sostitui\w*|rimuov\w*|spost\w*)"#)
    }

    /// `old` (whole lines the edit covers) appear in `new` in order, each with all its text. Other lines may be added anywhere.
    static func keepsEveryLine(old: [Substring], new: [Substring]) -> Bool {
        var i = 0
        for line in new where i < old.count && keeps(old[i], in: line) { i += 1 }
        return i == old.count
    }

    /// `new` is `old`, or `old` with text added in one place: the comma a list needs before its next item, an item in
    /// a list written on one line, a comment. A word made longer ("b" to "bread") is another word, not `old` kept.
    static func keeps(_ old: Substring, in new: Substring) -> Bool {
        if old == new { return true }
        let o = Array(old), n = Array(new)
        guard n.count > o.count else { return false }
        var head = 0
        while head < o.count, o[head] == n[head] { head += 1 }
        var tail = 0
        while tail < o.count - head, o[o.count - 1 - tail] == n[n.count - 1 - tail] { tail += 1 }
        guard head + tail == o.count else { return false }
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        let first = n[head], last = n[n.count - tail - 1]
        return !(head > 0 && word(o[head - 1]) && word(first)) && !(tail > 0 && word(o[head]) && word(last))
    }
}

extension OwlEditValidation {
    /// For an add request: a HARD problem when the edit does not keep the text of every line it covers (a replace,
    /// a reorder, a removal). The covered lines are the whole document lines the replaced range touches, so an
    /// edit that starts or ends inside a line is judged on that line.
    static func insertionIssues(before: String, after: String, original: String, firstLine: Int) -> [OwlEditIssue] {
        func split(_ s: String) -> [Substring] { s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasSuffix("\r") ? $0.dropLast() : $0 } }
        let b = split(before), a = split(after)
        let count = lines(original, firstLine: firstLine).count
        let start = firstLine - 1, newCount = count + a.count - b.count
        // 0: every covered line is gone.
        guard start >= 0, newCount >= 0, start + count <= b.count, start + newCount <= a.count else { return [] }
        let old = Array(b[start..<(start + count)]), new = Array(a[start..<(start + newCount)])
        guard !OwlInsertionIntent.keepsEveryLine(old: old, new: new) else { return [] }
        return [OwlEditIssue(check: .structure, severity: .hard,
                             message: String(localized: "An added line must keep the existing lines: this edit replaces, reorders or removes one"),
                             line: firstLine)]
    }
}
