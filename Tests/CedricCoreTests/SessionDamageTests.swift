import Foundation
import Testing
@testable import CedricCore

/// One damaged record in `session.json`, or a value from a newer version,
/// costs that record or value, not the session (astra-289, astra-290).
@Suite struct SessionDamageTests {
    private let fm = FileManager.default

    /// A session as saved, with `change` made to its JSON object.
    private func damaged(_ session: Session, _ change: (inout [String: Any]) -> Void) throws -> Data {
        let data = try JSONEncoder().encode(session)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func changeTab(_ object: inout [String: Any], window: Int = 0, _ tab: Int, _ change: (inout [String: Any]) -> Void) {
        var windows = object["windows"] as? [[String: Any]] ?? []
        var tabs = windows[window]["tabs"] as? [[String: Any]] ?? []
        change(&tabs[tab])
        windows[window]["tabs"] = tabs
        object["windows"] = windows
    }

    @Test func aLanguageThisVersionDoesNotKnowCostsOnlyThatSetting() throws {
        let a = SessionTab(path: "/tmp/a.txt", language: .swift, bookmarks: [3]), b = SessionTab(path: "/tmp/b.txt")
        let data = try damaged(Session(windows: [SessionWindow(tabs: [a, b], selectedTab: 1)])) { o in
            changeTab(&o, 0) { $0["language"] = "a-language-of-2030" }
        }
        let s = try #require(try? JSONDecoder().decode(Session.self, from: data))
        #expect(s.allTabs.map(\.path) == ["/tmp/a.txt", "/tmp/b.txt"])
        #expect(s.allTabs.first?.language == nil)
        #expect(s.allTabs.first?.bookmarks == [3])
        #expect(s.windows.first?.selectedTab == 1)
    }

    @Test func anUnknownEncodingIsAGuess() throws {
        var a = SessionTab(path: "/tmp/a.txt", encoding: .latin1)
        a.encodingChosen = true
        let data = try damaged(Session(windows: [SessionWindow(tabs: [a])])) { o in
            changeTab(&o, 0) { $0["encoding"] = "utf-64" }
        }
        let tab = try #require(try? JSONDecoder().decode(Session.self, from: data)).allTabs.first
        #expect(tab?.encodingGuessed == true)
        #expect(tab?.encodingChosen == nil)
    }

    /// "Not in This File" is kept with the tab. A damaged value still means off: guessing "on" would send text again.
    @Test func notInThisFileIsKeptAndADamagedValueStaysOff() throws {
        var a = SessionTab(path: "/tmp/a.txt")
        a.hintsOff = true
        let session = Session(windows: [SessionWindow(tabs: [a, SessionTab(path: "/tmp/b.txt")])])
        let kept = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
        #expect(kept.allTabs.map(\.hintsOff) == [true, nil])
        let data = try damaged(session) { o in changeTab(&o, 0) { $0["hintsOff"] = "yes?" } }
        let tabs = try #require(try? JSONDecoder().decode(Session.self, from: data)).allTabs
        #expect(tabs.map(\.hintsOff) == [true, nil])
    }

    /// `min(len, Int.min)` was the caret, and `len - Int.min` trapped at
    /// every launch.
    @Test func aCaretBeforeTheTextIsTheStart() throws {
        let data = try damaged(Session(windows: [SessionWindow(tabs: [SessionTab(path: "/tmp/a.txt", selectionLocation: 5)])])) { o in
            changeTab(&o, 0) { $0["selectionLocation"] = Int.min; $0["selectionLength"] = -4; $0["topLine"] = Int.min }
        }
        let tab = try #require(try? JSONDecoder().decode(Session.self, from: data)).allTabs.first
        #expect(tab?.selectionLocation == 0)
        #expect(tab?.selectionLength == 0)
        #expect(tab?.topLine == 0)
    }

    @Test func aDamagedViewerStateIsStillThatViewer() throws {
        let data = try damaged(Session(windows: [SessionWindow(tabs: [SessionTab(path: "/tmp/a.pdf", pdf: PDFTabState(page: 4))])])) { o in
            changeTab(&o, 0) { $0["pdf"] = ["page": "four"] }
        }
        let tab = try #require(try? JSONDecoder().decode(Session.self, from: data)).allTabs.first
        #expect(tab?.pdf == PDFTabState())
        #expect(tab?.isViewer == true)
    }

    /// The record with unsaved text can't be read at all: the other tabs
    /// open as they were, and its text comes back as an untitled tab.
    @Test func aTabThatCannotBeReadGivesItsTextBackAndCostsNoOther() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("session-damage-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let clean = SessionTab(path: "/tmp/clean.txt"), lost = SessionTab(untitledName: "Untitled", hasBuffer: true)
        let last = SessionTab(untitledName: "Untitled 2", hasBuffer: true)
        let store = SessionStore(directory: dir)
        try store.writeBuffer(lost.id, text: "only copy")
        try store.writeBuffer(last.id, text: "named")
        let session = Session(windows: [SessionWindow(tabs: [clean, lost, last], selectedTab: 2)])
        try store.save(session)
        let file = dir.appendingPathComponent("session.json")
        try damaged(session) { o in changeTab(&o, 1) { $0["id"] = "not an id" } }.write(to: file)

        let relaunch = SessionStore(directory: dir)
        guard case .session(let s, let recovered) = relaunch.loadForLaunch() else { Issue.record("the healthy tabs open"); return }
        #expect(s.allTabs.map(\.id) == [clean.id, last.id])
        #expect(s.windows.first?.selectedTab == 1)
        #expect(recovered == [lost.id])
        #expect(relaunch.readBuffer(lost.id) == "only copy")
    }

    /// A closed tab let go on purpose stays gone when nothing is damaged.
    @Test func anUnnamedBufferIsNotBroughtBackWithoutDamage_GUARD() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("session-damage-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let store = SessionStore(directory: dir)
        let kept = SessionTab(path: "/tmp/kept.txt")
        try store.save(Session(windows: [SessionWindow(tabs: [kept])]))
        try Data("let go".utf8).write(to: dir.appendingPathComponent("\(UUID().uuidString).txt"))
        guard case .session(let s, let recovered) = SessionStore(directory: dir).loadForLaunch() else { Issue.record("readable"); return }
        #expect(s.allTabs.map(\.id) == [kept.id])
        #expect(recovered.isEmpty)
    }

    /// Every property is read back: a new one left out of `init(from:)`
    /// would be dropped at each launch without a word.
    @Test func everySettingOfATabIsReadBack_GUARD() throws {
        var tab = SessionTab(path: "/tmp/a", untitledName: "Untitled 3", hasBuffer: true, encoding: .utf16BE, lineEnding: .crlf,
                             language: .swift, selectionLocation: 5, selectionLength: 6, topLine: 7,
                             fileModified: Date(timeIntervalSinceReferenceDate: 8), fileSize: 9,
                             fileID: DiskStamp.FileID(device: 1, inode: 2), fileChangeTime: DiskStamp.ChangeTime(sec: 3, nsec: 4),
                             fileDigest: Data([1, 2]))
        tab.bookmarks = [1]
        tab.indentation = Indentation(usesTabs: true, width: 3)
        tab.previewDetached = true
        tab.previewFrame = "0 0 1 1"
        tab.previewShown = true
        tab.previewWidth = 300
        tab.pdf = PDFTabState(page: 2, scale: 1.5, showsThumbnails: true)
        tab.image = ImageTabState(scale: 2, centerX: 0.5, centerY: 0.5)
        tab.office = OfficeTabState()
        tab.certificate = OfficeTabState()
        tab.archive = OfficeTabState()
        tab.media = MediaTabState(time: 12)
        tab.model = OfficeTabState()
        tab.folds = [4]
        tab.split = SplitEditorState(sideBySide: true, ratio: 0.25, topLine: 9, secondFocused: true)
        tab.writing = WritingModeState(typewriter: true, focus: true)
        tab.wordGoal = 500
        tab.explicitText = true
        tab.namedLikeFile = true
        tab.encodingGuessed = true
        tab.encodingChosen = true
        tab.hintsOff = true
        tab.mixedLineEndings = true
        tab.binaryPlist = true
        tab.closed = Date(timeIntervalSinceReferenceDate: 10)
        tab.fileKnownAt = Date(timeIntervalSinceReferenceDate: 11)
        for child in Mirror(reflecting: tab).children {
            let value = Mirror(reflecting: child.value)
            #expect(value.displayStyle != .optional || !value.children.isEmpty, "set \(child.label ?? "") here, and read it in init(from:)")
        }
        var session = Session(windows: [SessionWindow(tabs: [tab], frame: "1 2 3 4", floatOnTop: true)], untitledCounter: 3, closedTabs: [tab],
                              folder: SessionFolder(path: "/tmp"), wordGoals: [FileWordGoal(path: "/tmp/a", words: 10)])
        session.heldBuffers = [UUID()]
        session.heldReopened = [UUID()]
        let back = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
        #expect(back == session)
        #expect(back.allTabs.first == tab)
    }
}
