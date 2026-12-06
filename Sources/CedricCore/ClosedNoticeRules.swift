import Foundation

/// What a closed-tab "Save Now" notice was made for: the file the closed tab
/// had and one token per close. A tab id is not enough: reopening keeps the
/// id, and Save As can then point that same tab at another file.
public struct ClosedNoticeBinding: Equatable, Sendable {
    public let tabID: UUID
    public let path: String
    /// Fresh for every close; the notice is only good while it is still the
    /// token of that tab's latest close.
    public let token: UUID

    public init(tabID: UUID, path: String, token: UUID) {
        self.tabID = tabID
        self.path = path
        self.token = token
    }
}

public enum ClosedNoticeTarget: Equatable, Sendable {
    /// Save the open tab at this index of the `open` list.
    case saveOpenTab(index: Int)
    /// Reopen the closed tab, save it, close it again.
    case reopenClosedAndSave
    /// Do nothing: the notice no longer names what it was made for.
    case refuse
}

/// The decision (and its order) behind Save Now on a closed-tab notice. The
/// app and the tests both call it.
public enum ClosedNoticeRules {
    /// Order: a notice from an older close is refused first; then an open
    /// tab with the id must still be on the notice's file (else refused,
    /// never saved, never searched past); then the closed list, again only
    /// at the notice's file.
    public static func target(for binding: ClosedNoticeBinding, currentToken: UUID?,
                              open: [(id: UUID, path: String?)], closed: [(id: UUID, path: String?)]) -> ClosedNoticeTarget {
        guard currentToken == binding.token else { return .refuse }
        if let i = open.firstIndex(where: { $0.id == binding.tabID }) {
            return samePath(open[i].path, binding.path) ? .saveOpenTab(index: i) : .refuse
        }
        if let c = closed.first(where: { $0.id == binding.tabID }), samePath(c.path, binding.path) { return .reopenClosedAndSave }
        return .refuse
    }

    /// Quit's Save As on a closed tab (`id`, `path`: what the closed entry
    /// said when it was chosen; nil for an untitled tab): the same refusals,
    /// for an open tab that kept the id on another file or a closed entry
    /// that no longer says the same.
    public static func quitTarget(id: UUID, path: String?, open: [(id: UUID, path: String?)],
                                  closed: [(id: UUID, path: String?)]) -> ClosedNoticeTarget {
        if let i = open.firstIndex(where: { $0.id == id }) {
            return samePathOrBothNone(open[i].path, path) ? .saveOpenTab(index: i) : .refuse
        }
        if let c = closed.first(where: { $0.id == id }), samePathOrBothNone(c.path, path) { return .reopenClosedAndSave }
        return .refuse
    }

    private static func samePathOrBothNone(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, let y?): return samePath(x, y)
        default: return false
        }
    }

    private static func samePath(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        return URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
    }
}
