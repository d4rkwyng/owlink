import AppKit
import CedricCore

/// CEDRIC_CHECK=binary (tools-check): a file of bytes 0…255 opens with the
/// "This looks like a binary file" bar and nothing shown; ⌘S does nothing
/// and the file is unchanged; Open Anyway shows it read-only (typing
/// changes nothing, Save still off); Allow Editing makes it a text tab.
/// An Open Anyway whose read fails leaves the tab held (no Allow Editing,
/// no save, the file as it was); the next one, the file readable, shows it.
/// A UTF-16 file and a log with escape codes open as text, with no bar; a
/// .crt of junk bytes is held as binary with no Certificate panel.
@MainActor
extension DevChecks {
    static func binaryCheck(_ name: String, _ app: AppDelegate) -> Bool {
        guard name == "binary" else { return false }
        let bin = dir.appendingPathComponent("binary.bin")
        let bytes = Data((0..<4).flatMap { _ in (0...255).map { UInt8($0) } })
        try? bytes.write(to: bin)
        let utf16 = dir.appendingPathComponent("utf16.txt")
        try? (Data([0xFF, 0xFE]) + "Hello from UTF-16\n".data(using: .utf16LittleEndian)!).write(to: utf16)
        let ansi = write("build.log", String(repeating: "\u{1B}[32mok\u{1B}[0m step done\n", count: 20))
        guard let tab = app.open(bin) else { expect(false, "opened binary.bin"); finish(); return true }
        sized(tab)
        func saveItem() -> NSMenuItem? { menuItem("s", [.command]) }
        // The held bar's button title, read from the app's own bar (BinaryFileBar.show),
        // not a second literal: this check is about which state the bar is in, and the
        // two states' titles must differ (a bar stuck in the wrong state fails here).
        let probe = BinaryFileBar(frame: .zero)
        probe.show(.held(""))
        let heldTitle = probe.button.title
        probe.show(.readOnly)
        let readOnlyTitle = probe.button.title
        expect(!heldTitle.isEmpty && heldTitle != readOnlyTitle, "the held and read-only bars have different buttons",
               "\(heldTitle) / \(readOnlyTitle)")
        var junk: EditorWindowController?
        var steps: [Step] = []
        let steps1: [Step] = [
            sync {
                tab.window?.makeKeyAndOrderFront(nil)
                tab.window?.makeFirstResponder(tab.textView)
                expect(tab.binary == .held(tab.binaryHeldText ?? ""), "binary.bin is held, not shown", "\(String(describing: tab.binary).prefix(40))")
                expect(tab.text.isEmpty, "nothing shown before Open Anyway", "\(tab.text.count) characters")
                expect(tab.binaryBar?.isHidden == false && tab.binaryBar?.button.title == heldTitle,
                       "the bar says so, with \(heldTitle)", tab.binaryBar?.label.stringValue ?? "no bar")
                expect(saveItem().map { app.validateMenuItem($0) } == false, "Save is off")
                key("s", [.command])
                expect((try? Data(contentsOf: bin)) == bytes, "⌘S left the file's bytes alone")
            },
            snapshot("binary-1-held.png"),
            sync {
                // 0.6.1 review: the open skipped the decode, so Open Anyway
                // reads the file now. That read failing (here: no read
                // permission) must leave the tab held. Shown read-only with
                // empty text and marked saved, Allow Editing and ⌘S wrote
                // an empty file over the original (its stamp unchanged).
                expect(tab.binaryHeldText == "", "the open decoded nothing: Open Anyway has the read to do")
                let mode = (try? FileManager.default.attributesOfItem(atPath: bin.path)[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
                chmod(bin.path, 0)
                tab.binaryBar?.button.performClick(nil)
                expect(tab.binary == .held(""), "Open Anyway's read fails: the tab stays held", "\(String(describing: tab.binary).prefix(40))")
                let sheet = tab.window?.attachedSheet
                expect(sheet != nil, "the read error is shown")
                if let sheet { tab.window?.endSheet(sheet) }
                expect(tab.text.isEmpty && !tab.textView.isEditable && !tab.doc.isDirty, "nothing shown, nothing to edit")
                expect(tab.binaryBar?.isHidden == false && tab.binaryBar?.button.title == heldTitle,
                       "the bar still offers \(heldTitle), not Allow Editing", tab.binaryBar?.button.title ?? "no bar")
                tab.allowBinaryEditing()
                expect(tab.binary == .held("") && !tab.textView.isEditable, "Allow Editing does nothing while held")
                expect(saveItem().map { app.validateMenuItem($0) } == false, "Save stays off")
                key("s", [.command])
                expect(!tab.save(), "and save() refuses")
                let size = (try? FileManager.default.attributesOfItem(atPath: bin.path)[.size] as? NSNumber)?.intValue
                expect(size == bytes.count, "the unreadable file keeps its size", "\(size ?? -1) bytes")
                chmod(bin.path, mode)
                // bincheck-02: a look at write access while the mode was 0 can leave the permissions mark on the
                // tab. A user back from Finder or Terminal makes the window key, which unlocks the file.
                tab.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: tab.window))
                expect(tab.fileReadOnly == nil && !tab.fileBlocksTyping,
                       "the window becoming key again unlocks the file",
                       "fileReadOnly \(String(describing: tab.fileReadOnly)), blocksTyping \(tab.fileBlocksTyping)")
                expect(tab.binary == .held(""), "and the tab is still held, nothing shown", "\(String(describing: tab.binary).prefix(40))")
                expect((try? Data(contentsOf: bin)) == bytes, "and its bytes, readable again")
                expect(tab.binaryHeldText == "", "still nothing decoded: the retry reads the file")
            },
            sync {
                tab.binaryBar?.button.performClick(nil)
                expect(tab.binary == .readOnly, "Open Anyway again, the file readable: read-only")
                expect(tab.text.count > 900, "the bytes show as text", "\(tab.text.count) characters")
                expect(!tab.textView.isEditable, "the text view is read-only")
                let before = tab.text
                key("x")
                expect(tab.text == before && !tab.doc.isDirty, "typing changes nothing")
                expect(saveItem().map { app.validateMenuItem($0) } == false, "Save is still off")
                expect(!tab.save() && (try? Data(contentsOf: bin)) == bytes, "and saving writes nothing")
                expect(tab.binaryBar?.button.title == "Allow Editing", "the bar offers Allow Editing")
            },
            snapshot("binary-2-readonly.png"),
            sync {
                tab.binaryBar?.button.performClick(nil)
                expect(tab.binary == .editable && tab.textView.isEditable, "Allow Editing: editable")
                expect(tab.binaryBar?.isHidden == true, "the bar goes")
                expect(saveItem().map { app.validateMenuItem($0) } == true, "Save is on")
                tab.doc.markSaved()
            },
            sync {
                for url in [utf16, ansi] {
                    guard let t = app.open(url) else { expect(false, "opened \(url.lastPathComponent)"); continue }
                    expect(t.binary == nil && t.binaryBar == nil && !t.text.isEmpty, "\(url.lastPathComponent) opens as text, no bar",
                           String(t.text.prefix(30)))
                }
                // A .crt that is neither DER nor PEM: the binary bar, no certificate tab or panel.
                let crt = dir.appendingPathComponent("junk.crt")
                try? bytes.write(to: crt)
                let before = app.certificateTabs.count
                junk = app.open(crt)
                expect(junk?.binary == .held(junk?.binaryHeldText ?? "") && app.certificateTabs.count == before,
                       "junk.crt is held as binary, not a certificate tab")
            },
        ]
        steps += steps1
        let steps2: [Step] = [
            sync {
                // The Certificate panel would open a turn after the open.
                expect(junk?.previewPane == nil, "and gets no Certificate panel")
            },
            sync {
                // Security audit L2: a named pipe and /dev/zero are refused
                // before a byte is read (the check would hang otherwise).
                let fifo = dir.appendingPathComponent("pipe.txt")
                mkfifo(fifo.path, 0o600)
                let count = app.tabs.count
                let start = Date()
                AppDelegate.lastSpecialRefusal = nil
                expect(app.open(fifo) == nil && AppDelegate.lastSpecialRefusal?.contains("named pipe") == true,
                       "a named pipe is refused", AppDelegate.lastSpecialRefusal ?? "-")
                AppDelegate.lastSpecialRefusal = nil
                expect(app.open(URL(fileURLWithPath: "/dev/zero")) == nil && AppDelegate.lastSpecialRefusal?.contains("device") == true,
                       "/dev/zero is refused", AppDelegate.lastSpecialRefusal ?? "-")
                expect(app.tabs.count == count && Date().timeIntervalSince(start) < 1, "no tab, no hang")
                // Security audit M1(b): extreme line and column numbers clamp.
                let t = app.open(utf16)!
                t.goToLine(Int.min, column: Int.min)
                expect(t.textView.selectedRange().location == 0, "line Int.min goes to the start")
                t.goToLine(Int.max, column: Int.max)
                expect(t.textView.selectedRange().location == (t.text as NSString).length, "line Int.max goes to the end",
                       "\(t.textView.selectedRange().location)")
            },
            sync {
                // Security audit L1: saving through a symbolic link writes the
                // target and keeps the link and the target's 0600.
                let target = write("real/secret.env", "A=1\n")
                chmod(target.path, 0o600)
                let link = dir.appendingPathComponent("secret-link.env")
                try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "real/secret.env")
                guard let t = app.open(link) else { expect(false, "opened the link"); return }
                sized(t)
                focus(t)
                t.textView.setSelectedRange(NSRange(location: (t.text as NSString).length, length: 0))
                type("B=2\n")
                key("s", [.command])
                let fm = FileManager.default
                let mode = (try? fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
                expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) == "real/secret.env", "⌘S through a link: still a link")
                expect((try? String(contentsOf: target, encoding: .utf8)) == "A=1\nB=2\n", "the target has the new text")
                expect(mode == 0o600, "and keeps mode 600", String(mode, radix: 8))
                expect(!t.doc.isDirty, "the tab is saved")
            },
        ]
        steps += steps2
        steps += firstOpenAnywayRoundTrip(app)
        steps += restoredBinaryGuess(app)
        run(steps)
        return true
    }
}

@MainActor
extension DevChecks {
    /// A session restores a clean tab by reading its file again
    /// as the tab's kept encoding. A binary file (NULs, an odd length so it
    /// is not UTF-16) holding byte 0x81, which Windows-1252 cannot decode,
    /// kept a Windows-1252 guess; the re-read threw notText and restoreTab
    /// dropped the tab. It must come back, held as binary, file untouched.
    static func restoredBinaryGuess(_ app: AppDelegate) -> [Step] {
        let bytes = Data([0x00, 0x00, 0x81])
        let url = dir.appendingPathComponent("restored-guess.bin")
        try? bytes.write(to: url)
        return [sync {
            let st = SessionTab(path: url.path, encoding: .windows1252)
            let restored = app.restoreTab(st, into: nil) as? EditorWindowController
            expect(restored != nil, "a restored binary tab with an undecodable Windows-1252 guess is not dropped")
            expect(restored?.binaryHeldText != nil, "and it comes back held as binary", "\(String(describing: restored?.binary).prefix(40))")
            expect(restored.map { !$0.doc.isDirty } == true, "clean")
            expect((try? Data(contentsOf: url)) == bytes, "the file's bytes are untouched")
        }]
    }

    /// 0.6.1: the open of a binary-looking file decodes nothing, so the
    /// first Open Anyway is the read that gives the tab its text, encoding
    /// and line breaks. Open Anyway, Allow Editing, ⌘S with nothing typed:
    /// the file byte for byte. A character typed and saved: those bytes
    /// and that character's. A new version reloaded and saved unedited:
    /// that version byte for byte. (bomHeldBinaryReload reloads before
    /// its first Open Anyway, so its held text is never the empty one.)
    static func firstOpenAnywayRoundTrip(_ app: AppDelegate) -> [Step] {
        // A NUL makes each look binary. All are text a save can write back
        // exactly: UTF-8 with CRLF, with LF and no final break, with mixed
        // breaks, and an 8-bit file (0xE9, not valid UTF-8: a guess).
        // `reloads`: the new version is taken silently. The 8-bit case's new bytes
        // are UTF-8, another encoding family than its 8-bit guess, so the clean tab
        // asks instead (DocumentRead.swift formatChanged, EditorWindowController
        // reloadClean): the disk-changed bar, and a save is refused while it stands
        // (HK-47 2026-12-14, bincheck-03: the bar is right, not a silent re-decode).
        let cases: [(name: String, first: Data, shown: String?, then: Data, thenShown: String, reloads: Bool)] = [
            ("first Open Anyway, CRLF", Data("a\0\r\nz\r\n".utf8), "a\0\nz\n", Data("b\0\nc\n".utf8), "b\0\nc\n", true),
            ("first Open Anyway, LF, no final break", Data("a\0\nz".utf8), "a\0\nz", Data("q\0\r\nr\r\n".utf8), "q\0\nr\n", true),
            ("first Open Anyway, mixed breaks", Data("a\0\r\nb\nc\rd\r\n".utf8), "a\0\nb\nc\nd\n", Data("b\0\nc\n".utf8), "b\0\nc\n", true),
            ("first Open Anyway, 8-bit", Data([0x61, 0x00, 0xE9, 0x0A, 0x7A, 0x0A]), nil, Data("b\0\nc\n".utf8), "b\0\nc\n", false),
        ]
        var tabs: [String: EditorWindowController] = [:]
        var textBefore: [String: String] = [:]
        var steps: [Step] = []
        for (i, c) in cases.enumerated() {
            let url = dir.appendingPathComponent("first-anyway-\(i).bin")
            try? c.first.write(to: url)
            func disk() -> Data { (try? Data(contentsOf: url)) ?? Data() }
            steps.append(sync {
                guard let tab = app.open(url) else { expect(false, "\(c.name): opens"); return }
                tabs[c.name] = tab
                expect(tab.binaryHeldText == "", "\(c.name): held, nothing decoded yet", "\(String(describing: tab.binary).prefix(40))")
                tab.binaryBar?.button.performClick(nil)
                expect(tab.binary == .readOnly && !tab.text.isEmpty && (c.shown == nil || tab.text == c.shown), "\(c.name): Open Anyway reads and shows it",
                       tab.text.debugDescription)
                expect(!tab.doc.isDirty && !tab.save() && disk() == c.first, "\(c.name): read-only, nothing saved")
                tab.binaryBar?.button.performClick(nil)
                expect(tab.binary == .editable && !tab.doc.isDirty, "\(c.name): Allow Editing, clean")
                let saved = tab.save()
                expect(saved && disk() == c.first, "\(c.name): saved unedited, byte for byte", "saved \(saved): \([UInt8](disk()))")
                focus(tab)
                tab.textView.setSelectedRange(NSRange(location: (tab.text as NSString).length, length: 0))
                type("!")
                let again = tab.save()
                expect(again && disk() == c.first + Data("!".utf8), "\(c.name): a typed character saved, the rest byte for byte",
                       "saved \(again): \([UInt8](disk()))")
                // A new version from another program: a clean tab reloads it.
                let next = url.appendingPathExtension("next")
                try? c.then.write(to: next)
                _ = rename(next.path, url.path)
                textBefore[c.name] = tab.text
                tab.reloadIfChangedOnDisk()
            })
            if c.reloads {
                steps.append(waitFor("\(c.name): the new version is reloaded") { tabs[c.name]?.text == c.thenShown })
                steps.append(sync {
                    guard let tab = tabs[c.name] else { expect(false, "\(c.name): has its tab"); return }
                    expect(tab.binary == .editable && !tab.doc.isDirty, "\(c.name): reloaded clean, still a text tab")
                    let saved = tab.save()
                    expect(saved && disk() == c.then, "\(c.name): reloaded and saved unedited, byte for byte", "saved \(saved): \([UInt8](disk()))")
                })
            } else {
                steps.append(waitFor("\(c.name): the disk-changed bar shows") {
                    guard let tab = tabs[c.name] else { return false }
                    return tab.diskFormatChanged && tab.diskBar?.isHidden == false
                })
                steps.append(sync {
                    guard let tab = tabs[c.name] else { expect(false, "\(c.name): has its tab"); return }
                    // (a) the bar says the file is now another kind, and the tab still has the old text.
                    let want = DiskChangeNotice.text(name: tab.doc.displayName, dirty: false, formatChanged: true)
                    expect(tab.diskBar?.label.stringValue == want, "\(c.name): the bar says it is now a different kind of file",
                           tab.diskBar?.label.stringValue ?? "no bar")
                    expect(tab.text == textBefore[c.name] && tab.text != c.thenShown, "\(c.name): the tab still has the old text",
                           tab.text.debugDescription)
                    expect(tab.binary == .editable && !tab.doc.isDirty, "\(c.name): clean, still a text tab (not reloaded)")
                    // (b) the save is refused and the disk keeps the other program's bytes.
                    let saved = tab.save()
                    expect(!saved && disk() == c.then, "\(c.name): the save is refused, the other program's bytes kept",
                           "saved \(saved): \([UInt8](disk()))")
                    // (c) what the refusal did: askSaveConflict's sheet (cleanSaveAction .askConflict).
                    let texts = sheetTexts(tab)
                    expect(tab.window?.attachedSheet != nil && sheetButton(tab, EditorWindowController.conflictKeep) != nil,
                           "\(c.name): the refused save asks with the conflict sheet", texts.joined(separator: " | "))
                    print("check: note: \(c.name): conflict sheet: \(texts.joined(separator: " | "))")
                    if let sheet = tab.window?.attachedSheet { tab.window?.endSheet(sheet) }
                })
            }
        }
        return steps
    }
}

extension EditorWindowController {
    /// The text waiting for Open Anyway (checks).
    var binaryHeldText: String? { if case .held(let t) = binary { return t } else { return nil } }
}
