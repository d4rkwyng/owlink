import Foundation
import Testing

/// g84-01: while a file has unsaved changes, Owlink keeps a recovery copy.
/// Saving, or Don't Save, deletes it. A failed save closed anyway keeps
/// the copy. The Saving footer says that, and does not claim the copy
/// stays until the changes are saved.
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

    // Kept while unsaved, deleted on Save or Don't Save, and kept if a save fails and you close anyway.
    @Test func g8401FooterSaysTheCopyIsKeptWhenClosingUnsaved() throws {
        let footer = Self.savingFooter(in: try Self.settingsSource())
        #expect(footer.contains("Either way, while a file has unsaved changes"))
        #expect(footer.contains("Saving the changes, or choosing Don\u{2019}t Save, deletes the copy"))
        #expect(footer.contains("If a save fails and you close anyway"))
        #expect(footer.contains("kept and offered the next time you open the file"))
    }

    // Don't Save deletes the copy. A kept/keeps piece is the unsaved lead-in or the failed-save close.
    @Test func g8401FooterDoesNotClaimTheCopyIsKeptOnDontSave() throws {
        let footer = Self.savingFooter(in: try Self.settingsSource())
        #expect(!footer.contains("close with unsaved changes"))
        #expect(!footer.contains("until changes are saved"))
        // The source text holds paragraph breaks as the two characters backslash and n, so turn those into real newlines first.
        let pieces = footer
            .replacingOccurrences(of: "\\n", with: "\n")
            .components(separatedBy: CharacterSet(charactersIn: "\n"))
            .flatMap { $0.components(separatedBy: ". ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        #expect(pieces.contains { $0.contains("kept") })
        for piece in pieces {
            let lower = piece.lowercased()
            let aboutKept = lower.contains("kept") || lower.contains("keeps")
            if aboutKept && !piece.hasPrefix("Owlink keeps previous versions") {
                #expect(piece.contains("save fails") || piece.contains("while a file has unsaved changes"))
            }
            if piece.contains("Don\u{2019}t Save") || piece.contains("Don't Save") {
                #expect(piece.contains("deletes the copy"))
                #expect(!piece.contains("kept"))
                #expect(!piece.contains("keeps"))
            }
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
