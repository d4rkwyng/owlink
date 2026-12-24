import XCTest
import UIKit
@testable import CedricCore

/// astra-841: a save whose old version could not be kept said nothing, and
/// Restore Previous Version was simply missing it.
@MainActor
final class VersionNotKeptTests: XCTestCase {
    private func wait(_ what: String, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(done(), what)
    }

    func testAVersionThatCantBeKeptIsSaidOnceAndTheSaveGoesOn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owl-841-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = SaveSafetyStores.copies
        defer { SaveSafetyStores.flush(); SaveSafetyStores.copies = original; try? FileManager.default.removeItem(at: folder) }
        // The copies folder cannot be made: a file sits where it should go.
        let blocker = folder.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        SaveSafetyStores.copies = SafetyCopyStore(directory: blocker.appendingPathComponent("copies"))

        let url = folder.appendingPathComponent("a.txt")
        try Data("one\n".utf8).write(to: url)
        let doc = TextDocument(fileURL: url)
        var opened = false
        doc.open { opened = $0 }
        wait("opened") { opened }
        var said = 0
        doc.onVersionNotKept = { said += 1 }
        func save(_ text: String) {
            doc.text = text
            doc.updateChangeCount(.done)
            var saved: Bool?
            doc.save(to: url, for: .forOverwriting) { saved = $0 }
            wait("saved") { saved != nil }
            XCTAssertEqual(saved, true)
            SaveSafetyStores.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        save("two\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "two\n", "the save goes on")
        XCTAssertEqual(said, 1)
        save("three\n")
        XCTAssertEqual(said, 1, "not at every save")

        // Kept again, then failing again: said again.
        SaveSafetyStores.copies = SafetyCopyStore(directory: folder.appendingPathComponent("copies"))
        save("four\n")
        XCTAssertEqual(said, 1)
        SaveSafetyStores.copies = SafetyCopyStore(directory: blocker.appendingPathComponent("copies"))
        save("five\n")
        XCTAssertEqual(said, 2)
        doc.close()
    }
}
