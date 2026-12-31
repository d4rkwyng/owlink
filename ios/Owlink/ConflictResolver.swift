import UIKit
import CedricCore

/// An iCloud conflict on an open document (its state has `.inConflict`).
///
/// Nothing is resolved until every version's bytes, and any unsaved text,
/// are copied to the app's private store (`SaveSafetyStores.copies`).
/// Then the person chooses Keep This / Keep Other / Keep Both, and the
/// choice runs in Apple's documented order: replace the file with the
/// chosen version, remove the other versions, mark the conflict versions
/// resolved (Document-Based App Programming Guide for iOS, "Resolving
/// Document Version Conflicts"). Reads and writes are coordinated, with
/// the document as the presenter so it isn't asked to step aside for
/// itself, off the main thread.
@MainActor final class ConflictResolver {
    enum Failure: LocalizedError {
        case noCopy(String)
        case copyBeside(String)
        case resolve(String)
        /// Another conflict version arrived after the chooser was built.
        case versionsChanged
        var errorDescription: String? {
            switch self {
            case .noCopy(let why):
                return String(localized: "Owlink couldn’t make a safety copy of every version (\(why)), so it left the conflict as it is. Nothing was removed.")
            case .copyBeside(let why):
                return String(localized: "Owlink couldn’t save the other version beside the file (\(why)). Nothing was removed.")
            case .resolve(let why):
                return String(localized: "Owlink couldn’t finish resolving the conflict (\(why)). Copies of every version are kept.")
            case .versionsChanged:
                return String(localized: "Another version of the file arrived while you were choosing. Nothing was removed; Owlink is asking again with every version.")
            }
        }
    }

    struct Versions {
        var current: NSFileVersion?
        /// Unresolved conflict versions, newest first.
        var others: [NSFileVersion]
    }

    private let document: TextDocument
    /// The unresolved conflict versions at `url` now (the file URLs of the versions).
    var currentOthers: (URL) -> [URL] = { url in
        (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).map(\.url)
    }
    /// Removes other versions at `url`. Always called inside a coordinated write (astra-692).
    var removeOtherVersions: (URL) throws -> Void = { url in
        try NSFileVersion.removeOtherVersionsOfItem(at: url)
    }
    private let queue = DispatchQueue(label: "app.owlink.conflict", qos: .userInitiated)
    /// Keep Both that failed part way: the versions already saved beside the
    /// file (the version's path, the copy's name), so trying again doesn't
    /// save them twice (astra-305).
    private var savedBeside: [String: String] = [:]

    init(document: TextDocument) { self.document = document }

    func versions() -> Versions {
        let url = document.fileURL
        let others = (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [])
            .sorted { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }
        return Versions(current: NSFileVersion.currentVersionOfItem(at: url), others: others)
    }

    /// Copies every version's bytes, and the unsaved text if any, then
    /// calls back on the main queue (nil: all copied).
    func backUp(_ v: Versions, unsavedText: String?, done: @escaping (Failure?) -> Void) {
        let doc = document
        let path = doc.recoveryPath, name = doc.displayName, url = doc.fileURL
        let encoding = doc.encoding, lineEnding = doc.lineEnding
        let breaks = doc.mixedLineEndings ? doc.currentLineBreaks : nil
        let others = v.others.map { ($0.url, $0.modificationDate, $0.localizedNameOfSavingComputer) }
        let currentDate = v.current?.modificationDate, currentDevice = v.current?.localizedNameOfSavingComputer
        let store = SaveSafetyStores.copies
        queue.async {
            var failure: Failure?
            do {
                // This device's version: the file itself, read coordinated.
                var readError: NSError?
                var current: Data?
                var inner: Error?
                NSFileCoordinator(filePresenter: doc).coordinate(readingItemAt: url, options: [], error: &readError) { u in
                    do { current = try store.bytes(of: u) } catch { inner = error }
                }
                if let e = readError ?? inner { throw e }
                try store.keep(current ?? Data(), as: SafetyCopy(documentPath: path, displayName: name, kind: .conflictVersion,
                                                                 sourceDate: currentDate, device: currentDevice))
                for (u, date, device) in others {
                    let data = try store.bytes(of: u)
                    try store.keep(data, as: SafetyCopy(documentPath: path, displayName: name, kind: .conflictVersion,
                                                        sourceDate: date, device: device))
                }
                if let unsavedText {
                    // Each line of a mixed file with its own ending, as DocumentCopies.keepUnsaved.
                    let enc = TextCodec.encodeDocument(unsavedText, encoding: encoding, lineEnding: lineEnding, lineBreaks: breaks)
                    let bytes = enc ?? TextCodec.encodeDocument(unsavedText, encoding: .utf8, lineEnding: lineEnding, lineBreaks: breaks)
                    try store.keep(bytes ?? Data(unsavedText.utf8),
                                   as: SafetyCopy(documentPath: path, displayName: name, kind: .unsavedText,
                                                  encoding: enc == nil ? .utf8 : encoding))
                }
            } catch {
                failure = .noCopy(error.localizedDescription)
            }
            DispatchQueue.main.async { done(failure) }
        }
    }

    /// Runs the choice's steps; calls back on the main queue with the name
    /// of the copy saved beside the file (Keep Both) or the failure.
    func resolve(_ choice: ConflictResolution.Choice, _ v: Versions, done: @escaping (Result<String?, Failure>) -> Void) {
        let doc = document
        let url = doc.fileURL
        let known = Set(v.others.map { $0.url.standardizedFileURL.path })
        let currentOthers = self.currentOthers
        let removeOtherVersions = self.removeOtherVersions
        let savedBefore = savedBeside
        /// Versions that arrived after the chooser was built: they were not copied.
        func arrived(at target: URL) -> Bool {
            currentOthers(target).contains { !known.contains($0.standardizedFileURL.path) }
        }
        queue.async {
            var savedName: String?
            var saved = savedBefore
            func finish(_ result: Result<String?, Failure>) {
                DispatchQueue.main.async { [saved] in
                    self.savedBeside = saved
                    done(result)
                }
            }
            do {
                if arrived(at: url) { throw Failure.versionsChanged }
                for step in ConflictResolution.steps(for: choice) {
                    switch step {
                    case .copyAllVersions, .reload:
                        break // done before (backUp) and after (by the editor)
                    case .saveOthersAsCopies:
                        do {
                            savedName = try Self.saveOthers(v.others.map { ($0.url, $0.modificationDate ?? Date()) },
                                                            beside: url, saved: &saved, presenter: doc)
                        } catch {
                            throw Failure.copyBeside(error.localizedDescription)
                        }
                    case .replaceWithOther:
                        guard let other = v.others.first else { break }
                        var coordError: NSError?
                        var inner: Error?
                        NSFileCoordinator(filePresenter: doc).coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
                            if arrived(at: u) { inner = Failure.versionsChanged; return }
                            do { _ = try other.replaceItem(at: u, options: []) } catch { inner = error }
                        }
                        if let f = inner as? Failure { throw f }
                        if let e = coordError ?? inner { throw Failure.resolve(e.localizedDescription) }
                    case .removeOtherVersions:
                        // Check for late versions and remove other versions inside one coordinated write
                        // (NSFileVersion.h): no version can arrive between checking and removing (astra-692).
                        var coordError: NSError?
                        var inner: Error?
                        NSFileCoordinator(filePresenter: doc).coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
                            if arrived(at: u) { inner = Failure.versionsChanged; return }
                            do { try removeOtherVersions(u) } catch { inner = error }
                        }
                        if let f = inner as? Failure { throw f }
                        if let e = coordError ?? inner { throw Failure.resolve(e.localizedDescription) }
                    case .markResolved:
                        // Only mark the versions that were backed up and shown (never a version that arrived after).
                        for o in v.others { o.isResolved = true }
                        for o in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
                            where known.contains(o.url.standardizedFileURL.path) {
                            o.isResolved = true
                        }
                    }
                }
                finish(.success(savedName))
            } catch let f as Failure {
                finish(.failure(f))
            } catch {
                finish(.failure(.resolve(error.localizedDescription)))
            }
        }
    }

    /// Saves each version beside the file, but not one `saved` says was
    /// saved before while that copy is still there with the same bytes.
    /// The last one's name.
    nonisolated static func saveOthers(_ others: [(url: URL, date: Date)], beside url: URL, saved: inout [String: String],
                                       presenter: NSFilePresenter) throws -> String? {
        var last: String?
        for other in others {
            let data = try Data(contentsOf: other.url)
            let key = other.url.standardizedFileURL.path
            if let name = saved[key], (try? Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(name))) == data {
                last = name
                continue
            }
            let name = try saveBeside(url, data: data, date: other.date, presenter: presenter)
            saved[key] = name
            last = name
        }
        return last
    }

    /// Writes `data` as "<name> (conflict <date>).<ext>" in the file's folder.
    nonisolated private static func saveBeside(_ url: URL, data: Data, date: Date, presenter: NSFilePresenter) throws -> String {
        let dir = url.deletingLastPathComponent()
        let name = ConflictResolution.copyName(for: url.lastPathComponent, date: date) {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
        let dest = dir.appendingPathComponent(name)
        var coordError: NSError?
        var inner: Error?
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: dest, options: .forReplacing, error: &coordError) { u in
            do { try data.write(to: u, options: .withoutOverwriting) } catch { inner = error }
        }
        if let e = coordError ?? inner { throw e }
        return name
    }

    /// Keep This / Keep Other / Keep Both, with when and where each was saved.
    static func chooser(name: String, _ v: Versions, note: String? = nil,
                        choose: @escaping (ConflictResolution.Choice) -> Void) -> UIAlertController {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        func line(_ label: String, _ ver: NSFileVersion?) -> String {
            var s = label
            if let d = ver?.modificationDate { s += ": " + String(localized: "saved \(f.string(from: d))") }
            if let dev = ver?.localizedNameOfSavingComputer { s += " " + String(localized: "on \(dev)") }
            return s
        }
        var lines = [line(String(localized: "This version"), v.current), line(String(localized: "Other version"), v.others.first)]
        if v.others.count > 1 { lines.append(String(localized: "\(v.others.count - 1) more other versions are kept as copies too.")) }
        lines.append(String(localized: "Every version is already copied: Restore Previous Version in the menu has them for 7 days."))
        if let note { lines.insert(note, at: 0) }
        let a = UIAlertController(title: String(localized: "\(name) was changed on another device too"),
                                  message: lines.joined(separator: "\n"), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: String(localized: "Keep This Version"), style: .default) { _ in choose(.keepThis) })
        a.addAction(UIAlertAction(title: String(localized: "Keep Other Version"), style: .default) { _ in choose(.keepOther) })
        a.addAction(UIAlertAction(title: String(localized: "Keep Both"), style: .default) { _ in choose(.keepBoth) })
        a.preferredAction = a.actions.last
        return a
    }
}
