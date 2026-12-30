import CedricCore
import UIKit

/// The document last open in an editor or a viewer (PDF, image, Office…), reopened at launch when Settings ›
/// "Reopen files from last session" is on. One for the app (`shared`: the editor that opened
/// last wins) and one for each window (`WindowDocuments`). Kept as a security-scoped bookmark (files from other apps and
/// providers) with the path as a fallback, as `RecoveryRecord` does.
///
/// Remembered when an editor or a viewer opens a document; forgotten on a clean close
/// (the person went back to the browser). A crash, a forced quit or a
/// window going away leaves it, so the next launch opens it again.
/// With the setting off nothing is kept in the settings, which backups
/// hold: turning it off deletes the record (astra-525).
///
/// A class so it can own the security scope `resolve()` starts: it is
/// stopped on the same URL instance when that document is forgotten
/// (couldn't be opened, or closed cleanly) or another resolve replaces it.
@MainActor final class LastOpenDocument {
    static let bookmarkKey = "ios.lastOpenDocument.bookmark"
    static let pathKey = "ios.lastOpenDocument.path"

    static let shared = LastOpenDocument(defaults: .standard)

    /// Where the setting is read; the record is there too unless it is a window's.
    let defaults: UserDefaults
    private let record: any DocumentRecordStorage
    /// Starts and stops a URL's security scope (replaced by tests).
    let startAccess: (URL) -> Bool
    let stopAccess: (URL) -> Void

    /// The URL instance `resolve()` started a security scope on, if it did.
    private(set) var scopedURL: URL?

    /// The document that opened last and is still open, whatever the
    /// setting: remembered if the setting is turned on meanwhile.
    private var openURL: URL?

    init(defaults: UserDefaults, record: (any DocumentRecordStorage)? = nil,
         startAccess: @escaping (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
         stopAccess: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }) {
        self.defaults = defaults
        self.record = record ?? defaults
        self.startAccess = startAccess
        self.stopAccess = stopAccess
    }

    /// Whether launch should reopen the last document: never when launch
    /// opens a file of its own (a URL from another app, `-OwlinkOpen`).
    nonisolated static func shouldReopenAtLaunch(openingExplicitFile: Bool, reopenSetting: Bool) -> Bool {
        !openingExplicitFile && reopenSetting
    }

    var storedPath: String? { record.stored(Self.pathKey) as? String }

    func remember(_ url: URL) {
        openURL = url
        guard SessionReopenPolicy.shouldReopen(in: defaults) else { deleteRecord(); return }
        if let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            record.store(bookmark, Self.bookmarkKey)
        } else {
            record.store(nil, Self.bookmarkKey)
        }
        record.store(Self.key(url), Self.pathKey)
    }

    /// "Reopen files from last session" was changed, or is off at launch.
    func settingChanged() {
        if let openURL { remember(openURL) } else if !SessionReopenPolicy.shouldReopen(in: defaults) { deleteRecord() }
    }

    private func deleteRecord() {
        record.store(nil, Self.bookmarkKey)
        record.store(nil, Self.pathKey)
    }

    /// The open document at oldURL was renamed or moved to newURL (opus-13): the record follows
    /// it only if it is that document's, so another window's later record is left alone.
    func moved(from oldURL: URL, to newURL: URL) {
        guard (storedPath ?? openURL.map(Self.key)) == Self.key(oldURL) else { return }
        remember(newURL)
    }

    /// Forgets the record, or with `url` only if it is that document (an
    /// iPad window closing one file leaves another window's record). The
    /// scope `resolve()` started ends if it is that document's (another
    /// window's still-open document keeps its own).
    func forget(_ url: URL? = nil) {
        endAccess(url)
        if url == nil || openURL.map(Self.key) == url.map(Self.key) { openURL = nil }
        if let url, let stored = storedPath, stored != Self.key(url) { return }
        deleteRecord()
    }

    /// Stops the security scope `resolve()` started, if it is `url`'s (any
    /// with nil). Path-fallback resolves started none, so stop nothing.
    func endAccess(_ url: URL? = nil) {
        guard let scoped = scopedURL else { return }
        if let url, Self.key(url) != Self.key(scoped) { return }
        scopedURL = nil
        stopAccess(scoped)
    }

    /// The document if it is still there (with its security scope
    /// started and owned here until it is forgotten), else nil. The record
    /// is forgotten if the file is gone from its folder, and kept if the
    /// folder isn't there either (a drive that isn't connected): the next
    /// launch may find it. Ends the scope of an earlier resolve.
    func resolve() -> URL? {
        endAccess()
        guard let path = storedPath else { return nil }
        if let bookmark = record.stored(Self.bookmarkKey) as? Data {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let started = startAccess(url)
                if FileManager.default.fileExists(atPath: url.path) {
                    if started { scopedURL = url }
                    if stale { remember(url) }
                    return url
                }
                if started { stopAccess(url) }
            }
        }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        if FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) { forget() }
        return nil
    }

    nonisolated private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
}

/// Where a record is kept: the settings (the app's last document) or a window's session.
@MainActor protocol DocumentRecordStorage {
    func stored(_ key: String) -> Any?
    /// Nil removes it.
    func store(_ value: Any?, _ key: String)
}

extension UserDefaults: DocumentRecordStorage {
    func stored(_ key: String) -> Any? { object(forKey: key) }
    func store(_ value: Any?, _ key: String) {
        if let value { set(value, forKey: key) } else { removeObject(forKey: key) }
    }
}

/// A window's session keeps what is put in it for as long as the window
/// exists: over a relaunch, and while iPadOS has the window put away.
private struct SessionRecord: DocumentRecordStorage {
    let session: UISceneSession
    func stored(_ key: String) -> Any? { session.userInfo?[key] }
    func store(_ value: Any?, _ key: String) {
        guard value != nil || session.userInfo?[key] != nil else { return }
        var info = session.userInfo ?? [:]
        info[key] = value
        session.userInfo = info
    }
}

/// The document of each window (iPad), next to the app's last one
/// (`LastOpenDocument.shared`), so that every window comes back to its own:
/// after a relaunch, and when iPadOS had closed a window in the background
/// to free memory. A window is named by its session's identifier.
@MainActor enum WindowDocuments {
    /// One for each window, as each owns the security scope of its own document.
    private static var records: [String: LastOpenDocument] = [:]

    #if DEBUG
    /// Tests have no session of their own; nil lets go of it.
    static func useForTests(_ storage: (any DocumentRecordStorage)?, window: String) {
        records[window] = storage.map { LastOpenDocument(defaults: .standard, record: $0) }
    }
    #endif

    static func record(_ window: String) -> LastOpenDocument? {
        if let known = records[window] { return known }
        guard let session = OpenDocuments.session(window) else { return nil }
        return record(session)
    }

    static func record(_ session: UISceneSession) -> LastOpenDocument {
        if let known = records[session.persistentIdentifier] { return known }
        let new = LastOpenDocument(defaults: .standard, record: SessionRecord(session: session))
        records[session.persistentIdentifier] = new
        return new
    }

    static func remember(_ url: URL, in window: String) {
        LastOpenDocument.shared.remember(url)
        record(window)?.remember(url)
    }

    static func forget(_ url: URL, in window: String) {
        LastOpenDocument.shared.forget(url)
        record(window)?.forget(url)
    }

    static func moved(from old: URL, to new: URL, in window: String) {
        LastOpenDocument.shared.moved(from: old, to: new)
        record(window)?.moved(from: old, to: new)
    }

    static func settingChanged() {
        LastOpenDocument.shared.settingChanged()
        for session in UIApplication.shared.openSessions { record(session).settingChanged() }
    }

    /// Windows closed for good.
    static func discarded(_ sessions: Set<UISceneSession>) {
        // iOS 26.0 can name a window that is on screen (OpenDocuments.session).
        let connected = Set(UIApplication.shared.connectedScenes.map(\.session.persistentIdentifier))
        for session in sessions where !connected.contains(session.persistentIdentifier) { records.removeValue(forKey: session.persistentIdentifier)?.endAccess() }
    }

    /// What a window that connects reopens.
    enum Reopen: Equatable { case own, last, nothing }

    /// `isFirst`: the launch's first window (`LaunchReopenGate`). It takes the
    /// app's last document only when it has none of its own (a window from
    /// before windows kept theirs, or a new one after every window was
    /// closed) and no other window will bring that one back.
    static func reopen(own: String?, last: String?, others: [String], isFirst: Bool,
                       openingExplicitFile: Bool, setting: Bool) -> Reopen {
        guard setting, !openingExplicitFile else { return .nothing }
        if own != nil { return .own }
        return isFirst && !(last.map(others.contains) ?? false) ? .last : .nothing
    }

    /// The documents the other windows have.
    static func others(than session: UISceneSession) -> [String] {
        UIApplication.shared.openSessions.filter { $0 != session }.compactMap { record($0).storedPath }
    }
}

/// The launch's one chance to reopen the last document, taken by the first
/// window of the process whatever it opens: a launch that opens a file of
/// its own (or the setting off) means no window reopens one later.
struct LaunchReopenGate {
    private(set) var considered = false

    /// Whether this window reopens the last document. Marks the launch
    /// considered on the first call; later calls are always false.
    mutating func consider(openingExplicitFile: Bool, reopenSetting: Bool) -> Bool {
        guard !considered else { return false }
        considered = true
        return LastOpenDocument.shouldReopenAtLaunch(openingExplicitFile: openingExplicitFile, reopenSetting: reopenSetting)
    }
}
