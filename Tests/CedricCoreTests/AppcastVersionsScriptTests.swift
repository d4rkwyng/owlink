#if os(macOS)
import Foundation
import Testing

/// astra-508: a feed took an item with a lower version than its highest.
@Suite(.offPool) struct AppcastVersionsScriptTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func newer(than version: String, in versions: [String]) throws -> (code: Int32, out: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("appcast-versions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let items = versions.map { "<item><sparkle:version>\n \($0) </sparkle:version></item>" }.joined()
        let feed = dir.appendingPathComponent("feed.xml")
        try Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>\(items)</channel></rss>
        """.utf8).write(to: feed)
        let p = Process(), pipe = Pipe()
        p.executableURL = Self.root.appendingPathComponent("Scripts/appcast-versions.sh")
        p.arguments = ["--newer", feed.path, version]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func aHigherVersionInTheFeedIsNamed() throws {
        #expect(try newer(than: "0.6.5", in: ["0.6.4", "0.6.10", "0.6.6"]) == (0, "0.6.10"))
        #expect(try newer(than: "0.7", in: ["0.7.0.1"]) == (0, "0.7.0.1"))
        // Nothing higher, the same number written longer, or not a plain number.
        #expect(try newer(than: "0.7.5", in: ["0.7.4", "0.7.5", "0.7.5.0", "9-9-9"]) == (0, ""))
        #expect(try newer(than: "0.7.5", in: []) == (0, ""))
        #expect(try newer(than: "0.8.0-rc1", in: ["0.9.0"]) == (0, ""))
    }

    @Test func bothReleaseScriptsAsk() throws {
        for name in ["release.sh", "appcast-item.sh"] {
            let text = try String(contentsOf: Self.root.appendingPathComponent("Scripts/\(name)"), encoding: .utf8)
            #expect(text.contains("appcast-versions.sh --newer") || text.contains("appcast-versions.sh\" --newer"), "\(name)")
        }
    }
}
#endif
