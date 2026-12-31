import Foundation
import WebKit
import UniformTypeIdentifiers
import CedricCore

/// Serves the preview's `cedric-doc:` URLs from disk, in the app's own
/// process (which holds the security-scoped access to the document and any
/// folder the person granted): the document's folder, a site-root path
/// (`/images/x.webp`) found by `PreviewRoot`, and the Obsidian vault for
/// `![[embeds]]`. When page scripts run, only images, fonts and CSS are served.
@MainActor
final class PreviewFiles: NSObject, WKURLSchemeHandler {
    var folder: URL?
    var openedRoot: URL?
    var vaultRoot: URL?
    var vault: WikiVault?
    var scriptOn = false
    /// The rendered page, served at `pageURL` so the document's origin is
    /// `cedric-doc` (see `PreviewScheme`). Nil until a preview has rendered.
    var pageHTML: String?
    var pageURL: URL?
    private var stopped: Set<ObjectIdentifier> = []
    /// Links to these open in Owlink.
    static let notes: Set<String> = ["md", "markdown", "mdown", "mkd", "txt"]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        stopped.remove(id)
        guard let url = task.request.url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        // The page itself, not a file: generated HTML, already in hand.
        if let pageURL, let pageHTML, PreviewScheme.isPageRequest(url, page: pageURL) {
            guard !stopped.contains(id) else { stopped.remove(id); return }
            let data = Data(pageHTML.utf8)
            task.didReceive(Self.response(url: url, data: data, mime: PreviewScheme.htmlMIME))
            task.didReceive(data)
            task.didFinish()
            return
        }
        guard let folder else {
            task.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        // Resolving can walk the vault (a bare-name image), so it runs off
        // the main thread with the roots captured now; only the task calls
        // and `stopped` stay on main.
        let openedRoot = openedRoot, vaultRoot = vaultRoot, vault = vault, scriptOn = scriptOn
        let box = PreviewTaskBox(task)
        DispatchQueue.global(qos: .userInitiated).async {
            let found = PreviewFolder.approved(for: url, in: folder, openedRoot: openedRoot, vaultRoot: vaultRoot, scriptOn: scriptOn, vault: vault)
            let file = found?.file
            let data = found.flatMap { PreviewRead.data(opening: $0.file, inside: $0.root, scriptOn: scriptOn) }
            let ext = file?.pathExtension ?? ""
            let mime = PreviewScheme.mimeType(forExtension: ext)
                ?? UTType(filenameExtension: ext)?.preferredMIMEType
                ?? "application/octet-stream"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let task = box.task
                    guard !self.stopped.contains(id) else { self.stopped.remove(id); return }
                    guard file != nil else { task.didFailWithError(URLError(.noPermissionsToReadFile)); return }
                    guard let data else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
                    task.didReceive(Self.response(url: url, data: data, mime: mime))
                    task.didReceive(data)
                    task.didFinish()
                }
            }
        }
    }

    /// An HTTP response. A plain `URLResponse` has no status, and iOS
    /// WebKit then does not paint the image.
    private static func response(url: URL, data: Data, mime: String) -> URLResponse {
        let fields = PreviewScheme.responseFields(mimeType: mime, byteCount: data.count)
        let headers = [
            "Content-Type": fields.mimeType,
            "Content-Length": String(fields.contentLength),
            "Cache-Control": fields.cacheControl,
        ]
        return HTTPURLResponse(url: url, statusCode: fields.status, httpVersion: "HTTP/1.1", headerFields: headers)
            ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }

    func file(for url: URL) -> URL? {
        guard let folder else { return nil }
        return PreviewFolder.file(for: url, in: folder, openedRoot: openedRoot, vaultRoot: vaultRoot, scriptOn: false, vault: vault)
    }

    struct LinkScope: Sendable {
        let folder: URL?
        let openedRoot: URL?
        let vaultRoot: URL?

        /// Resolves a clicked link within the same roots as the preview.
        func linkTarget(_ url: URL) -> URL? {
            guard let folder else { return nil }
            return PreviewFolder.linkTarget(url, folder: folder, openedRoot: openedRoot, vaultRoot: vaultRoot)
        }

        /// The root a resolved link may open in.
        func linkFolder(_ file: URL) -> URL? {
            let path = file.standardizedFileURL.path
            for root in [vaultRoot, openedRoot, folder].compactMap({ $0 }) {
                let r = root.standardizedFileURL.path
                if path.hasPrefix(r.hasSuffix("/") ? r : r + "/") { return root }
            }
            return folder
        }
    }
}

private final class PreviewTaskBox: @unchecked Sendable {
    let task: any WKURLSchemeTask
    init(_ task: any WKURLSchemeTask) { self.task = task }
}

/// Folders the person let the preview read (from the "Open the folder"
/// hint, and the Backlinks and Insert Image folder pickers), kept as
/// bookmarks so the grant outlives the launch. A folder covers every
/// document inside it. Each resolved path is stored once, and its security
/// scope is started once while its bookmark is kept: a start that failed is
/// not remembered (the next `add` tries again), and a folder whose bookmark
/// falls out of the kept list (`maxKept`) has its access stopped.
@MainActor
final class PreviewFolderGrants {
    static let shared = PreviewFolderGrants()
    private static let key = "previewFolderGrants"
    /// Bookmarks kept (the oldest dropped first).
    static let maxKept = 20
    private var open: [URL] = []
    private var loaded = false
    /// One start and one bookmark per resolved path (see PreviewGrantSet).
    private var grants = PreviewGrantSet()
    /// The URL each started scope was started on (stopped on the same one).
    private var startedURLs: [String: URL] = [:]
    /// Each kept folder as it was when granted, by the URL kept in `open`:
    /// where it was then (symbolic links resolved) and its device and
    /// inode. What is opened beneath it must still be that folder.
    private var recorded: [URL: Grant] = [:]

    /// A granted folder as the registry keeps it.
    struct Grant: Sendable, Equatable {
        /// As granted (standardized, not resolved): what documents' paths
        /// are matched against.
        var url: URL
        /// Where it was when granted, symbolic links resolved: what is opened.
        var resolved: URL
        /// Its device and inode then (nil if it couldn't be looked at).
        var id: Beneath.FileID?
    }
    /// Where the bookmarks are kept (tests: a suite of their own).
    private let defaults: UserDefaults

    init(defaults: UserDefaults = AppSettings.defaults) {
        self.defaults = defaults
    }

    /// The granted folder holding `folder` (the nearest), access started.
    func root(for folder: URL) -> URL? {
        loadIfNeeded()
        let path = folder.standardizedFileURL.path + "/"
        return open.filter { path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") }
            .max { $0.path.count < $1.path.count }
    }

    /// The granted folder holding `folder` (the nearest) as it was granted.
    /// Nothing is resolved again: a folder swapped in since doesn't
    /// change what this says.
    func grant(for folder: URL) -> Grant? {
        root(for: folder).flatMap { recorded[$0] }
    }

    /// Keeps `url` as a grant. False when Owlink still can't read it (its
    /// security scope didn't start and it isn't readable without one).
    @discardableResult
    func add(_ url: URL) -> Bool {
        loadIfNeeded()
        let path = PreviewGrantSet.resolvedPath(url)
        letGoIfReplaced(path)
        // Bookmarks that fell out are let go once `apply` is done with
        // `grants` (forgetting changes it too).
        var dropped: [String] = []
        grants.apply(url, start: { self.start($0) }, store: { url in
            guard let out = self.storeBookmark(url) else { return false }
            dropped = out
            return true
        })
        for old in dropped { forget(old) }
        guard grants.started.contains(path) || FileManager.default.isReadableFile(atPath: url.path) else { return false }
        adopt(url)
        return true
    }

    /// The folder at `path` was deleted and made again since it was granted, and is now chosen again: the old grant
    /// and its bookmark go. The old folder's identity stayed, and nothing in the new one could be opened (astra-147).
    private func letGoIfReplaced(_ path: String) {
        guard let old = recorded.values.first(where: { $0.resolved.standardizedFileURL.path == path })?.id,
              let now = Beneath.FileID(path: path, followLast: false), now != old else { return }
        forget(path)
        defaults.set(savedBookmarks.filter { data in
            var stale = false
            guard let kept = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return true }
            return PreviewGrantSet.resolvedPath(kept) != path
        }, forKey: Self.key)
    }

    private func start(_ url: URL) -> Bool {
        guard url.startAccessingSecurityScopedResource() else { return false }
        startedURLs[PreviewGrantSet.resolvedPath(url)] = url
        return true
    }

    /// Keeps `url` if its resolved path is not already open.
    private func adopt(_ url: URL) {
        let path = PreviewGrantSet.resolvedPath(url)
        guard !open.contains(where: { PreviewGrantSet.resolvedPath($0) == path }) else { return }
        let kept = url.standardizedFileURL
        open.append(kept)
        recorded[kept] = Grant(url: kept, resolved: URL(fileURLWithPath: path, isDirectory: true),
                               id: Beneath.FileID(path: path, followLast: false))
    }

    /// Appends one bookmark, unless the same resolved path is already stored.
    /// The caller (`PreviewGrantSet`) has already decided it is new. Past
    /// `maxKept`, the oldest bookmarks are dropped: their resolved paths
    /// are returned, for the caller to let go (nil: nothing stored).
    private func storeBookmark(_ url: URL) -> [String]? {
        guard let b = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return nil }
        var saved = savedBookmarks
        saved.append(b)
        let dropped = saved.dropLast(Self.maxKept)
        defaults.set(Array(saved.suffix(Self.maxKept)), forKey: Self.key)
        guard !dropped.isEmpty else { return [] }
        func path(_ data: Data) -> String? {
            var stale = false
            return (try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)).map(PreviewGrantSet.resolvedPath)
        }
        // A folder renamed and granted again has two bookmarks that lead to it: it stays while either is kept
        // (astra-425).
        let out = dropped.compactMap(path).filter { $0 != PreviewGrantSet.resolvedPath(url) }
        guard !out.isEmpty else { return [] }
        let kept = Set(saved.suffix(Self.maxKept).compactMap(path))
        return out.filter { !kept.contains($0) }
    }

    /// Tests: the kept URLs, and those with a recorded grant.
    var keptForTests: (open: [URL], recorded: [URL]) { (open, Array(recorded.keys)) }

    /// `path`'s grant is no longer kept: not offered again, its access stopped.
    /// (Internal for tests.)
    func forget(_ path: String) {
        if grants.forget(path), let url = startedURLs.removeValue(forKey: path) {
            url.stopAccessingSecurityScopedResource()
        }
        // The same kept grants leave both lists: those that led to `path`
        // when granted, or lead there now.
        let gone = Set(open.filter { recorded[$0]?.resolved.path == path || PreviewGrantSet.resolvedPath($0) == path })
        open.removeAll { gone.contains($0) }
        for url in gone { recorded[url] = nil }
    }

    private var savedBookmarks: [Data] {
        (defaults.array(forKey: Self.key) as? [Data]) ?? []
    }

    /// Bookmarks that led nowhere when last tried (a drive or a Files provider away), and when that was:
    /// tried again after `retryAfter`, not only at the next launch (astra-224).
    private var unresolved: [Data] = []
    private var lastTry: TimeInterval = 0
    /// Resolving can be slow for a folder that is away, so not at every question.
    static let retryAfter: TimeInterval = 10
    /// Seconds that only go forward (tests: their own).
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private func loadIfNeeded() {
        if !loaded {
            loaded = true
            load(only: nil)
        } else if !unresolved.isEmpty, uptime() - lastTry >= Self.retryAfter {
            load(only: Set(unresolved))
        }
    }

    /// Opens the kept bookmarks, or only those in `only`; the others stay as they are.
    private func load(only: Set<Data>?) {
        lastTry = uptime()
        unresolved = []
        var kept: [Data] = []
        var changed = false
        for data in savedBookmarks {
            if let only, !only.contains(data) {
                kept.append(data)
                continue
            }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
                kept.append(data)
                unresolved.append(data)
                continue
            }
            let count = grants.stored.count
            grants.apply(url, start: { self.start($0) }, store: { _ in true })
            let path = PreviewGrantSet.resolvedPath(url)
            if grants.started.contains(path) || FileManager.default.isReadableFile(atPath: url.path) { adopt(url) }
            if grants.stored.count == count {
                changed = true
            } else {
                kept.append(data)
            }
        }
        if changed { defaults.set(kept, forKey: Self.key) }
    }
}
