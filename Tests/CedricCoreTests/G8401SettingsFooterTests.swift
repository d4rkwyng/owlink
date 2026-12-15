import Foundation
import Testing

/// g84-01: a failed save that is closed anyway keeps the recovery copy.
/// Don't Save deletes it. The Saving footer used to say that copy is
/// deleted when you save or close.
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

    // FIX 2: on the Saving footer, the copy is deleted when saved and kept only if a save fails and you close anyway.
    @Test func g8401FooterSaysTheCopyIsKeptWhenClosingUnsaved() throws {
        let footer = Self.savingFooter(in: try Self.settingsSource())
        #expect(footer.contains("deletes the copy when the changes are saved"))
        #expect(footer.contains("If a save fails and you close anyway"))
        #expect(footer.contains("kept and offered the next time you open the file"))
    }

    // Don't Save deletes the copy. The footer must not claim an unsaved close keeps it.
    @Test func g8401FooterDoesNotClaimTheCopyIsKeptOnDontSave() throws {
        let footer = Self.savingFooter(in: try Self.settingsSource())
        #expect(!footer.contains("close with unsaved changes"))
        #expect(!footer.contains("Don\u{2019}t Save"))
        #expect(!footer.contains("Don't Save"))
        for sentence in footer.components(separatedBy: ". ") where sentence.contains("kept") {
            #expect(sentence.contains("save fails"))
        }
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
