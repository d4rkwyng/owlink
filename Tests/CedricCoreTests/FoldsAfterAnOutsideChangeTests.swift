import Foundation
import Testing
@testable import CedricCore

/// astra-402: folds are kept as line numbers, so a file changed while Owlink was closed came back with other parts folded.
@Suite struct FoldsAfterAnOutsideChangeTests {
    private static let then = Date(timeIntervalSince1970: 1_700_000_000)
    private func tab(_ stamp: DiskStamp) -> SessionTab {
        var t = SessionTab(path: "/x/a.swift", folds: [3, 8])
        t.fileModified = stamp.modified; t.fileSize = stamp.size; t.fileID = stamp.identity
        return t
    }
    private let known = DiskStamp(modified: then, size: 100)

    @Test func aFileChangedOutsideOpensUnfolded() {
        #expect(tab(known).folds(fromBuffer: false, file: DiskStamp(modified: Self.then.addingTimeInterval(60), size: 100)) == nil)
        #expect(tab(known).folds(fromBuffer: false, file: DiskStamp(modified: Self.then, size: 90)) == nil)
    }

    /// GUARD: the same file, and unsaved text (which the folds are about whatever the file is now), keep theirs.
    @Test func theSameTextKeepsItsFolds() {
        #expect(tab(known).folds(fromBuffer: false, file: known) == [3, 8])
        #expect(tab(known).folds(fromBuffer: true, file: DiskStamp(modified: Self.then.addingTimeInterval(60), size: 7)) == [3, 8])
        #expect(tab(known).folds(fromBuffer: true, file: nil) == [3, 8])
    }

    /// Both ways a tab comes back ask it (the Mac app's code has no unit tests of its own).
    @Test func relaunchAndReopenClosedTabUseIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["AppDelegate", "ClosedTabs"] {
            let source = try String(contentsOf: root.appendingPathComponent("Sources/CedricApp/\(file).swift"), encoding: .utf8)
            #expect(source.contains("st.folds(fromBuffer: fromBuffer, file: doc.diskStamp)") && !source.contains("= st.folds {"), "\(file)")
        }
    }
}
