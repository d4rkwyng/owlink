import Foundation

/// High-confidence offline Markdown and prose checks (no AI):
/// - Undefined Markdown reference links (`[text][missing]` / `[missing][]`)
/// - Markdown tables with mismatched cell counts
/// - Broken Markdown ordered-list numbering or mixed bullet markers (with Fix it)
/// - Unmatched double quotes in prose (straight and curly, ignoring apostrophes/inches/code)
/// - High-confidence `then`/`than` comparative slips (with Fix it)
/// - High-confidence subject-verb slips (`we was` / `they was` / `you was`, with Fix it)
extension MarkdownRules {
    static let undefinedRefID = "rules.md.undefined-ref"
    static let raggedTableID = "rules.md.ragged-table"
    static let listMarkersID = "rules.md.list-markers"

    // MARK: Undefined reference links

    private static let refDefPattern = try! NSRegularExpression(
        pattern: #"^[ ]{0,3}\[([^\]\n]+)\]:[ \t]*(\S|$)"#
    )
    private static let refUsePattern = try! NSRegularExpression(
        pattern: #"(?<!\\)\[([^\[\]\n]+)\]\[([^\[\]\n]*)\]"#
    )

    private static func normalizeRefLabel(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    static let undefinedReferenceLink = LintRule(undefinedRefID, wholeDocument: true, applies: markdown) { input in
        let s = input.text
        guard s.range(of: "][").location != NSNotFound else { return nil }
        let st = input.markdownStructure

        var defined = Set<String>()
        for lineRange in input.lines {
            if st.isSkipped(lineRange.location) { continue }
            if let m = refDefPattern.firstMatch(in: input.string, range: lineRange) {
                let label = normalizeRefLabel(s.substring(with: m.range(at: 1)))
                if !label.isEmpty, !label.hasPrefix("^") { defined.insert(label) }
            }
        }

        var hits: [(range: NSRange, label: String)] = []
        for m in refUsePattern.matches(in: input.string, range: NSRange(location: 0, length: s.length)) {
            let full = m.range
            if st.isSkipped(full.location) || st.isSkipped(max(full.location, NSMaxRange(full) - 1)) { continue }
            // Skip escaped closing/opening brackets or footnote references.
            let textPart = s.substring(with: m.range(at: 1))
            let refPart = s.substring(with: m.range(at: 2))
            if textPart.hasPrefix("^") || refPart.hasPrefix("^") { continue }
            let rawLabel = refPart.isEmpty ? textPart : refPart
            let norm = normalizeRefLabel(rawLabel)
            guard !norm.isEmpty else { continue }
            if !defined.contains(norm) {
                hits.append((full, rawLabel.trimmingCharacters(in: .whitespaces)))
            }
        }
        guard let first = hits.first else { return nil }
        let shown = String(first.label.prefix(32))
        return LintFinding(
            kind: .warning,
            title: String(localized: "Reference link “[\(shown)]” isn’t defined."),
            detail: String(localized: "No “[\(shown)]: url” definition was found in this document.\(RulesHintProvider.andMore(hits.count))"),
            range: first.range,
            replacement: nil
        )
    }

    // MARK: Ragged Markdown tables

    /// Splits a Markdown table row into cell strings, ignoring escaped pipes
    /// and pipes inside inline backtick code spans. Returns nil if the line
    /// does not contain an unescaped pipe.
    static func tableCells(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("|") else { return nil }
        let chars = Array(trimmed)
        var pipes: [Int] = []
        var i = 0
        var inCode = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", inCode == 0, i + 1 < chars.count {
                i += 2
                continue
            }
            if c == "`" {
                var run = 0
                while i + run < chars.count, chars[i + run] == "`" { run += 1 }
                if inCode == 0 { inCode = run } else if inCode == run { inCode = 0 }
                i += run
                continue
            }
            if c == "|", inCode == 0 {
                pipes.append(i)
            }
            i += 1
        }
        guard !pipes.isEmpty else { return nil }
        // Strip leading and trailing outer pipes if present.
        var start = 0
        var end = chars.count
        if pipes.first == 0 { start = 1 }
        if pipes.last == chars.count - 1, end > start { end -= 1 }
        var cells: [String] = []
        var cellStart = start
        for p in pipes where p >= start && p < end {
            cells.append(String(chars[cellStart..<p]))
            cellStart = p + 1
        }
        cells.append(String(chars[cellStart..<end]))
        return cells
    }

    private static func isSeparatorCell(_ cell: String) -> Bool {
        let t = cell.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        var dashes = 0
        for (idx, ch) in t.enumerated() {
            if ch == "-" { dashes += 1 }
            else if ch == ":", idx == 0 || idx == t.count - 1 { continue }
            else { return false }
        }
        return dashes >= 1
    }

    static let raggedTable = LintRule(raggedTableID, applies: markdown) { input in
        let s = input.text
        guard s.range(of: "|").location != NSNotFound else { return nil }
        let st = input.markdownStructure
        let lines = input.lines
        var hits: [(range: NSRange, actual: Int, expected: Int)] = []

        var i = 0
        while i + 1 < lines.count {
            let r0 = lines[i]
            let r1 = lines[i + 1]
            if st.isSkipped(r0.location) || st.isSkipped(r1.location) { i += 1; continue }
            let l0 = s.substring(with: r0)
            let l1 = s.substring(with: r1)
            guard let headerCells = tableCells(l0),
                  let sepCells = tableCells(l1),
                  sepCells.allSatisfy(isSeparatorCell) else {
                i += 1
                continue
            }
            let expected = headerCells.count
            guard expected >= 2 || (l0.trimmingCharacters(in: .whitespaces).hasPrefix("|") && l0.trimmingCharacters(in: .whitespaces).hasSuffix("|")) else {
                i += 1
                continue
            }
            if sepCells.count != expected {
                hits.append((r1, sepCells.count, expected))
            }
            var j = i + 2
            while j < lines.count {
                let rj = lines[j]
                if st.isSkipped(rj.location) { break }
                let lj = s.substring(with: rj)
                let trimmed = lj.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(">") { break }
                guard let rowCells = tableCells(lj) else { break }
                if rowCells.count != expected {
                    hits.append((rj, rowCells.count, expected))
                }
                j += 1
            }
            i = j
        }

        guard let first = hits.first else { return nil }
        let word = first.actual == 1 ? String(localized: "cell") : String(localized: "cells")
        return LintFinding(
            kind: .warning,
            title: String(localized: "Table row has \(first.actual) \(word) instead of \(first.expected)."),
            detail: String(localized: "The table header has \(first.expected) columns, so this row won’t line up.\(RulesHintProvider.andMore(hits.count))"),
            range: first.range,
            replacement: nil
        )
    }

    // MARK: Broken list numbering & mixed bullet markers

    private static let orderedItemPattern = try! NSRegularExpression(pattern: #"^([ ]*)(\d+)([.)])[ \t]+\S"#)
    private static let bulletItemPattern = try! NSRegularExpression(pattern: #"^([ ]*)([-*+])[ \t]+\S"#)
    private static let thematicBreakPattern = try! NSRegularExpression(pattern: #"^[ ]{0,3}(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})$"#)

    private struct OrderedItem {
        let indent: Int
        let number: Int
        let delim: String
        let numberRange: NSRange
    }

    private struct BulletItem {
        let indent: Int
        let marker: String
        let markerRange: NSRange
    }

    static let listMarkers = LintRule(listMarkersID, applies: markdown) { input in
        let s = input.text
        let st = input.markdownStructure
        let lines = input.lines

        var orderedGroups: [[OrderedItem]] = []
        var bulletGroups: [[BulletItem]] = []
        var activeOrdered: [Int: [OrderedItem]] = [:]
        var activeBullet: [Int: [BulletItem]] = [:]

        func flushAll(indentAtOrAbove minIndent: Int) {
            for k in activeOrdered.keys where k >= minIndent {
                if let g = activeOrdered.removeValue(forKey: k), g.count >= 2 { orderedGroups.append(g) }
            }
            for k in activeBullet.keys where k >= minIndent {
                if let g = activeBullet.removeValue(forKey: k), g.count >= 2 { bulletGroups.append(g) }
            }
        }

        for r in lines {
            if st.isSkipped(r.location) {
                flushAll(indentAtOrAbove: 0)
                continue
            }
            let line = s.substring(with: r)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if thematicBreakPattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
                flushAll(indentAtOrAbove: 0)
                continue
            }

            let nsLine = line as NSString
            let fullLine = NSRange(location: 0, length: nsLine.length)
            if let m = orderedItemPattern.firstMatch(in: line, range: fullLine) {
                let indent = m.range(at: 1).length
                let numStr = nsLine.substring(with: m.range(at: 2))
                let delim = nsLine.substring(with: m.range(at: 3))
                if let num = Int(numStr) {
                    // Close deeper lists and any bullet list at the same indent.
                    flushAll(indentAtOrAbove: indent + 1)
                    if let bg = activeBullet.removeValue(forKey: indent), bg.count >= 2 { bulletGroups.append(bg) }
                    if let existing = activeOrdered[indent], existing.first?.delim != delim {
                        if existing.count >= 2 { orderedGroups.append(existing) }
                        activeOrdered[indent] = []
                    }
                    let numRange = NSRange(location: r.location + m.range(at: 2).location, length: m.range(at: 2).length)
                    activeOrdered[indent, default: []].append(OrderedItem(indent: indent, number: num, delim: delim, numberRange: numRange))
                    continue
                }
            }
            if let m = bulletItemPattern.firstMatch(in: line, range: fullLine) {
                let indent = m.range(at: 1).length
                let marker = nsLine.substring(with: m.range(at: 2))
                flushAll(indentAtOrAbove: indent + 1)
                if let og = activeOrdered.removeValue(forKey: indent), og.count >= 2 { orderedGroups.append(og) }
                let markerRange = NSRange(location: r.location + m.range(at: 2).location, length: m.range(at: 2).length)
                activeBullet[indent, default: []].append(BulletItem(indent: indent, marker: marker, markerRange: markerRange))
                continue
            }

            // Non-list non-blank line: count leading spaces to see if it's a continuation of a list item.
            let leadSpaces = line.prefix(while: { $0 == " " }).count
            flushAll(indentAtOrAbove: leadSpaces)
        }
        flushAll(indentAtOrAbove: 0)

        // Prefer ordered-list numbering fixes first, then mixed bullet markers.
        for group in orderedGroups {
            // CommonMark allows all-1. auto-numbering; never flag that.
            if group.allSatisfy({ $0.number == 1 }) { continue }
            let start = group[0].number
            var edits: [(NSRange, String)] = []
            for (idx, item) in group.enumerated() {
                let want = start + idx
                if item.number != want {
                    edits.append((item.numberRange, "\(want)"))
                }
            }
            if !edits.isEmpty, let fix = RulesHintProvider.spanEdit(s, edits) {
                return LintFinding(
                    kind: .fix,
                    title: String(localized: "List numbering skips or repeats. Renumber?"),
                    detail: String(localized: "Expected \(start)–\(start + group.count - 1) in order; Fix it renumbers this list."),
                    range: fix.range,
                    replacement: fix.replacement
                )
            }
        }

        for group in bulletGroups {
            let firstMarker = group[0].marker
            var edits: [(NSRange, String)] = []
            for item in group where item.marker != firstMarker {
                edits.append((item.markerRange, firstMarker))
            }
            if !edits.isEmpty, let fix = RulesHintProvider.spanEdit(s, edits) {
                return LintFinding(
                    kind: .fix,
                    title: String(localized: "Mixed bullet markers in this list. Use “\(firstMarker)” ?").replacingOccurrences(of: " ?", with: "?"),
                    detail: String(localized: "This list mixes bullet styles; Fix it changes them all to “\(firstMarker)”."),
                    range: fix.range,
                    replacement: fix.replacement
                )
            }
        }

        return nil
    }
}

/// Conservative offline prose checks for Markdown and Plain Text (no AI).
enum ProseRules {
    static let unmatchedQuoteID = "rules.prose.unmatched-quote"
    static let thenThanID = "rules.prose.then-than"
    static let subjectVerbID = "rules.prose.subject-verb"

    static let prose = LintRule.languages(["markdown", "plain"])

    private static func maskedProse(_ input: LintInput) -> NSString? {
        guard let language = Language(rawValue: input.language),
              language == .markdown || language == .plain,
              ProseDetector.languageAllows(language, fileName: input.fileName) else { return nil }
        if language == .plain {
            if RulesHintProvider.isWhitespaceSignificant(input.context) { return nil }
            guard ProseDetector.isProse(input.text, language: .plain, fileName: input.fileName) else { return nil }
        }
        if language == .markdown, !input.whole, input.context.textStart > 0,
           input.facts.openFence == nil, input.facts.frontMatterPrefix == 0,
           input.markdownStructure.unclosed != nil {
            return nil
        }
        return ProseMask.masked(input.text, language: language, openFence: input.facts.openFence, blankPrefix: input.facts.frontMatterPrefix) as NSString
    }

    private static func preserveCase(_ original: String, replacement: String) -> String {
        if original == original.uppercased(), original != original.lowercased() {
            return replacement.uppercased()
        }
        if original.first?.isUppercase == true {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    // MARK: Unmatched quotes

    static let unmatchedQuote = LintRule(unmatchedQuoteID, applies: prose) { input in
        guard let masked = maskedProse(input) else { return nil }
        let s = input.text
        let lines = input.lines

        // Group non-blank lines into paragraphs.
        var paragraphs: [NSRange] = []
        var paraStart: Int?
        var paraEnd = 0
        for r in lines {
            let origTrim = s.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
            let maskTrim = masked.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
            if origTrim.isEmpty || maskTrim.isEmpty {
                if let ps = paraStart {
                    paragraphs.append(NSRange(location: ps, length: paraEnd - ps))
                    paraStart = nil
                }
            } else {
                if paraStart == nil { paraStart = r.location }
                paraEnd = NSMaxRange(r)
            }
        }
        if let ps = paraStart {
            paragraphs.append(NSRange(location: ps, length: paraEnd - ps))
        }

        var hits: [NSRange] = []
        for (pIdx, para) in paragraphs.enumerated() {
            var straightQuotes: [Int] = []
            var openCurly: [Int] = []
            var strayCloseCurly: [Int] = []

            let end = NSMaxRange(para)
            for i in para.location..<end {
                let c = masked.character(at: i)
                if c == 34 { // "
                    // Skip inch measurements like 5" or 12.5" when preceded by a digit and not following a quote.
                    if i > para.location {
                        let prev = masked.character(at: i - 1)
                        if prev >= 48 && prev <= 57, straightQuotes.count % 2 == 0 {
                            continue
                        }
                    }
                    straightQuotes.append(i)
                } else if c == 0x201C { // “
                    openCurly.append(i)
                } else if c == 0x201D { // ”
                    if !openCurly.isEmpty {
                        openCurly.removeLast()
                    } else {
                        strayCloseCurly.append(i)
                    }
                }
            }

            if straightQuotes.count % 2 == 1, let last = straightQuotes.last {
                hits.append(NSRange(location: last, length: 1))
            }
            for pos in strayCloseCurly {
                hits.append(NSRange(location: pos, length: 1))
            }
            if let unclosed = openCurly.last {
                // Multi-paragraph English dialogue: an unclosed “ at paragraph end
                // is normal if the next paragraph opens with “.
                var continuesDialogue = false
                if pIdx + 1 < paragraphs.count {
                    let nextPara = paragraphs[pIdx + 1]
                    var k = nextPara.location
                    while k < NSMaxRange(nextPara), masked.character(at: k) == 32 || masked.character(at: k) == 9 { k += 1 }
                    if k < NSMaxRange(nextPara), masked.character(at: k) == 0x201C {
                        continuesDialogue = true
                    }
                }
                if !continuesDialogue {
                    hits.append(NSRange(location: unclosed, length: 1))
                }
            }
        }

        hits.sort { $0.location < $1.location }
        guard let first = hits.first else { return nil }
        return LintFinding(
            kind: .warning,
            title: String(localized: "Unmatched quote \(input.at(first.location))."),
            detail: String(localized: "This paragraph has a double quote without a matching pair.\(RulesHintProvider.andMore(hits.count))"),
            range: first,
            replacement: nil
        )
    }

    // MARK: High-confidence then/than slips

    private static let ratherOtherThen = try! NSRegularExpression(
        pattern: #"\b(?:rather|other)[ \t]+(then)\b(?=[ \t]+[\p{L}\p{N}])"#,
        options: [.caseInsensitive]
    )
    private static let comparativeThen = try! NSRegularExpression(
        pattern: #"\b(?:better|worse|more|less|greater|smaller|larger|higher|lower|faster|slower|older|younger|bigger|easier|harder|longer|shorter|sooner|earlier|later|closer|further|farther|stronger|weaker|cheaper|simpler|cleaner|safer|smarter|quicker)[ \t]+(then)[ \t]+(?:a|an|the|this|that|these|those|my|your|his|her|its|our|their|any|some|one|two|three|four|five|most|all|ever|before|expected|usual|enough|half|i|you|he|she|we|they|it|me|him|us|them|\d+)\b"#,
        options: [.caseInsensitive]
    )

    static let thenThan = LintRule(thenThanID, applies: prose) { input in
        guard let masked = maskedProse(input) else { return nil }
        let mStr = masked as String
        let full = NSRange(location: 0, length: masked.length)
        var seen = Set<Int>()
        var hits: [(wordRange: NSRange, phraseRange: NSRange)] = []

        for re in [ratherOtherThen, comparativeThen] {
            for m in re.matches(in: mStr, range: full) {
                let wr = m.range(at: 1)
                if seen.insert(wr.location).inserted {
                    hits.append((wr, m.range))
                }
            }
        }
        hits.sort { $0.wordRange.location < $1.wordRange.location }
        guard let first = hits.first else { return nil }

        let edits: [(NSRange, String)] = hits.map { h in
            let orig = input.text.substring(with: h.wordRange)
            return (h.wordRange, preserveCase(orig, replacement: "than"))
        }
        guard let fix = RulesHintProvider.spanEdit(input.text, edits) else { return nil }
        let shown = String(input.text.substring(with: first.phraseRange).prefix(36))
        return LintFinding(
            kind: .fix,
            title: String(localized: "“\(shown)”: use “than”?"),
            detail: String(localized: "Use “than” for comparisons and “then” for time or sequence.\(RulesHintProvider.andMore(hits.count))"),
            range: fix.range,
            replacement: fix.replacement
        )
    }

    // MARK: High-confidence subject-verb slips

    private static let subjectVerbPattern = try! NSRegularExpression(
        pattern: #"\b(we|they|you)[ \t]+(was)\b"#,
        options: [.caseInsensitive]
    )

    /// Returns true if offset lies inside balanced straight or curly double quotes on the same line.
    private static func insideQuotes(_ s: NSString, at offset: Int) -> Bool {
        let lr = s.lineRange(for: NSRange(location: offset, length: 0))
        var straight = false
        var curly = 0
        for i in lr.location..<offset {
            let c = s.character(at: i)
            if c == 34 { straight.toggle() }
            else if c == 0x201C { curly += 1 }
            else if c == 0x201D, curly > 0 { curly -= 1 }
        }
        return straight || curly > 0
    }

    static let subjectVerb = LintRule(subjectVerbID, applies: prose) { input in
        guard let masked = maskedProse(input) else { return nil }
        let mStr = masked as String
        let full = NSRange(location: 0, length: masked.length)
        var hits: [(subject: String, wasRange: NSRange, phraseRange: NSRange)] = []
        for m in subjectVerbPattern.matches(in: mStr, range: full) {
            let wr = m.range(at: 2)
            if insideQuotes(masked, at: m.range.location) { continue }
            hits.append((input.text.substring(with: m.range(at: 1)), wr, m.range))
        }
        guard let first = hits.first else { return nil }
        let edits: [(NSRange, String)] = hits.map { h in
            let orig = input.text.substring(with: h.wasRange)
            return (h.wasRange, preserveCase(orig, replacement: "were"))
        }
        guard let fix = RulesHintProvider.spanEdit(input.text, edits) else { return nil }
        let origWas = input.text.substring(with: first.wasRange)
        let repWere = preserveCase(origWas, replacement: "were")
        return LintFinding(
            kind: .fix,
            title: String(localized: "“\(first.subject) \(origWas)” → “\(first.subject) \(repWere)”?"),
            detail: String(localized: "“\(first.subject)” takes “were”, not “was”.\(RulesHintProvider.andMore(hits.count))"),
            range: fix.range,
            replacement: fix.replacement
        )
    }
}
