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
