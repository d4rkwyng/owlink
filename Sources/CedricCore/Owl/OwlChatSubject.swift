import Foundation

/// What an Ask Cedric question was asked about, kept with the question and its answer. An Ask about a part of the
/// document (the selection or the visible text) is sent with an earlier question and answer only when that turn was
/// about text inside the same part; an Ask about the whole document has no such limit.
public enum OwlChatSubject: Sendable, Equatable {
    /// The whole document. Its text is not kept (no old copies of a big document).
    case wholeDocument
    /// A selection or the visible lines: the part's full text when it was asked, not what was left of it after
    /// trimming to the model's budget.
    case part(String)
    /// Text that was replaced since (a reload, a revert): it goes with no later request (astra-797).
    case replaced

    /// The subject of a question about `scope` of `snapshot`.
    public init(_ snapshot: OwlDocumentSnapshot, scope: OwlChatScope) {
        switch scope {
        case .wholeDocument: self = .wholeDocument
        case .selection: self = .part(snapshot.substring(snapshot.selection))
        case .visible: self = .part(snapshot.substring(snapshot.lineSpan(snapshot.visible).range))
        }
    }

    /// Whether an entry about `entry` may go with a request about this subject. For a part: only an entry about a
    /// part whose text is, character for character, inside this one; never one about the whole document, nor one
    /// that doesn't say (nil).
    public func admits(_ entry: OwlChatSubject?) -> Bool {
        guard case .part(let now) = self else { return entry != .replaced }
        guard case .part(let then)? = entry else { return false }
        if then.isEmpty { return now.isEmpty }
        return (now as NSString).range(of: then, options: .literal).location != NSNotFound
    }

    /// The entries of `history` that may go with a request about this subject. A question and what was answered to
    /// it stay or go together.
    public func admitted(_ history: [OwlChatEntry]) -> [OwlChatEntry] {
        if case .part = self {} else if !history.contains(where: { $0.subject == .replaced }) { return history }
        var out: [OwlChatEntry] = []
        var turn: [OwlChatEntry] = []
        func close() {
            if turn.allSatisfy({ ($0.role != .user && $0.role != .owl) || admits($0.subject) }) { out += turn }
            turn = []
        }
        for e in history {
            if e.role == .user { close() }
            turn.append(e)
        }
        close()
        return out
    }
}
