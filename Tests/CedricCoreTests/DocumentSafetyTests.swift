import Foundation
import Testing
@testable import CedricCore

/// The iOS app's document safety: copies kept before anything could
/// replace a file's bytes, iCloud conflict choices, and the editor's
/// read-only gate.
@Suite struct DocumentSafetyTests {
    let fm = FileManager.default

    func temp() throws -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory() + "owlink-doc-safety-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // MARK: Safety copies

    @Test func safetyCopyKeepsBytesAndRecordPrivately() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t.appendingPathComponent("Copies"))
        let bytes = Data([0xFF, 0xFE, 0x61, 0x00])
        let c = try store.keep(bytes, as: SafetyCopy(documentPath: "/d/a.txt", displayName: "a.txt", kind: .conflictVersion,
                                                     device: "iPad"))
        #expect(c.byteCount == 4)
        #expect(store.data(for: c) == bytes)
        #expect(store.copies(forDocumentPath: "/d/a.txt") == [c])
        #expect(store.copies(forDocumentPath: "/d/b.txt").isEmpty)
        let mode = (try fm.attributesOfItem(atPath: store.dataURL(id: c.id).path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        #expect(try store.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func safetyCopyRefusesOverCapSoCallersStop() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t, maxBytes: 3)
        // A file over the cap isn't read into memory first.
        let file = t.appendingPathComponent("four.txt")
        try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
        try Data("four".utf8).write(to: file)
        #expect(throws: SafetyCopyStore.KeepError.tooLarge(bytes: 4)) { try store.bytes(of: file) }
        try Data("abc".utf8).write(to: file)
        #expect(try store.bytes(of: file) == Data("abc".utf8))
        try FileManager.default.removeItem(at: file)
        #expect(throws: SafetyCopyStore.KeepError.tooLarge(bytes: 4)) {
            try store.keep(Data([1, 2, 3, 4]), as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original))
        }
        #expect(store.all().isEmpty)
    }

    @Test func safetyCopiesNewestFirstAndPrunedAfterSevenDays() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        let now = Date()
        let old = try store.keep(Data("old".utf8), as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original,
                                                                  savedAt: now.addingTimeInterval(-8 * 86_400)))
        let mid = try store.keep(Data("mid".utf8), as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original,
                                                                  savedAt: now.addingTimeInterval(-6 * 86_400)))
        let new = try store.keep(Data("new".utf8), as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .unsavedText,
                                                                  savedAt: now))
        #expect(store.all().map(\.id) == [new.id, mid.id, old.id])
        store.prune(now: now)
        #expect(store.all().map(\.id) == [new.id, mid.id])
        #expect(!fm.fileExists(atPath: store.dataURL(id: old.id).path))
    }

    @Test func pruneRemovesHalfWrittenCopies() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        let c = try store.keep(Data("x".utf8), as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original))
        try fm.removeItem(at: store.recordURL(id: c.id))
        try Data("orphan record".utf8).write(to: store.recordURL(id: "orphan"))
        #expect(store.all().isEmpty)
        // opus-29: just written, so its record may be on the way (the launch prune runs beside a first save).
        store.prune()
        #expect(fm.fileExists(atPath: store.dataURL(id: c.id).path))
        store.prune(now: Date().addingTimeInterval(2 * 3600))
        #expect(!fm.fileExists(atPath: store.dataURL(id: c.id).path))
        #expect(!fm.fileExists(atPath: store.recordURL(id: "orphan").path))
    }

    @Test func saveHistoryKeepsNewestTenOnlyForTheRequestedDocumentAndKind() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        let start = Date(timeIntervalSince1970: 1_000)
        var originals: [SafetyCopy] = []
        for i in 0..<12 {
            originals.append(try store.keep(Data("\(i)".utf8),
                                            as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original,
                                                           savedAt: start.addingTimeInterval(Double(i)))))
        }
        var others: [SafetyCopy] = []
        for kind in [SafetyCopy.Kind.conflictVersion, .unsavedText, .externalVersion] {
            others.append(try store.keep(Data("other".utf8),
                                         as: SafetyCopy(documentPath: "/a", displayName: "a", kind: kind, savedAt: start)))
        }
        let otherDocument = try store.keep(Data("b".utf8),
                                           as: SafetyCopy(documentPath: "/b", displayName: "b", kind: .original, savedAt: start))
        store.pruneSaveHistory(forDocumentPath: "/a")
        #expect(store.copies(forDocumentPath: "/a").filter { $0.kind == .original }.map(\.id)
                == originals.suffix(10).reversed().map(\.id))
        for copy in originals.prefix(2) {
            #expect(store.data(for: copy) == nil)
            #expect(!fm.fileExists(atPath: store.recordURL(id: copy.id).path))
        }
        for copy in others + [otherDocument] {
            #expect(store.data(for: copy) != nil)
            #expect(store.all().contains(copy))
        }
    }

    @Test func saveHistoryBreaksDateTiesDeterministically() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        let date = Date(timeIntervalSince1970: 1_000)
        for id in ["c", "a", "b"] {
            try store.keep(Data(id.utf8), as: SafetyCopy(id: id, documentPath: "/a", displayName: "a",
                                                        kind: .original, savedAt: date))
        }
        store.pruneSaveHistory(forDocumentPath: "/a", limit: 2)
        #expect(store.copies(forDocumentPath: "/a").map(\.id) == ["a", "b"])
        store.pruneSaveHistory(forDocumentPath: "/a", limit: 0)
        #expect(store.copies(forDocumentPath: "/a").isEmpty)
    }

    @Test func saveHistoryDeduplicatesOnlyAgainstTheNewestBytes() {
        let bytes = Data("a".utf8)
        #expect(!SaveHistory.shouldKeep(bytesOnDisk: nil, newestKept: nil))
        #expect(!SaveHistory.shouldKeep(bytesOnDisk: nil, newestKept: bytes))
        #expect(!SaveHistory.shouldKeep(bytesOnDisk: bytes, newestKept: bytes))
        #expect(SaveHistory.shouldKeep(bytesOnDisk: bytes, newestKept: Data("b".utf8)))
        #expect(SaveHistory.shouldKeep(bytesOnDisk: bytes, newestKept: nil))
    }

    @Test func saveHistoryPreservesOnlyTheNewestExtraPin() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        var copies: [SafetyCopy] = []
        for i in 0..<13 {
            copies.append(try store.keep(Data("\(i)".utf8),
                                         as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original,
                                                        savedAt: Date(timeIntervalSince1970: Double(i)),
                                                        pinned: i < 2 ? true : nil)))
        }
        store.pruneSaveHistory(forDocumentPath: "/a")
        #expect(store.copies(forDocumentPath: "/a").map(\.id) == copies.suffix(10).reversed().map(\.id) + [copies[1].id])
        #expect(store.data(for: copies[0]) == nil)
        #expect(store.data(for: copies[1]) != nil)
        store.pruneSaveHistory(forDocumentPath: "/a", limit: 0)
        #expect(store.copies(forDocumentPath: "/a").map(\.id) == [copies[1].id])
    }

    @Test func olderCopyRecordsDecodeWithoutPinnedAndCanBePinned() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        let copy = try store.keep(Data("old".utf8), as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original))
        let record = try Data(contentsOf: store.recordURL(id: copy.id))
        let plist = try #require(PropertyListSerialization.propertyList(from: record, format: nil) as? [String: Any])
        #expect(plist["pinned"] == nil)
        #expect(try PropertyListDecoder().decode(SafetyCopy.self, from: record).pinned == nil)
        try store.pin(copy)
        let pinned = try #require(store.copies(forDocumentPath: "/a").first)
        #expect(pinned.pinned == true)
        #expect(pinned.savedAt == copy.savedAt)
        #expect(store.data(for: pinned) == Data("old".utf8))
    }

    @Test func saveHistoryDoesNotAddAnExtraCopyWhenPinIsAlreadyRecent() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        var copies: [SafetyCopy] = []
        for i in 0..<4 {
            copies.append(try store.keep(Data("\(i)".utf8),
                                         as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .original,
                                                        savedAt: Date(timeIntervalSince1970: Double(i)),
                                                        pinned: i == 2 ? true : nil)))
        }
        store.pruneSaveHistory(forDocumentPath: "/a", limit: 2)
        #expect(store.copies(forDocumentPath: "/a").map(\.id) == [copies[3].id, copies[2].id])
    }

    @Test func saveHistoryBudgetRemovesOldestEligibleAcrossDocuments() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        func keep(_ path: String, _ date: Double, pinned: Bool? = nil, kind: SafetyCopy.Kind = .original) throws -> SafetyCopy {
            try store.keep(Data(repeating: 1, count: 4),
                           as: SafetyCopy(documentPath: path, displayName: path, kind: kind,
                                          savedAt: Date(timeIntervalSince1970: date), pinned: pinned))
        }
        let pin = try keep("/a", 1, pinned: true)
        let aOld = try keep("/a", 2)
        let bOld = try keep("/b", 3)
        let aNew = try keep("/a", 4)
        let bNew = try keep("/b", 5)
        let other = try keep("/a", 0, kind: .externalVersion)
        store.pruneSaveHistoryBudget(bytes: 16)
        #expect(store.data(for: aOld) == nil)
        #expect(store.data(for: bOld) != nil)
        #expect(store.data(for: pin) != nil)
        #expect(store.data(for: aNew) != nil && store.data(for: bNew) != nil)
        #expect(store.data(for: other) != nil)
        store.pruneSaveHistoryBudget(bytes: 0)
        #expect(store.data(for: bOld) == nil)
        #expect(store.data(for: pin) != nil)
        #expect(store.data(for: aNew) != nil && store.data(for: bNew) != nil)
        #expect(store.data(for: other) != nil)
    }

    @Test func autosaveHistoryThinsRecentDistinctSaves() {
        let now = Date(timeIntervalSince1970: 1_000)
        let data = Data("new".utf8), old = Data("old".utf8)
        #expect(SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: old, isAutosave: false,
                                       newestSavedAt: now, now: now, firstSinceRead: false))
        #expect(!SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: old, isAutosave: true,
                                        newestSavedAt: now.addingTimeInterval(-59), now: now, firstSinceRead: false))
        #expect(SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: old, isAutosave: true,
                                       newestSavedAt: now.addingTimeInterval(-60), now: now, firstSinceRead: false))
        #expect(SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: old, isAutosave: true,
                                       newestSavedAt: now, now: now, firstSinceRead: true))
        #expect(SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: nil, isAutosave: true,
                                       newestSavedAt: nil, now: now, firstSinceRead: false))
        #expect(!SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: data, isAutosave: true,
                                        newestSavedAt: nil, now: now, firstSinceRead: true))
        #expect(!SaveHistory.shouldKeep(bytesOnDisk: nil, newestKept: nil, isAutosave: false,
                                        newestSavedAt: nil, now: now, firstSinceRead: true))
        #expect(!SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: old, isAutosave: true,
                                        newestSavedAt: now.addingTimeInterval(1), now: now, firstSinceRead: false))
        #expect(SaveHistory.shouldKeep(bytesOnDisk: data, newestKept: old, isAutosave: true,
                                       newestSavedAt: now.addingTimeInterval(-5), now: now, firstSinceRead: false,
                                       minAutosaveInterval: 5))
    }

    // MARK: Conflicts

    @Test func conflictStepsCopyFirstAndFollowApplesOrder() {
        for choice in [ConflictResolution.Choice.keepThis, .keepOther, .keepBoth] {
            let s = ConflictResolution.steps(for: choice)
            #expect(s.first == .copyAllVersions)
            // Replace (when any), then remove, then resolved.
            let remove = s.firstIndex(of: .removeOtherVersions)!, resolved = s.firstIndex(of: .markResolved)!
            #expect(remove < resolved)
            if let replace = s.firstIndex(of: .replaceWithOther) { #expect(replace < remove) }
            if let copies = s.firstIndex(of: .saveOthersAsCopies) { #expect(copies < remove) }
        }
        #expect(ConflictResolution.steps(for: .keepThis) == [.copyAllVersions, .removeOtherVersions, .markResolved])
        #expect(ConflictResolution.steps(for: .keepOther).contains(.replaceWithOther))
        #expect(ConflictResolution.steps(for: .keepOther).last == .reload)
        #expect(!ConflictResolution.steps(for: .keepBoth).contains(.replaceWithOther))
        #expect(ConflictResolution.steps(for: .keepBoth).contains(.saveOthersAsCopies))
    }

    /// astra-107 (R2): the step list only says a reload comes last. What the
    /// user is told must follow the reload's real result: "Kept the other
    /// version" is only true when the document actually reloaded it.
    @Test func theOtherVersionIsReportedKeptOnlyWhenTheReloadWorked() {
        #expect(ConflictResolution.outcome(for: .keepOther, reloaded: true) == .keptOther)
        #expect(ConflictResolution.outcome(for: .keepOther, reloaded: false) == .reloadFailed)
        // Choices without a reload step don't depend on it.
        for reloaded in [true, false] {
            #expect(ConflictResolution.outcome(for: .keepThis, reloaded: reloaded) == .keptThis)
            #expect(ConflictResolution.outcome(for: .keepBoth, reloaded: reloaded) == .keptBoth)
        }
        #expect(ConflictResolution.useTheirsOutcome(reloaded: true) == .showingOther)
        #expect(ConflictResolution.useTheirsOutcome(reloaded: false) == .reloadFailed)
    }

    @Test func conflictCopyNameKeepsExtensionAndAvoidsTakenNames() {
        let utc = TimeZone(identifier: "UTC")!
        let d = Date(timeIntervalSince1970: 1_795_000_000) // 2026-11-18 11:06 UTC
        #expect(ConflictResolution.copyName(for: "notes.md", date: d, timeZone: utc) == "notes (conflict 2026-11-18 11.06).md")
        #expect(ConflictResolution.copyName(for: "Makefile", date: d, timeZone: utc) == "Makefile (conflict 2026-11-18 11.06)")
        #expect(ConflictResolution.copyName(for: "a.tar.gz", date: d, timeZone: utc) == "a.tar (conflict 2026-11-18 11.06).gz")
        let taken: Set = ["notes (conflict 2026-11-18 11.06).md", "notes (conflict 2026-11-18 11.06 2).md"]
        #expect(ConflictResolution.copyName(for: "notes.md", date: d, timeZone: utc, taken: taken.contains)
                == "notes (conflict 2026-11-18 11.06 3).md")
    }

    // MARK: Edit gate

    @Test func editGateConflictLocksUntilResolved() {
        var g = EditGate()
        #expect(g.isEditable)
        g.set(.conflict, true)
        #expect(!g.isEditable)
        g.set(.conflict, false)
        #expect(g.isEditable)
    }

    // MARK: External change

    @Test func externalChangeAsksOnlyWithUnsavedEdits() {
        #expect(ExternalChange.onRevert(hasUnsavedChanges: false, chosen: false, asking: false) == .reload)
        #expect(ExternalChange.onRevert(hasUnsavedChanges: true, chosen: false, asking: false) == .askFirst)
        // A second change while the question is up: one question.
        #expect(ExternalChange.onRevert(hasUnsavedChanges: true, chosen: false, asking: true) == .ignore)
        // Use Theirs / Keep Other Version: the app's own reload goes ahead.
        #expect(ExternalChange.onRevert(hasUnsavedChanges: true, chosen: true, asking: true) == .reload)
        #expect(ExternalChange.onRevert(hasUnsavedChanges: true, chosen: true, asking: false) == .reload)
    }

    @Test func editGateLocksWhileAskingAboutExternalChange() {
        var g = EditGate()
        g.set(.externalChange, true)
        g.set(.conflict, true)
        g.set(.externalChange, false)
        #expect(!g.isEditable)
        g.set(.conflict, false)
        #expect(g.isEditable)
    }

    // MARK: Locked editing, failed saves

    @Test func editGateFollowsUIDocumentDisableEditing() {
        var g = EditGate()
        g.set(.documentLocked, true)
        #expect(!g.isEditable)
        g.set(.documentLocked, true)
        g.set(.documentLocked, false)
        #expect(g.isEditable)
    }

    @Test func autosaveStopsAfterUnencodableFailureUntilEdited() {
        #expect(SavePolicy.shouldAutosave(saveAutomatically: true, hasUnsavedChanges: true, blockedUntilEdited: false))
        #expect(!SavePolicy.shouldAutosave(saveAutomatically: true, hasUnsavedChanges: true, blockedUntilEdited: true))
    }

    // MARK: One window per document

    @Test func secondOpenOfSameFileGoesToTheFirstWindow() {
        var r = OpenDocumentRegistry()
        #expect(r.register(path: "/docs/a.txt", window: "w1") == .registered)
        #expect(r.register(path: "/docs/a.txt", window: "w1") == .alreadyHere)
        #expect(r.register(path: "/docs/./b/../a.txt", window: "w2") == .openElsewhere(window: "w1"))
        #expect(r.register(path: "/docs/b.txt", window: "w2") == .registered)
        // Another window can't close it for the one that has it.
        r.unregister(path: "/docs/a.txt", window: "w2")
        #expect(r.owner(ofPath: "/docs/a.txt") == "w1")
        r.unregister(path: "/docs/a.txt", window: "w1")
        #expect(!r.contains(path: "/docs/a.txt"))
        #expect(r.register(path: "/docs/a.txt", window: "w2") == .registered)
    }

    @Test func registryKeySeesThroughSymlinksAndWindowsGoing() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let real = t.appendingPathComponent("real.txt")
        try Data("x".utf8).write(to: real)
        let link = t.appendingPathComponent("link.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(OpenDocumentRegistry.key(forPath: link.path) == OpenDocumentRegistry.key(forPath: real.path))
        var r = OpenDocumentRegistry()
        _ = r.register(path: real.path, window: "w1")
        _ = r.register(path: "/other", window: "w1")
        _ = r.register(path: "/kept", window: "w2")
        #expect(r.register(path: link.path, window: "w2") == .openElsewhere(window: "w1"))
        r.removeAll(window: "w1")
        #expect(!r.contains(path: real.path) && !r.contains(path: "/other"))
        #expect(r.contains(path: "/kept"))
    }

    @Test func movingOpenDocumentUpdatesRegistryKeyAndFreesOldPath() {
        var r = OpenDocumentRegistry()
        #expect(r.register(path: "/docs/old.txt", window: "w1") == .registered)
        r.move(from: "/docs/old.txt", to: "/docs/renamed.txt", window: "w1")
        #expect(!r.contains(path: "/docs/old.txt"))
        #expect(r.owner(ofPath: "/docs/renamed.txt") == "w1")
        #expect(r.register(path: "/docs/renamed.txt", window: "w2") == .openElsewhere(window: "w1"))
        #expect(r.register(path: "/docs/old.txt", window: "w2") == .registered)
        // A different window cannot move w1's document away.
        r.move(from: "/docs/renamed.txt", to: "/docs/stolen.txt", window: "w2")
        #expect(r.owner(ofPath: "/docs/renamed.txt") == "w1")
    }

    // MARK: Read mode

    @Test func readModeOpensReadOnlyEditAndDoneToggle() {
        var g = EditGate(readModeOnOpen: true)
        #expect(!g.isEditable)
        #expect(g.button == .edit)
        do { let ok = g.beginEditing(); #expect(ok) }
        #expect(g.isEditable)
        #expect(g.button == .done)
        g.endEditing()
        #expect(!g.isEditable)
        #expect(g.button == .edit)
    }

    @Test func readModeOffHasNoButtonAndDoneDoesNothing() {
        var g = EditGate(readModeOnOpen: false)
        #expect(g.isEditable)
        #expect(g.button == .none)
        g.endEditing()
        #expect(g.isEditable)
    }

    @Test func binaryIsAlwaysReadOnly() {
        for setting in [true, false] {
            var g = EditGate(readModeOnOpen: setting, binary: true)
            #expect(!g.isEditable)
            #expect(g.button == .readOnly)
            do { let ok = g.beginEditing(); #expect(!ok) }
            do { let ok = g.allowExplicitChange(); #expect(!ok) }
            #expect(!g.isEditable)
        }
    }

    @Test func editInReadModeStillWaitsForOtherLocks() {
        var g = EditGate(readModeOnOpen: true)
        g.set(.conflict, true)
        do { let ok = g.beginEditing(); #expect(!ok) }
        #expect(g.button == .done) // read mode left; the conflict still holds it
        g.set(.conflict, false)
        #expect(g.isEditable)
    }

    @Test func explicitChangeLeavesReadModeButNotLocks() {
        var g = EditGate(readModeOnOpen: true)
        do { let ok = g.allowExplicitChange(); #expect(ok) }
        #expect(g.isEditable)
        g.set(.documentLocked, true)
        do { let ok = g.allowExplicitChange(); #expect(!ok) }
    }

    @Test func formatChangeKeepsTheUndoPair() {
        let a = FormatChange(from: .init(encoding: .utf8, lineEnding: .lf), to: .init(encoding: .latin1, lineEnding: .crlf))
        #expect(a.undo == FormatChange(from: .init(encoding: .latin1, lineEnding: .crlf), to: .init(encoding: .utf8, lineEnding: .lf)))
        #expect(a.undo.undo == a)
        #expect(a.changesEverything)
        #expect(!FormatChange(from: .init(encoding: .utf8, lineEnding: .lf), to: .init(encoding: .utf8, lineEnding: .lf)).changesEverything)
    }

    // MARK: Byte-identical

    @Test func unchangedTextAndFormatAreNotWritten() {
        let f = FormatChange.Format(encoding: .utf16LE, lineEnding: .crlf, mixedLineEndings: true)
        let disk = DiskState(text: "a\nb", format: f, hasBOM: false)
        #expect(!DiskState.needsWrite(disk, onDisk: disk))
        #expect(DiskState.needsWrite(DiskState(text: "a\nb!", format: f, hasBOM: false), onDisk: disk))
        var unified = f
        unified.mixedLineEndings = false
        #expect(DiskState.needsWrite(DiskState(text: "a\nb", format: unified, hasBOM: false), onDisk: disk))
        #expect(DiskState.needsWrite(disk, onDisk: nil))
    }

    /// astra-473: the same text in a file with mixed endings, the CRLF on another line.
    @Test func movedLineBreaksNeedWriting() {
        let f = FormatChange.Format(encoding: .utf8, lineEnding: .lf, mixedLineEndings: true)
        func state(_ bytes: String) -> DiskState {
            let d = TextCodec.decode(Data(bytes.utf8))!
            return DiskState(text: d.text, format: f, hasBOM: false, lineBreaks: d.lineBreaks)
        }
        let disk = state("a\r\nb\nc\n"), moved = state("a\nb\r\nc\n")
        #expect(disk.text == moved.text)
        #expect(DiskState.needsWrite(moved, onDisk: disk))
        #expect(!DiskState.needsWrite(state("a\r\nb\nc\n"), onDisk: disk))
        for (now, same) in [(moved, false), (disk, true)] {
            #expect(DiskState.matchesDisk(textUTF16Length: 6, text: { now.text }, format: f, hasBOM: false,
                                          lineBreaks: now.lineBreaks, onDisk: disk, onDiskUTF16Length: 6) == same)
        }
    }

    @Test func editsMatchDiskOnlyWithTheSameTextAndFormat() {
        let format = FormatChange.Format(encoding: .utf8, lineEnding: .lf, mixedLineEndings: true)
        let disk = DiskState(text: "a😀", format: format, hasBOM: false)
        let length = disk.text.utf16.count
        #expect(DiskState.matchesDisk(textUTF16Length: length, text: { "a😀" }, format: format,
                                      hasBOM: false, onDisk: disk, onDiskUTF16Length: length))
        var evaluated = false
        #expect(!DiskState.matchesDisk(textUTF16Length: length + 1, text: {
            evaluated = true
            return "a😀!"
        }, format: format, hasBOM: false, onDisk: disk, onDiskUTF16Length: length))
        #expect(!evaluated)
        #expect(!DiskState.matchesDisk(textUTF16Length: length, text: { "b😀" }, format: format,
                                       hasBOM: false, onDisk: disk, onDiskUTF16Length: length))
        for different in [
            FormatChange.Format(encoding: .utf8, lineEnding: .crlf, mixedLineEndings: true),
            FormatChange.Format(encoding: .utf16LE, lineEnding: .lf, mixedLineEndings: true),
            FormatChange.Format(encoding: .utf8, lineEnding: .lf, mixedLineEndings: false),
        ] {
            #expect(!DiskState.matchesDisk(textUTF16Length: length, text: { "a😀" }, format: different,
                                           hasBOM: false, onDisk: disk, onDiskUTF16Length: length))
        }
        #expect(!DiskState.matchesDisk(textUTF16Length: length, text: { "a😀" }, format: format,
                                       hasBOM: true, onDisk: disk, onDiskUTF16Length: length))
        #expect(!DiskState.matchesDisk(textUTF16Length: length, text: { "a😀" }, format: format,
                                       hasBOM: false, onDisk: nil, onDiskUTF16Length: nil))
    }

    @Test func canonicallyEqualTextStillNeedsWriting() {
        let format = FormatChange.Format(encoding: .utf8, lineEnding: .lf)
        for (original, edited) in [("\u{00C5}", "\u{212B}"), ("a\u{0323}\u{0307}", "a\u{0307}\u{0323}")] {
            let disk = DiskState(text: original, format: format, hasBOM: false)
            let current = DiskState(text: edited, format: format, hasBOM: false)
            #expect(DiskState.needsWrite(current, onDisk: disk))
            #expect(!DiskState.matchesDisk(textUTF16Length: edited.utf16.count, text: { edited }, format: format,
                                           hasBOM: false, onDisk: disk, onDiskUTF16Length: original.utf16.count))
        }
    }

    @Test func largeEditsDoNotReadTextForCleanCheck() {
        let format = FormatChange.Format(encoding: .utf8, lineEnding: .lf)
        let length = DiskState.cleanCheckMaxUTF16Length + 1
        let disk = DiskState(text: "", format: format, hasBOM: false)
        var evaluated = false
        #expect(!DiskState.matchesDisk(textUTF16Length: length, text: {
            evaluated = true
            return ""
        }, format: format, hasBOM: false, onDisk: disk, onDiskUTF16Length: length))
        #expect(!evaluated)
    }

    @Test func bomKeptOrAddedByEncoding() {
        let disk = DiskState(text: "", format: .init(encoding: .utf16BE, lineEnding: .lf), hasBOM: false)
        #expect(!DiskState.includeBOM(encoding: .utf16BE, onDisk: disk))
        #expect(DiskState.includeBOM(encoding: .utf16LE, onDisk: disk))
        #expect(DiskState.includeBOM(encoding: .utf16LE, onDisk: nil))
    }

    // MARK: Backups

    @Test func backupOnlyBeforeTheFirstWriteAfterARead() {
        #expect(BackupPolicy.shouldBackUp(needsWrite: true, backedUpSinceRead: false, haveBytes: true))
        #expect(!BackupPolicy.shouldBackUp(needsWrite: true, backedUpSinceRead: true, haveBytes: true))
        #expect(!BackupPolicy.shouldBackUp(needsWrite: false, backedUpSinceRead: false, haveBytes: true))
        #expect(!BackupPolicy.shouldBackUp(needsWrite: true, backedUpSinceRead: false, haveBytes: false))
    }

    @Test func restoredCopyDecodesInItsOwnEncoding() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t)
        // Unsaved text Owlink encoded as Mac Roman: read back as Mac Roman,
        // not guessed.
        let bytes = try #require("caf\u{e9} \u{2020}\r\n".data(using: .macOSRoman))
        let c = try store.keep(bytes, as: SafetyCopy(documentPath: "/a", displayName: "a", kind: .unsavedText, encoding: .macRoman))
        let stored = try #require(store.data(for: c))
        let d = try #require(c.decode(stored))
        #expect(d.text == "caf\u{e9} \u{2020}\n")
        #expect(d.encoding == .macRoman)
        #expect(d.lineEnding == .crlf)
        // A file's own bytes: detected.
        let o = SafetyCopy(documentPath: "/a", displayName: "a", kind: .original)
        #expect(o.decode(Data([0xFF, 0xFE, 0x61, 0x00]))?.encoding == .utf16LE)
    }
}
