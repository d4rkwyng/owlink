#if os(macOS)
import AppKit
import Testing
@testable import CedricCore

/// astra-504: a developer check put a copied password back as plain text only.
@Suite struct SavedPasteboardTests {
    @Test func everyTypeComesBack() {
        let pb = NSPasteboard(name: NSPasteboard.Name("owlink-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let item = NSPasteboardItem()
        item.setString("s3cret", forType: .string)
        item.setData(Data(), forType: concealed)
        pb.clearContents()
        pb.writeObjects([item])
        let saved = SavedPasteboard(pb)
        pb.clearContents()
        pb.setString("used by a check", forType: .string)
        saved.restore(to: pb)
        #expect(pb.string(forType: .string) == "s3cret")
        #expect(pb.types?.contains(concealed) == true)
        // Empty before: empty after.
        pb.clearContents()
        let none = SavedPasteboard(pb)
        pb.setString("x", forType: .string)
        none.restore(to: pb)
        #expect(pb.string(forType: .string) == nil)
    }
}
#endif
