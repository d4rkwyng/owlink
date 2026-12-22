import Foundation
import Testing
@testable import CedricCore

/// `cedric --check <file>`: offline checks from the command line.
@Suite struct OfflineCheckCLITests {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-check-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func cleanFileExitsZero() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appendingPathComponent("clean.txt")
        try "A short plain note.\n".write(to: f, atomically: true, encoding: .utf8)
        let r = OfflineCheckCLI.run(arguments: [f.path])
        #expect(r.status == 0)
        #expect(r.output.contains("clean.txt: no problems found."))
        #expect(r.errors.isEmpty)
    }

    @Test func doubledWordIsListedWithItsLineAndExitsOne() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appendingPathComponent("double.txt")
        try "First line.\nWe went to to the shop.\n".write(to: f, atomically: true, encoding: .utf8)
        let r = OfflineCheckCLI.run(arguments: [f.path])
        #expect(r.status == 1)
        #expect(r.output.contains("double.txt:2: "))
    }

    @Test func deliberateLongLongIsNotAFinding() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appendingPathComponent("long.txt")
        try "It happened a long long time ago.\n".write(to: f, atomically: true, encoding: .utf8)
        let r = OfflineCheckCLI.run(arguments: [f.path])
        #expect(r.status == 0, "\(r.output)")
    }

    @Test func missingFileExitsTwo() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        let r = OfflineCheckCLI.run(arguments: [d.appendingPathComponent("nope.md").path])
        #expect(r.status == 2)
        #expect(r.errors.contains("no such file"))
    }

    @Test func binaryFileIsRefused() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appendingPathComponent("bin.dat")
        try Data([0x00, 0x01, 0x02, 0xFF, 0x00]).write(to: f)
        let r = OfflineCheckCLI.run(arguments: [f.path])
        #expect(r.status == 2)
        #expect(r.errors.contains("not a text file"))
    }

    @Test func noFilesPrintsUsageAndExitsTwo() {
        let r = OfflineCheckCLI.run(arguments: [])
        #expect(r.status == 2)
        #expect(r.errors.contains("usage: cedric --check"))
    }

    @Test func relativePathIsTakenFromTheCurrentDirectory() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try "We went to to the shop.\n".write(to: d.appendingPathComponent("rel.txt"), atomically: true, encoding: .utf8)
        let r = OfflineCheckCLI.run(arguments: ["rel.txt"], currentDirectory: d.path)
        #expect(r.status == 1)
        #expect(r.output.hasPrefix("rel.txt: "))
    }

    @Test func jsonOutputListsFindings() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appendingPathComponent("double.txt")
        try "We went to to the shop.\n".write(to: f, atomically: true, encoding: .utf8)
        let r = OfflineCheckCLI.run(arguments: ["--json", f.path])
        #expect(r.status == 1)
        let obj = try JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any]
        let files = obj?["files"] as? [[String: Any]]
        #expect(files?.count == 1)
        #expect(((files?.first?["findings"] as? [[String: Any]])?.count ?? 0) >= 1)
    }

    @Test func severalFilesOneBadOneStillChecksTheRest() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        let ok = d.appendingPathComponent("ok.txt")
        try "Fine text.\n".write(to: ok, atomically: true, encoding: .utf8)
        let r = OfflineCheckCLI.run(arguments: [ok.path, d.appendingPathComponent("missing.txt").path])
        #expect(r.status == 2)
        #expect(r.output.contains("ok.txt: no problems found."))
        #expect(r.errors.contains("missing.txt"))
    }
}
