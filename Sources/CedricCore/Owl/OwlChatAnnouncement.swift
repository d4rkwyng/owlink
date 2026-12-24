import Foundation

/// What VoiceOver says when Ask Cedric is done: the answer, or why there is none (astra-720).
public enum OwlChatAnnouncement {
    /// Longer answers are read in the panel, at the listener's own pace.
    public static let limit = 600

    public static func text(_ answer: String, proposals: Int) -> String {
        var out = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.count > limit {
            let head = out.prefix(limit)
            let cut = head.lastIndex(where: \.isWhitespace) ?? head.endIndex
            out = String(head[..<cut]) + "… " + String(localized: "The rest is in Ask Cedric.")
        }
        guard proposals > 0 else { return out }
        let cards = proposals == 1 ? String(localized: "1 proposed edit.") : String(localized: "\(proposals) proposed edits.")
        return out.isEmpty ? cards : out + " " + cards
    }
}
