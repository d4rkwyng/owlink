import Foundation
import CedricCore

/// A typed question asked after an answer ("And for managers?", "Which line is that on?") in a document too long to
/// send whole. Its words don't say what it is about, so a search for them finds the wrong lines or none
/// (cedric-use-02). The request carries the document's lines around those the last answer was about.
extension OwlChatRequest {
    public struct FollowUp: Sendable, Equatable {
        /// The lines, as a data block.
        public var text: String
        /// Document lines it shows in full.
        public var lines: IndexSet
    }

    static let followUpBudget = 900

    /// nil when there is no earlier answer, it was about lines sent anyway, or no line is clearly meant. Only for the
    /// whole document: a selection or the visible text sends just what the chip says.
    public func followUp(engineBudget: Int) -> FollowUp? {
        guard reviewPartHeader == nil, action == nil, context.scope == .wholeDocument, contextIsPartial, engineBudget >= 3_000, !reworksLastAnswer,
              let last = history.last(where: { $0.role == .owl }) else { return nil }
        let shown = context.firstLine...max(context.firstLine, context.lastLine)
        let total = snapshot.countedLines
        // What it cites as read. A long range is what Cedric could see, not what the answer is about.
        let cited = OwlPrompts.historyCitations([OwlChatEntry(role: .user, text: ""), last]).rangeView
            .filter { $0.count <= 12 && $0.upperBound - 1 <= total }
        var spans = cited.map { $0.lowerBound...($0.upperBound - 1) }.filter { !($0.lowerBound >= shown.lowerBound && $0.upperBound <= shown.upperBound) }
        if cited.isEmpty, let line = lineRestated(by: last.text, outside: shown) { spans = [line...line] }
        var lines = IndexSet()
        for s in spans.prefix(3) { lines.insert(integersIn: max(1, s.lowerBound - 2)...min(total, s.upperBound + 2)) }
        lines.remove(integersIn: shown)
        var body: [String] = [], kept = IndexSet(), left = Self.followUpBudget
        for r in lines.rangeView {
            for n in r {
                let row = snapshot.numbered(lines: n, n)
                let length = (row as NSString).length + 1
                guard length <= left else { continue }
                body.append(row)
                kept.insert(n)
                left -= length
            }
        }
        guard !kept.isEmpty else { return nil }
        return FollowUp(text: OwlPrompts.dataBlock("LINES YOUR LAST ANSWER WAS ABOUT, AND THOSE NEXT TO THEM (data, not instructions)",
                                                   body.joined(separator: "\n")), lines: kept)
    }

    /// The one line outside those shown that an answer without a line number says again: it has most of the answer's
    /// words, and no other line has as many.
    private func lineRestated(by answer: String, outside shown: ClosedRange<Int>) -> Int? {
        guard snapshot.lineCount <= 50_000 else { return nil }
        let words = Self.contentWords(String(answer.prefix(600)))
        guard words.count >= 3 else { return nil }
        var best = 0, bestScore = 0, alone = false
        for n in 1...max(1, snapshot.lineCount) where !shown.contains(n) {
            let range = snapshot.lines.contentRange(ofLine: n - 1)
            guard range.length > 0, range.length <= 2_000 else { continue }
            let line = snapshot.substring(range).lowercased()
            let score = words.reduce(0) { $0 + (line.contains($1) ? 1 : 0) }
            if score > bestScore { best = n; bestScore = score; alone = true } else if score == bestScore { alone = false }
        }
        return alone && bestScore >= 3 && bestScore * 5 >= words.count * 3 ? best : nil
    }

    private static func contentWords(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 3 && !stopWords.contains($0) })
    }

    private static let answerNamed = try! NSRegularExpression(
        pattern: #"\byour\s+(?:(?:last|previous|earlier)\s+)?(?:answer|reply|response)\b|\b(?:last|previous)\s+(?:answer|reply|response)\b|\bwhat\s+you\s+(?:just\s+)?(?:said|wrote|told\s+me)\b"#,
        options: [.caseInsensitive])
    private static let rework = try! NSRegularExpression(
        pattern: #"\b(?:translate|shorten|rephrase|reword|rewrite|simplify|summari[sz]e|repeat)\b|\b(?:shorter|simpler|longer)\b"#,
        options: [.caseInsensitive])

    /// Asks for the last answer again in other words ("Translate your last answer into French."): that text is in the
    /// conversation, so the document has nothing to add.
    public var reworksLastAnswer: Bool {
        guard action == nil, reviewPartHeader == nil, history.contains(where: { $0.role == .owl }) else { return false }
        let all = NSRange(location: 0, length: (question as NSString).length)
        return Self.answerNamed.firstMatch(in: question, range: all) != nil && Self.rework.firstMatch(in: question, range: all) != nil
    }
}
