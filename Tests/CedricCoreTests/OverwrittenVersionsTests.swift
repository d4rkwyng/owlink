import Foundation
import Testing
@testable import CedricCore

/// The version Keep Mine writes over is copied first (Mac, astra-832).
@Suite struct OverwrittenVersionsTests {
    let fm = FileManager.default

    func temp() throws -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory() + "owlink-overwritten-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// UTF-16 with a BOM, mixed line endings and a stray byte: whatever it is, the same bytes.
    static let odd = Data([0xFF, 0xFE, 0x61, 0x00, 0x0D, 0x00, 0x0A, 0x00, 0x62, 0x00, 0x0A, 0x00, 0x63])

    @Test(arguments: [true, false]) func keepsTheExactBytesPrivately(cloning: Bool) throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let file = t.appendingPathComponent("a.txt")
        try Self.odd.write(to: file)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let before = DiskStamp.of(file)
        let store = SafetyCopyStore(directory: t.appendingPathComponent("Overwritten"))
        guard case .kept(let copy) = try store.keepFile(at: file, cloning: cloning) else { Issue.record("no copy"); return }
        // The save that follows replaces the file; the copy stays as it was.
        try DocumentWrite.write(Data("mine\n".utf8), to: file, expecting: before)
        #expect(store.data(for: copy) == Self.odd)
        #expect(copy.byteCount == Self.odd.count && copy.kind == .externalVersion)
        #expect(store.copies(forDocumentPath: SafetyCopyStore.overwrittenPath(file)) == [copy])
        let mode = (try fm.attributesOfItem(atPath: store.fileURL(of: copy).path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    @Test(arguments: [true, false]) func anInPlaceWriteDoesNotReachTheCopy(cloning: Bool) throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let file = t.appendingPathComponent("a.txt")
        try Self.odd.write(to: file)
        let store = SafetyCopyStore(directory: t.appendingPathComponent("Overwritten"))
        guard case .kept(let copy) = try store.keepFile(at: file, cloning: cloning) else { Issue.record("no copy"); return }
        let h = try FileHandle(forWritingTo: file)
        try h.write(contentsOf: Data("XXXX".utf8)); try h.close()
        #expect(store.data(for: copy) == Self.odd)
    }

    @Test func aLinkKeepsItsTargetsBytes() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let target = t.appendingPathComponent("real.txt"), link = t.appendingPathComponent("link.txt")
        try Self.odd.write(to: target)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let store = SafetyCopyStore(directory: t.appendingPathComponent("Overwritten"))
        guard case .kept(let copy) = try store.keepFile(at: link) else { Issue.record("no copy"); return }
        #expect(store.data(for: copy) == Self.odd)
        #expect(store.copies(forDocumentPath: SafetyCopyStore.overwrittenPath(link)) == [copy])
    }

    @Test func copyingLeavesTheFileUntouched() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let file = t.appendingPathComponent("a.txt")
        try Self.odd.write(to: file)
        let before = DiskStamp.of(file)
        _ = try SafetyCopyStore(directory: t.appendingPathComponent("Overwritten")).keepFile(at: file)
        let after = DiskStamp.of(file)
        #expect(DiskCheck.keeps(clicked: before, read: try #require(after)))
    }

    @Test func noFileAndBigReadsAreNotCopies() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t.appendingPathComponent("Overwritten"))
        #expect(try store.keepFile(at: t.appendingPathComponent("gone.txt")) == .noFile)
        // A folder or a pipe: the save says why it can't be written, not that there is no copy.
        #expect(try store.keepFile(at: t) == .noFile)
        let pipe = t.appendingPathComponent("pipe")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        #expect(try store.keepFile(at: pipe) == .noFile)
        let file = t.appendingPathComponent("a.txt")
        try Data(count: 100).write(to: file)
        #expect(try store.keepFile(at: file, readingBelow: 99, cloning: false) == .bigRead)
        #expect(store.all().isEmpty)
    }

    /// The caller must ask before it writes over the file: nothing half made is left to look like a copy.
    @Test func aCopyThatCantBeMadeThrowsAndLeavesNothing() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let file = t.appendingPathComponent("a.txt")
        try Data(count: 100).write(to: file)
        let small = SafetyCopyStore(directory: t.appendingPathComponent("Small"), maxBytes: 99)
        #expect(throws: SafetyCopyStore.KeepError.tooLarge(bytes: 100)) { try small.keepFile(at: file, cloning: false) }
        #expect(try fm.contentsOfDirectory(atPath: small.directory.path).isEmpty)

        // The record can't be written (a folder is in its place): the bytes go too.
        let store = SafetyCopyStore(directory: t.appendingPathComponent("Full"))
        try fm.createDirectory(at: store.recordURL(id: "x").appendingPathComponent("in"), withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path)
        #expect(throws: (any Error).self) { try store.keepFile(at: file, id: "x") }
        #expect(!fm.fileExists(atPath: store.dataURL(id: "x").path))

        // The folder itself can't be made.
        let blocked = t.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        #expect(throws: (any Error).self) { try SafetyCopyStore(directory: blocked).keepFile(at: file) }
    }

    @Test func copiesGoAfterThirtyDaysOrPastTheLimits() throws {
        let t = try temp(); defer { try? fm.removeItem(at: t) }
        let store = SafetyCopyStore(directory: t.appendingPathComponent("Overwritten"))
        let now = Date()
        func keep(_ name: String, daysAgo: Double) throws -> String {
            let file = t.appendingPathComponent(name)
            try Data(count: 100).write(to: file)
            guard case .kept(let c) = try store.keepFile(at: file, now: now.addingTimeInterval(-daysAgo * 86_400)) else { return "" }
            return c.id
        }
        _ = try keep("a.txt", daysAgo: 31)
        let a = try (0..<4).map { try keep("a.txt", daysAgo: 29 - Double($0)) }   // oldest first
        let b = try keep("b.txt", daysAgo: 28.5)
        store.pruneOverwritten(now: now)
        #expect(Set(store.all().map(\.id)) == Set(a + [b]))
        store.pruneOverwritten(now: now, perFile: 3)
        #expect(Set(store.all().map(\.id)) == Set(a.dropFirst() + [b]))
        // Over the budget: the newest of each file stays all the same.
        store.pruneOverwritten(now: now, bytes: 50)
        #expect(Set(store.all().map(\.id)) == [a[3], b])
    }
}
