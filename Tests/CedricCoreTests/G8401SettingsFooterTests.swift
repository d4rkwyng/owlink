import Foundation
import Testing

/// g84-01: closing with unsaved changes keeps the recovery copy. The Saving
/// footer used to say that copy is deleted when you save or close.
@Suite struct G8401SettingsFooterTests {
    /// Repo root is three levels up from Tests/CedricCoreTests/this file.
    private static func settingsSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("ios/Owlink/SettingsView.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The Saving footer, from its first clause through the restore sentence.
    private static func savingFooter(in source: String) -> String {
        let anchor = "Save Automatically on: changes are saved"
        let end = "Restore Previous Version in the document\u{2019}s menu."
        guard let start = source.range(of: anchor) else { return "" }
        let tail = source[start.lowerBound...]
        guard let stop = tail.range(of: end) else { return String(tail) }
        return String(tail[..<stop.upperBound])
    }

    // FIX 1: the old close-deletes claim is gone.
    @Test func g8401FooterNoLongerSaysItDeletesTheCopyOnClose() throws {
        let source = try Self.settingsSource()
        #expect(!source.contains("deletes it when you save or close"))
    }

    // FIX 2: after the Saving footer anchor, the copy is deleted on save and kept on an unsaved close.
    @Test func g8401FooterSaysTheCopyIsKeptWhenClosingUnsaved() throws {
        let footer = Self.savingFooter(in: try Self.settingsSource())
        let anchor = "Save Automatically on: changes are saved"
        #expect(footer.contains(anchor))
        let afterAnchor = footer.range(of: anchor).map { String(footer[$0.upperBound...]) } ?? ""
        #expect(afterAnchor.contains("deletes it when"))
        #expect(afterAnchor.range(of: "kept", options: .caseInsensitive) != nil)
    }

    // GUARD: the on-device copy is still excluded from backups.
    @Test func g8401FooterKeepsTheBackupExclusionClaim() throws {
        let footer = Self.savingFooter(in: try Self.settingsSource())
        #expect(footer.contains("(not in backups)"))
    }

    // GUARD: the read-only and restore sentences stay.
    @Test func g8401FooterKeepsTheRestOfTheSaveText() throws {
        let footer = Self.savingFooter(in: try Self.settingsSource())
        #expect(footer.contains("Open Files Read-Only: files open for reading"))
        #expect(footer.contains("Restore Previous Version in the document\u{2019}s menu."))
    }
}
