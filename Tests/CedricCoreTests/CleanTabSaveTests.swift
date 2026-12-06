import Foundation
import Testing
@testable import CedricCore

/// astra-511: ⌘S on a tab with nothing to save must not replace the file's
/// inode (a live writer's next append would go to the unlinked original).
/// astra-159: a second plist pasted into a binary plist's XML must be refused,
/// never silently dropped by the save. Own temp folders only.
@Suite struct CleanTabSaveTests {
    let fm = FileManager.default

    func folder() throws -> URL {
        let u = fm.temporaryDirectory.appendingPathComponent("clean-save-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func inode(_ u: URL) -> UInt64? { (try? fm.attributesOfItem(atPath: u.path))?[.systemFileNumber] as? UInt64 }
    func linkCount(_ u: URL) -> Int? { (try? fm.attributesOfItem(atPath: u.path))?[.referenceCount] as? Int }
    func text(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }

    /// What ⌘S does on the tab's own file, as EditorWindowController.save
    /// does after its checks: the decision, then the one writer.
    /// No logic of its own: the same CleanSave.action call, then a switch.
    /// `known`: the tab's stamp of its file (what the tab last read or wrote).
    @discardableResult
    func commandS(_ edited: EditedState, text: String, to url: URL, known: DiskStamp? = nil) throws -> CleanSave.Action {
        let seen = DiskStamp.Exact.of(url)
        let changed = DiskStamp.changed(known: known ?? seen?.stamp, current: seen?.stamp)
        let action = CleanSave.action(edited: edited, hasFile: true, fileExists: seen != nil, changedOnDisk: changed)
        switch action {
        case .askConflict, .skip: break
        case .write: _ = try DocumentWrite.write(Data(text.utf8), to: url, expecting: known ?? seen?.stamp, seen: seen?.exact)
        }
        return action
    }

    func append(_ s: String, to fd: Int32) {
        let d = Array(s.utf8)
        _ = d.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    }

    // MARK: astra-511 FIX

    @Test func cmdSOnACleanTabKeepsBothAppendsAndTheInode() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("live.log")
        try Data("A\n".utf8).write(to: url)
        let before = inode(url)
        let fd = open(url.path, O_WRONLY | O_APPEND)
        #expect(fd >= 0); defer { close(fd) }
        append("B\n", to: fd)
        // The tab was read with A and B... and is clean (Follow File keeps it so).
        let clean = EditedState(savedText: "A\nB\n")
        try commandS(clean, text: "A\nB\n", to: url)
        append("C\n", to: fd)
        #expect(text(url) == "A\nB\nC\n", "a live writer's append after ⌘S must reach the file: \(text(url) ?? "nil")")
        #expect(inode(url) == before, "a clean ⌘S must not replace the file")
    }

    @Test func cmdSOnACleanTabDoesNotSplitAHardLink() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.txt"), other = dir.appendingPathComponent("b.txt")
        try Data("same\n".utf8).write(to: url)
        try fm.linkItem(at: url, to: other)
        #expect(linkCount(url) == 2)
        try commandS(EditedState(savedText: "same\n"), text: "same\n", to: url)
        #expect(linkCount(url) == 2, "a clean ⌘S must keep the hard link")
        #expect(inode(url) == inode(other))
    }

    // MARK: astra-511 GUARDS (these write, and must keep writing)

    @Test func aDirtyTabStillWrites() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("n.txt")
        try Data("one\n".utf8).write(to: url)
        var e = EditedState(savedText: "one\n"); e.textChanged(to: "two\n" as NSString)
        #expect(e.isDirty)
        try commandS(e, text: "two\n", to: url)
        #expect(text(url) == "two\n")
    }

    @Test func aTabMarkedByAConversionStillWrites() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("crlf.txt")
        try Data("a\nb\n".utf8).write(to: url)
        var e = EditedState(savedText: "a\nb\n"); e.noteFormatChange()
        try commandS(e, text: "a\r\nb\r\n", to: url)
        #expect(text(url) == "a\r\nb\r\n", "a line-ending or encoding conversion is a change to write")
    }

    @Test func aTabKeptOverADiskChangeStillWrites() throws {
        var e = EditedState(savedText: "x"); e.keepMine()
        #expect(CleanSave.action(edited: e, hasFile: true, fileExists: true, changedOnDisk: false) == .write)
        var m = EditedState(savedText: "x"); m.forceDirty()
        #expect(CleanSave.action(edited: m, hasFile: true, fileExists: true, changedOnDisk: false) == .write)
    }

    @Test func aNeverSavedTabStillWrites() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("new.txt")
        // No file of its own (Save As, or a first save): never skipped, even when clean and empty.
        #expect(CleanSave.action(edited: EditedState(savedText: ""), hasFile: false, fileExists: false, changedOnDisk: false) == .write)
        #expect(CleanSave.action(edited: EditedState(savedText: ""), hasFile: false, fileExists: true, changedOnDisk: false) == .write)
        _ = try DocumentWrite.write(Data("hi\n".utf8), to: url)
        #expect(text(url) == "hi\n")
    }

    @Test func aCleanTabWhoseFileIsGoneStillWrites() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("gone.txt")
        let clean = EditedState(savedText: "keep\n")
        #expect(CleanSave.action(edited: clean, hasFile: true, fileExists: false, changedOnDisk: false) == .write)
        try commandS(clean, text: "keep\n", to: url)
        #expect(text(url) == "keep\n", "a deleted file is written back")
    }

    @Test func aCleanTabWhoseFileChangedOnDiskAsksNotSkips() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("c.txt")
        try Data("v1\n".utf8).write(to: url)
        let known = DiskStamp.of(url)
        try Data("v2 longer\n".utf8).write(to: url)
        let clean = EditedState(savedText: "v1\n")
        #expect(try commandS(clean, text: "v1\n", to: url, known: known) == .askConflict)
        #expect(text(url) == "v2 longer\n", "the change on disk is not overwritten")
        // A dirty tab asks too.
        var dirty = EditedState(savedText: "v1\n"); dirty.textChanged(to: "mine\n" as NSString)
        #expect(try commandS(dirty, text: "mine\n", to: url, known: known) == .askConflict)
    }

    @Test func saveAsOfACleanTabStillWritesTheNewFile() throws {
        let dir = try folder(); defer { try? fm.removeItem(at: dir) }
        let old = dir.appendingPathComponent("old.txt"), new = dir.appendingPathComponent("new.txt")
        try Data("body\n".utf8).write(to: old)
        // Save As writes through DocumentWrite directly, never through the clean-tab decision.
        _ = try DocumentWrite.write(Data("body\n".utf8), to: new)
        #expect(text(new) == "body\n")
        #expect(text(old) == "body\n")
    }

    // MARK: astra-159 FIX

    static var sampleText: String {
        get throws {
            let bin = try PropertyListSerialization.data(fromPropertyList: ["Name": "Owlink", "Count": 42], format: .binary, options: 0)
            return try PlistFile.xmlText(fromBinary: bin)
        }
    }

    @Test func aSecondPlistPastedAfterTheFirstIsRefusedNotDropped() throws {
        let first = try Self.sampleText
        let second = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict><key>Extra</key><string>lost</string></dict></plist>\n"
        for pasted in [first + "\n" + second, first + "\n<plist version=\"1.0\"><string>x</string></plist>\n"] {
            do {
                _ = try PlistFile.binaryData(fromXMLText: pasted)
                Issue.record("saved text with a second plist, dropping it")
            } catch let e as PlistFile.Failure {
                #expect(e.message.contains("more than one"), "\(e.message)")
                #expect(e.message.contains("unchanged"))
            }
        }
    }

    // MARK: astra-159 GUARDS

    @Test func aSinglePlistWithACommentNamingTheClosingTagStillSaves() throws {
        let first = try Self.sampleText
        let withComment = first.replacingOccurrences(of: "<dict>", with: "<!-- a </plist> in a comment -->\n<dict>")
        let data = try PlistFile.binaryData(fromXMLText: withComment)
        #expect(PlistFile.isBinaryPlist(Array(data)))
    }

    @Test func aSinglePlistWithTrailingWhitespaceStillSaves() throws {
        let first = try Self.sampleText
        _ = try PlistFile.binaryData(fromXMLText: first + "\n\n  \n")
    }

    @Test func junkAfterTheClosingTagIsStillRefused() throws {
        let first = try Self.sampleText
        for junk in ["<oops", "oops", "</dict>"] {
            #expect(throws: PlistFile.Failure.self) { _ = try PlistFile.binaryData(fromXMLText: first + junk) }
        }
    }
}
