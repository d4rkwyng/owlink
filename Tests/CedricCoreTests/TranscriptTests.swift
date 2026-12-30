import Foundation
import Testing
@testable import CedricCore

/// A transcript kept beside its recording, and never lost before it is saved.
@Suite struct TranscriptTests {
    typealias S = TranscriptText.Segment

    @Test func paragraphsKnowWhenTheyStart() {
        let t = Transcript([S(text: "One.", start: 1, end: 2), S(text: " Still one.", start: 2.5, end: 4), S(text: " ", start: 7, end: 7.1), S(text: " Two.", start: 9.5, end: 11)])
        #expect(t.lines == [.init(start: 1, text: "One. Still one."), .init(start: 9.5, text: "Two.")])
        #expect(t.text == "One. Still one.\n\nTwo.\n" && t.isUnsaved)
        #expect(Transcript([]).isEmpty && Transcript([]).text == "")
        #expect(Transcript.Line(start: .nan, text: "x").start == nil)
    }

    private func tab(_ path: String = "/gone/talk.m4a", unsaved: Bool) -> SessionTab {
        SessionTab(path: path, media: MediaTabState(time: 3, transcript: Transcript(lines: [.init(start: 0, text: "Hello.")], isUnsaved: unsaved)))
    }

    @Test func theSessionKeepsIt() throws {
        let t = tab(unsaved: true)
        let back = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(t))
        #expect(back.media == t.media && back.holdsUnsavedText)
        #expect(!tab(unsaved: false).holdsUnsavedText)
        // From before transcripts, and with a damaged time.
        #expect(try JSONDecoder().decode(MediaTabState.self, from: Data(#"{"time":4}"#.utf8)) == MediaTabState(time: 4))
        let damaged = #"{"time":"x","transcript":{"lines":[{"start":0,"text":"Hello."}],"isUnsaved":true}}"#
        #expect(try JSONDecoder().decode(MediaTabState.self, from: Data(damaged.utf8)).transcript?.text == "Hello.\n")
    }

    @Test func launchBringsAnUnsavedOneBack() {
        let unsaved = tab(unsaved: true), saved = tab(unsaved: false)
        #expect(SessionRestoreList.openTabs([unsaved, saved]) { _ in false }.map(\.id) == [unsaved.id], "even with the recording gone")
        let off = SessionReopenPolicy.plan([SessionWindow(tabs: [saved, unsaved], selectedTab: 0)], reopen: false)
        #expect(off.windows.first?.tabs.map(\.id) == [unsaved.id] && off.park.map(\.id) == [saved.id], "even with reopening off")
    }

    @Test func theClosedListDropsOthersFirst() {
        let unsaved = tab(unsaved: true)
        var list = [unsaved]
        for i in 0..<60 { list = ClosedTabs.push(SessionTab(path: "/f\(i)"), onto: list).list }
        #expect(list.contains { $0.id == unsaved.id } && list.count == ClosedTabs.limit)
    }
}
