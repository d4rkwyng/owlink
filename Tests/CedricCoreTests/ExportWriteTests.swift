import Foundation
import Testing
@testable import CedricCore

/// An export replaces only the file the user agreed to replace (astra-103).
struct ExportWriteTests {
    private func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private let new = Data("exported".utf8), theirs = Data("written meanwhile".utf8)

    @Test func aFileThatAppearedMeanwhileIsKept() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.pdf"), before = DiskStamp.of(u)
        try theirs.write(to: u)
        let error = #expect(throws: (any Error).self) { try DocumentWrite.writeExport(new, to: u, before: before) }
        #expect(((error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EBUSY))
        #expect(try Data(contentsOf: u) == theirs)
    }

    @Test func aFileThatChangedMeanwhileIsKept() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.pdf")
        try Data("old".utf8).write(to: u)
        let before = DiskStamp.of(u)
        try theirs.write(to: u)
        #expect(throws: (any Error).self) { try DocumentWrite.writeExport(new, to: u, before: before) }
        #expect(try Data(contentsOf: u) == theirs)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.path) == ["a.pdf"])
    }

    #if os(macOS)
    /// FIX (astra-71): the access list of a file that can't be read was lost, so the export could be read by everyone.
    @Test func anExportOverAFileNobodyMayReadKeepsItsAccessList() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.html")
        try Data("old".utf8).write(to: u)
        let deny = try #require(acl_from_text("!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:read,readextattr\n"))
        defer { acl_free(UnsafeMutableRawPointer(deny)) }
        try #require(acl_set_file(u.path, ACL_TYPE_EXTENDED, deny) == 0)
        try #require(open(u.path, O_RDONLY) == -1, "the file can't be read")
        try DocumentWrite.writeExport(new, to: u, before: DiskStamp.of(u))
        #expect(open(u.path, O_RDONLY) == -1, "nor can the export")
        let kept = try #require(acl_get_file(u.path, ACL_TYPE_EXTENDED))
        defer { acl_free(UnsafeMutableRawPointer(kept)) }
        let text = try #require(acl_to_text(kept, nil))
        defer { acl_free(text) }
        #expect(String(cString: text).contains("everyone:12:deny:read,readextattr"))
        // The list taken off: the bytes are the export's.
        let none = try #require(acl_init(0))
        defer { acl_free(UnsafeMutableRawPointer(none)) }
        try #require(acl_set_file(u.path, ACL_TYPE_EXTENDED, none) == 0)
        #expect(try Data(contentsOf: u) == new)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.path) == ["a.html"])
    }
    #endif

    @Test func anUntouchedOrMissingFileIsWritten() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let u = d.appendingPathComponent("a.pdf")
        try DocumentWrite.writeExport(new, to: u, before: DiskStamp.of(u))
        #expect(try Data(contentsOf: u) == new)
        let before = DiskStamp.of(u)
        try DocumentWrite.writeExport(theirs, to: u, before: before)
        #expect(try Data(contentsOf: u) == theirs)
        try FileManager.default.removeItem(at: u)
        try DocumentWrite.writeExport(new, to: u, before: before)
        #expect(try Data(contentsOf: u) == new)
    }
}
