import AppKit
import CedricCore

/// CEDRIC_CHECK=hexwave12: the hex viewer's mediums of wave 12.
/// astra-216: a binary file opened from the folder sidebar keeps the
/// sidebar beside the hex view. astra-375: a sidebar rename of a file open
/// in hex moves the hex source to the new path, so display and copy read
/// the renamed file, not whatever is at the old path now. astra-377: ⌘F in
/// a hex tab searches the file's bytes (text in the ASCII column, or hex
/// bytes), counts and selects the matches; ⌘G / ⇧⌘G step and wrap.
@MainActor
extension DevChecks {
    static func hexWave12Check(_ name: String, _ app: AppDelegate) -> Bool {
        guard name == "hexwave12" else { return false }
        let folder = dir.appendingPathComponent("hexfolder", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bin = folder.appendingPathComponent("blob.bin")
        let original = Data([0, 1, 2] + Array("Hello hex".utf8) + [0, 0xff] + Array("hello again".utf8) + [0xde, 0xad, 0])
        try? original.write(to: bin)
        let other = Data([0, 9, 9] + Array("Other file".utf8) + [0])
        var tab: EditorWindowController?
        func sidebarShown(_ t: EditorWindowController) -> Bool {
            guard let s = FolderSidebar.shared else { return false }
            return s.isShown && s.superview === t.split && !t.split.isHidden && s.frame.width > 50 && !s.isHiddenOrHasHiddenAncestor
        }
        run([
            sync {
                app.application(NSApp, open: [folder])
                expect(FolderSidebar.shared?.isShown == true, "the folder opens in the sidebar")
            },
            until("the folder is listed") { FolderSidebar.shared?.root.descendant("blob.bin") != nil },
            sync {
                guard let n = FolderSidebar.shared?.root.descendant("blob.bin") else { expect(false, "blob.bin listed"); return }
                app.openFromFolder(n)
                tab = app.tabs.first { $0.doc.fileURL?.standardizedFileURL == bin.standardizedFileURL }
                expect(tab != nil, "blob.bin opens from the sidebar")
                sized(tab)
            },
            sync {
                guard let t = tab else { return }
                t.window?.makeKeyAndOrderFront(nil)
                t.window?.layoutIfNeeded()
                expect(t.hexPane != nil, "blob.bin shows the hex view")
                expect(sidebarShown(t), "astra-216: the folder sidebar stays beside the hex view",
                       "sidebar \(String(describing: FolderSidebar.shared?.superview)) split hidden \(t.split.isHidden)")
                expect((t.hexPane?.frame.width ?? 0) > 200, "the hex view has room beside the sidebar", "\(t.hexPane?.frame.width ?? -1)")
                expect(t.editorArea.superview == nil && !t.split.arrangedSubviews.contains { $0 === t.editorArea }, "the empty editor is out of the split behind the hex view")
            },
            snapshot("hexwave12-1-sidebar.png"),
            // astra-375
            sync {
                guard let t = tab, let pane = t.hexPane else { return }
                do {
                    let renamed = try FolderActions.rename(bin, name: "blob-renamed.bin")
                    app.folderItemRenamed(bin, to: renamed, directory: false)
                    try other.write(to: bin)
                    expect(t.doc.fileURL?.lastPathComponent == "blob-renamed.bin", "the tab follows the rename")
                    expect(pane.hex.source.url.lastPathComponent == "blob-renamed.bin", "astra-375: the hex source reads the new path",
                           pane.hex.source.url.lastPathComponent)
                    _ = pane.reload()
                    expect(pane.hex.source.bytes(offset: 0, count: original.count) == Array(original),
                           "astra-375: after a reload the hex view still shows the renamed file's bytes",
                           HexSource.hexString(pane.hex.source.bytes(offset: 0, count: original.count)))
                    t.window?.makeFirstResponder(pane.hex)
                    pane.hex.selectAll(nil)
                    pane.hex.copy(nil)
                    let copied = NSPasteboard.general.string(forType: .string) ?? ""
                    expect(copied == HexSource.hexString(Array(original)), "astra-375: Copy reads the renamed file's bytes", copied)
                } catch { expect(false, "rename", "\(error)") }
            },
            snapshot("hexwave12-2-renamed.png"),
            // astra-134: VoiceOver's value is the byte at the current offset, by keyboard and by Go to Offset.
            sync {
                guard let hex = tab?.hexPane?.hex else { return }
                @MainActor func value() -> String { hex.accessibilityValue() as? String ?? "none" }
                hex.goTo(3)
                expect(value().hasPrefix("Byte 48, “H”. Offset 0x3 (3)"), "VoiceOver reads the byte at the offset", value())
                TypingCheck.key(hex.window!, String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!), keyCode: 124)
                expect(value().hasPrefix("Byte 65, “e”. Offset 0x4 (4)"), "…and the next one after →", value())
                hex.goTo(8)
                expect(value().hasPrefix("Byte 20, space."), "…a space by name", value())
                hex.goTo(0)
                expect(value().hasPrefix("Byte 00. Offset"), "…a byte with no character by its hex alone", value())
            },
            // astra-377
            sync {
                guard let t = tab, let pane = t.hexPane else { return }
                t.window?.makeKeyAndOrderFront(nil)
                t.window?.makeFirstResponder(pane.hex)
                key("f", [.command])
                expect(t.isFindBarOpen, "astra-377: ⌘F opens the find bar in a hex tab")
                expect(t.window?.firstResponder !== t.textView, "the hidden editor doesn't take the find")
                expect(!t.findBar.showsReplace, "the hex find bar has no Replace (read-only)")
                type("hello")
            },
            until("astra-377: ⌘F finds the ASCII text: 2 matches") { tab?.findBar.status.stringValue == "2 matches" },
            sync {
                guard let t = tab, let pane = t.hexPane else { return }
                expect(pane.hex.viewport.selection == 3..<8, "the first match is selected", "\(String(describing: pane.hex.viewport.selection))")
                key("g", [.command])
            },
            until("⌘G selects the second match") { tab?.hexPane?.hex.viewport.selection == 14..<19 },
            sync { key("g", [.command]) },
            until("⌘G wraps to the first match") { tab?.hexPane?.hex.viewport.selection == 3..<8 },
            sync { key("g", [.command, .shift]) },
            until("⇧⌘G wraps back to the last match") { tab?.hexPane?.hex.viewport.selection == 14..<19 },
            snapshot("hexwave12-3-find.png"),
            sync {
                guard let t = tab else { return }
                t.findBar.findField.stringValue = "de ad"
                t.findBar.onChange?()
            },
            until("a hex byte query finds the bytes") { tab?.findBar.status.stringValue == "1 match" },
            sync {
                expect(tab?.hexPane?.hex.viewport.selection == 25..<27, "the hex byte match is selected",
                       "\(String(describing: tab?.hexPane?.hex.viewport.selection))")
                tab?.findBar.findField.stringValue = "nowhere"
                tab?.findBar.onChange?()
            },
            until("text not in the file: 0 matches") { tab?.findBar.status.stringValue == "0 matches" },
            // The file changes on disk, same length: the matches are the new bytes'.
            sync {
                guard let t = tab else { return }
                t.findBar.findField.stringValue = "hello"
                t.findBar.onChange?()
            },
            until("2 matches again") { tab?.findBar.status.stringValue == "2 matches" },
            sync {
                guard let t = tab, let url = t.doc.fileURL else { return }
                var changed = original
                changed.replaceSubrange(14..<19, with: Array("HOWDY".utf8))
                do { try changed.write(to: url) } catch { expect(false, "rewrite", "\(error)") }
                t.hexPane?.reload()
            },
            until("a reload searches the new bytes: 1 match") { tab?.findBar.status.stringValue == "1 match" },
            sync {
                guard let t = tab, let pane = t.hexPane else { return }
                pane.hex.select(0..<1)
                t.find(backwards: false)
                t.find(backwards: false)
            },
            until("Find Next goes to the one match left") { tab?.hexPane?.hex.viewport.selection == 3..<8 },
            sync {
                guard let t = tab else { return }
                // Split Editor has no text to split here; a split asked for anyway stays out of the way.
                let panes = t.split.arrangedSubviews
                t.toggleSplit()
                expect(!t.isSplit, "Split Editor does nothing in a hex tab")
                t.splitPanes(focusSecond: false)
                expect(t.split.arrangedSubviews == panes, "a restored split doesn't show the empty editor beside the hex view",
                       "\(t.split.arrangedSubviews.map { Swift.type(of: $0) })")
                t.unsplit()
                expect(t.split.arrangedSubviews == panes, "…nor does unsplitting it")
            },
            sync {
                guard let t = tab else { return }
                t.findBar.onClose?()
                expect(!t.isFindBarOpen && t.window?.firstResponder === t.hexPane?.hex, "closing the find bar returns to the hex view")
                // Open as Text brings the editor back, the sidebar still there.
                t.binaryBar?.button.performClick(nil)
                t.window?.layoutIfNeeded()
                expect(t.hexPane == nil && t.editorArea.superview === t.split && !t.editorArea.isHidden && t.editorArea.frame.width > 200, "Open as Text shows the editor again")
                expect(sidebarShown(t), "the folder sidebar stays after Open as Text")
            },
        ])
        return true
    }
}
