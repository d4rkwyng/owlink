import Foundation
import Testing
@testable import CedricCore

/// The Mac app target has no unit tests: what it does with a refusal, a
/// viewer tab or a replaced file is read from its source.
struct MacAppWiringTests {
    /// One function of a source file, from its declaration to the next
    /// line that closes it at the same depth.
    private func body(_ declaration: String, in file: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
        let start = try #require(source.range(of: declaration), "\(declaration) in \(file)")
        let end = try #require(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        return String(source[start.lowerBound..<end.lowerBound])
    }

    /// astra-88: "Replaced 3" over a locked file whose text hadn't changed.
    @Test func replaceAllSaysReplacedOnlyWhenItWas() throws {
        #expect(FindEngine.replaceAllStatus(count: 3, applied: true) == "Replaced 3")
        let refused = FindEngine.replaceAllStatus(count: 3, applied: false)
        #expect(refused.contains("nothing was replaced"))
        #expect(!refused.contains("3"))
        let all = try body("private func finishReplaceAll(", in: "Sources/CedricApp/EditorWindowController.swift")
        #expect(all.contains("let applied = replaceAsOneStep("))
        #expect(all.contains("replaceAllStatus(count: plan.count, applied: applied)"))
        let one = try body("private func replaceOne()", in: "Sources/CedricApp/EditorWindowController.swift")
        #expect(one.contains("guard textView.isEditable else"))
    }

    /// astra-45: with only a PDF, picture or Office tab open, File › Open
    /// Folder asked for a folder and then did nothing.
    @Test func openFolderDocksInAViewerTab() throws {
        let file = "Sources/CedricApp/FolderSidebar.swift"
        let open = try body("func openFolder(_ url: URL", in: file)
        #expect(open.contains("dock != nil || canDockFolder"))
        #expect(open.contains("dock != nil || self.canDockFolder"))
        #expect(open.contains("dockFolder(s)"))
        #expect(!open.contains("tabs.last"))
        let dock = try body("func dockFolder(", in: file)
        #expect(dock.contains("currentViewerTab"))
        #expect(dock.contains("viewerTabs.last"))
    }

    /// astra-89: Print on a file shown as hex printed empty pages.
    @Test func printIsOffForAFileShownAsHex() throws {
        #expect(try body("func printText()", in: "Sources/CedricApp/Printing.swift").contains("hexPane == nil"))
        let menu = try body("func validateMenuItem(", in: "Sources/CedricApp/AppDelegate.swift")
        let print = try #require(menu.range(of: "case #selector(printDocument(_:)):"))
        #expect(menu[print.upperBound...].prefix(200).contains("tab?.hexPane == nil"))
    }

    /// astra-54: the password sheet unlocked and showed the document it was
    /// opened for, though the file had been replaced meanwhile.
    @Test func thePasswordOpensThePDFOfNow() throws {
        let ask = try body("private func askPassword(retry: Bool)", in: "Sources/CedricApp/PDFTab.swift")
        let sheet = try #require(ask.range(of: "beginSheetModal"))
        let after = ask[sheet.upperBound...]
        let now = try #require(after.range(of: "let doc = self.pdfDocument"))
        let unlock = try #require(after.range(of: "doc.unlock("))
        #expect(now.lowerBound < unlock.lowerBound)
    }

    /// astra-225: after the PDF was read again from disk, the find bar kept
    /// the old file's match count.
    @Test func aReloadedPDFIsSearchedAgain() throws {
        let file = "Sources/CedricApp/PDFTab.swift"
        #expect(try body("private func attach(", in: file).contains("recountMatches()"))
        #expect(try body("private func teardownView()", in: file).contains("findBar.status.stringValue = \"\""))
        let recount = try body("private func recountMatches()", in: file)
        #expect(recount.contains("beginFindString("))
        #expect(!recount.contains("select("), "the page stays where the reader was")
    }

    /// astra-382: the find bar kept the count of the text before an edit.
    @Test func anEditCountsTheMatchesAgain() throws {
        let file = "Sources/CedricApp/EditorWindowController.swift"
        #expect(try body("func textDidChange(", in: file).contains("scheduleFindRecount()"))
        let schedule = try body("private func scheduleFindRecount()", in: file)
        #expect(schedule.contains("startFind(.recount)"))
        // Not built for a tab that never searched.
        #expect(schedule.contains("isFindBarOpen") && !schedule.contains("findBar.isHidden"))
        // "Replaced 3" isn't counted over.
        #expect(try body("private func finishReplaceAll(", in: file).contains("findRecount?.cancel()"))
        #expect(try body("private func finishFind(", in: file).contains("case .recount: break"))
    }

    /// astra-581, in the app: a refused copy leaves the clipboard alone.
    @Test func aRefusedHexCopyLeavesTheClipboard() throws {
        let copy = try body("private func copySelection(ascii: Bool)", in: "Sources/CedricApp/HexView.swift")
        let refused = try #require(copy.range(of: "case .failure"))
        let clear = try #require(copy.range(of: "clearContents()"))
        #expect(refused.lowerBound < clear.lowerBound)
    }

    /// astra-176: a file put back from a backup has an older date.
    @Test func viewersReadAFileWithAnOlderDateAgain() throws {
        for name in ["PDFTab", "ImageTab", "CertificateTab", "MediaTab", "OfficeTab", "ZipTab"] {
            let reload = try body("func reloadIfChangedOnDisk()", in: "Sources/CedricApp/\(name).swift")
            #expect(reload.contains("mod != known"), "\(name)")
        }
    }

    /// astra-186: the "was deleted" bar stayed after Undo Move to Trash.
    @Test func aRestoredFilesViewerDropsItsDeletedBar() throws {
        let file = "Sources/CedricApp/ViewerTabs.swift"
        #expect(try body("func followRename(_ url: URL)", in: file).contains("?.hideMissing()"))
        #expect(try body("func hideMissing()", in: file).contains("missing.isHidden = true"))
    }

    /// astra-163: a hex tab has no text, so it compared as an empty file.
    @Test func compareWithOffersNoHexTabs() throws {
        #expect(try body("@objc func compareWithMenu(", in: "Sources/CedricApp/EditorTools.swift").contains("$0.hexPane == nil"))
    }

    /// astra-431: a text tool was on in a read-only tab, where it only beeps.
    @Test func textToolsAreOffInAReadOnlyTab() throws {
        let validate = try body("func validateToolItem(", in: "Sources/CedricApp/EditorTools.swift")
        #expect(validate.contains("textView.isEditable == true"))
    }

    /// astra-280, on the Mac: Tab in a table that is lined up already.
    @Test func anEditThatChangesNothingIsNoUndoStep() throws {
        let apply = try body("func apply(_ edit: TextEdit, actionName: String", in: "Sources/CedricApp/EditingFeatures.swift")
        #expect(apply.contains("if !unchanged || bookmarks != nil {"))
    }

    /// astra-568, on the Mac.
    @Test func reflowEditsOnlyTheChangedLines() throws {
        let tool = try body("func applyTextTool(_ tool: TextTool)", in: "Sources/CedricApp/EditorTools.swift")
        #expect(tool.contains("HardWrap.changedLines("))
    }

    /// astra-617: two open tabs were compared on the main thread.
    @Test func comparingTwoTabsRunsInTheBackground() throws {
        let compare = try body("func showCompare(_ left: EditorWindowController", in: "Sources/CedricApp/EditorTools.swift")
        #expect(compare.contains("compareInBackground(host: left"))
    }

    /// astra-433: Checkbox's shortcut was shown with a line break.
    @Test func returnHasASymbolInTheShortcutList() throws {
        #expect(try body("static func name(_ i: NSMenuItem)", in: "Sources/CedricApp/HelpMenu.swift").contains("case 13?, 3?: s += \"\u{21A9}\""))
    }

    /// astra-716: "Preparing preview…" stayed after Cancel.
    @Test func cancellingAPreviewClearsItsStatus() throws {
        let cancel = try body("@objc func cancelPreview()", in: "Sources/CedricApp/FindInFilesPanel.swift")
        #expect(cancel.contains("if planning != nil { status.stringValue = \"\" }"))
    }

    /// astra-201: a PDF that is gone "may be scanned images".
    @Test func aPDFThatIsGoneIsNotCalledAScan() throws {
        let open = try body("@objc func openAsText(", in: "Sources/CedricApp/PDFTab.swift")
        let gone = try #require(open.range(of: "guard opened else")), scan = try #require(open.range(of: "scanned images"))
        #expect(gone.lowerBound < scan.lowerBound)
    }

    /// astra-29: `cedric -w` with more files than Owlink counts waited for good.
    @Test func aWaitThatIsOneTooManyEnds() throws {
        let add = try body("func addWaiter(_ marker: String, forID id: UUID)", in: "Sources/CedricApp/CLIWait.swift")
        #expect(add.contains("< Self.waiterLimit else { CLIHandoff.remove(h); return }"))
    }

    /// astra-118, in the app.
    @Test func goToLineNeverStopsInsideACharacter() throws {
        let go = try body("func goToLine(", in: "Sources/CedricApp/EditorWindowController.swift")
        #expect(go.contains("lineIndex.offset(line: line, column: column, in: textView.string as NSString)"))
    }

    /// astra-238: line endings and encoding picked in the menus had no undo step.
    @Test func aPickedFormatIsAnUndoStep() throws {
        let editor = "Sources/CedricApp/EditorWindowController.swift"
        #expect(try body("@objc func pickLineEndingMenu(_ sender: NSMenuItem)", in: "Sources/CedricApp/AppDelegate.swift").contains("convertLineEndingsWithUndo(to: le)"))
        #expect(try body("@objc func pickLineEnding(_ sender: NSMenuItem)", in: editor).contains("convertLineEndingsWithUndo(to: le)"))
        #expect(try body("func convertEncoding(to enc: TextEncoding)", in: editor).contains("registerFormatUndo(back: old"))
        #expect(try body("private func registerFormatUndo(", in: editor).contains("noteFormatRestored(to: mark)"))
    }

    /// astra-126: the change marks compared with HEAD's text in the old encoding.
    @Test func reopeningWithAnEncodingReadsTheGitTextAgain() throws {
        #expect(try body("func reopen(with enc: TextEncoding)", in: "Sources/CedricApp/EditorWindowController.swift").contains("gitState?.reopenedWithEncoding()"))
        #expect(try body("    func refresh()", in: "Sources/CedricApp/GitIntegration.swift").contains("baseText != nil && !decodeBaseAgain ? baseBlob : nil"))
    }

    /// astra-182 and astra-870, in the app.
    @Test func renamesAndPipedTextReachTheSession() throws {
        #expect(try body("func folderItemRenamed(", in: "Sources/CedricApp/FolderSidebar.swift").contains("ClosedTabs.follow(&closedTabs"))
        let url = try body("@objc func handleURL(", in: "Sources/CedricApp/AppDelegate.swift")
        #expect(url.contains("pipedFiles.append((h, doc))"))
        #expect(try body("func saveSession(sync: Bool", in: "Sources/CedricApp/AppDelegate.swift").components(separatedBy: "removeSavedPipedFiles()").count == 3)
    }

    /// astra-40: each restored window was made key in turn, so the back one ended in front.
    @Test func restoredWindowsGoBehindTheFrontOne() throws {
        let order = try body("private func orderInAlone(", in: "Sources/CedricApp/AppDelegate.swift")
        #expect(order.contains("window.order(.below, relativeTo: behind.windowNumber)"))
        let all = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/CedricApp/AppDelegate.swift"), encoding: .utf8)
        #expect(all.contains("orderInAlone(host, behind: behind)\n            behind = host"))
    }

    /// astra-131: Close Window with a detached preview in front closed its tab's whole window.
    @Test func closeWindowClosesTheDetachedPreviewInFront() throws {
        let close = try body("@objc func closeWindow(", in: "Sources/CedricApp/FileCommands.swift")
        let preview = try #require(close.range(of: "previewWindow?.window === key"))
        let group = try #require(close.range(of: "closeDocumentWindows(in: w)"))
        #expect(preview.lowerBound < group.lowerBound)
    }

    /// astra-90: the comparison is drawn by hand, so it has to say what it shows.
    @Test func aComparisonCanBeReadAloud() throws {
        let view = "Sources/CedricApp/CompareView.swift"
        #expect(try body("private lazy var reading", in: view).contains("accessibilityValue() -> Any? { reading.text }"))
    }

    /// astra-363: after a scanned page with no text, Find in a PDF went back to the document's start.
    @Test func pdfFindSkipsPagesWithoutText() throws {
        let start = try body("private func startSelection()", in: "Sources/CedricApp/PDFTab.swift")
        #expect(start.contains("for i in stride(from: index - 1, through: 0, by: -1)"))
    }

    /// astra-432: the shortcuts list kept what the menus held the first time it was opened.
    @Test func theShortcutsListIsReadAgainEachTime() throws {
        let show = try body("@objc func showKeyboardShortcuts(", in: "Sources/CedricApp/HelpMenu.swift")
        let list = try #require(show.range(of: "MenuShortcuts.list()"))
        let shown = try #require(show.range(of: "if let w = ShortcutsWindow.shared"))
        #expect(list.lowerBound < shown.lowerBound)
        #expect(show.contains("tv.string = body"))
    }

    /// astra-211: coloring after a far jump goes a slice at a time.
    @Test func coloringAFarJumpIsSliced() throws {
        let color = try body("func colorViewport(", in: "Sources/CedricApp/SyntaxColorizer.swift")
        #expect(color.contains("engine.readyLines(todo, in: text, index: index, budget: Self.scanBudget)"))
        #expect(color.contains("if ready != todo { scheduleViewport() }"))
    }

    /// astra-885: Ask AI Now that ended without a hint said nothing.
    @Test func askAINowSaysWhyThereIsNoHint() throws {
        let hub = "Sources/CedricApp/Owl/OwlHub.swift"
        #expect(try body("ai.onThinking = {", in: hub).contains("self?.askedCheckEnded(id, outcome)"))
        let ended = try body("private func askedCheckEnded(", in: hub)
        #expect(ended.contains("LocalAIOwlBridge.askedCheckNote(outcome)"))
        #expect(ended.contains("owl.showNotice("))
    }

    /// astra-721: Escape worked only in the question field, and the keyboard
    /// was left nowhere after Apply or Skip was pressed with it.
    @Test func askCedricKeepsTheKeyboard() throws {
        let file = "Sources/CedricApp/Owl/OwlChatPanel.swift"
        #expect(try body("init(tab: EditorWindowController) {", in: file).contains("window.onEscape = { [weak self] in self?.escape() }"))
        #expect(try body("override func keyDown(with event: NSEvent)", in: file).contains("event.keyCode == 53"))
        #expect(try body("private func remove(_ c: OwlEditCard)", in: file).contains("if hadFocus { panel.makeFirstResponder(input) }"))
    }

    /// astra-277, on the Mac: typing over the word shown keeps the caret there.
    @Test func fixTyposLeavesTheCaretToTyping() throws {
        let file = "Sources/CedricApp/SpellStepPanel.swift"
        #expect(try body("private func reveal()", in: file).contains("if !typingOn {"))
        #expect(try body("func textEdited(", in: file).contains("self.typingOn = self.tab?.window?.isKeyWindow == true"))
        for action in ["change", "changeAll", "skip", "ignoreAll", "learn"] {
            #expect(try body("@objc func \(action)(_ sender: Any?)", in: file).contains("typingOn = false"), "\(action)")
        }
    }

    /// opus-24: a repository's `.git` on a volume that doesn't answer is never opened on the main thread.
    @Test func theGitFolderIsOpenedOffTheMainThread() throws {
        let start = try body("init(location: GitLocation)", in: "Sources/CedricApp/GitIntegration.swift")
        #expect(start.contains("FolderEventWatch(path: location.gitDir.path)") && !start.contains("open(location"))
    }

    /// astra-320: digits of any script, and a column is never taken for the line.
    @Test func goToLineReadsItsFieldWithGoToLineParse() throws {
        #expect(try body("@objc func goToLinePrompt(_ sender: Any?)", in: "Sources/CedricApp/EditorWindowController.swift").contains("GoToLine.parse(field.stringValue)"))
        #expect(try body("@objc func goToLine()", in: "ios/Owlink/EditorViewController.swift").contains("GoToLine.parse("))
    }

    /// astra-183, astra-292, astra-360, a2-02 and a2-04, in the app.
    @Test func smallFixesAreWired() throws {
        #expect(try body("func openResult(", in: "Sources/CedricApp/EditorTools.swift").contains("if r.isStill(at: range"))
        let split = "Sources/CedricApp/SplitEditor.swift"
        #expect(try body("var sessionSplit: SplitEditorState?", in: split).contains("selection: s.second.textView.selectedRange()"))
        #expect(try body("func restoreSplit(", in: split).contains("st.selection"))
        #expect(try body("private func print()", in: "Sources/CedricApp/MarkdownExport.swift").contains("contentEnd: end)"))
        #expect(try body("private func finished(", in: "Sources/CedricApp/FindInFilesPanel.swift").contains("s.skippedUnreadable > 0"))
        let office = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/CedricApp/OfficeTab.swift"), encoding: .utf8)
        #expect(office.contains("limit.asTextMessage(name: url.lastPathComponent)"))
    }

    /// astra-336, astra-580 and astra-839, in the app.
    @Test func sidewaysScrollMissingBinaryAndLockedFixAreWired() throws {
        let writing = "Sources/CedricApp/WritingMode.swift"
        #expect(try body("func wireWriting(", in: writing).contains("if !self.wrapsLines { self.showSideways(range, in: pane) }"))
        #expect(try body("private func showSideways(", in: writing).contains("Typewriter.horizontalTarget("))
        let bar = try body("func showMissingBar()", in: "Sources/CedricApp/DiskChange.swift")
        #expect(bar.contains("if !held, doc.markDirtyForMissing()"))
        #expect(bar.contains("BinaryHeldPolicy.missingMessage("))
        #expect(try body("func applyPresented()", in: "Sources/CedricApp/Owl/OwlController.swift").contains("guard tv.isEditable else {"))
    }

    /// astra-480: a picture question on an SVG also read a picture file beside it.
    @Test func aPictureQuestionLooksOnlyAtTheDocument() throws {
        let load = try body("private static func load(", in: "Sources/CedricApp/Owl/OwlPictureSource.swift")
        #expect(load.contains("baseURL: nil)"))
    }

    /// cedric-scope-02: typing a change request changes the chip.
    @Test func theAskChipFollowsATypedChangeRequest() throws {
        let typed = try body("func controlTextDidChange(", in: "Sources/CedricApp/Owl/OwlChatPanel.swift")
        #expect(typed.contains("asksForChange(input.stringValue)") && typed.contains("!running { refresh() }"))
        let refresh = try body("    func refresh() {", in: "Sources/CedricApp/Owl/OwlChatPanel.swift")
        #expect(refresh.contains("previewLabel($0, question: input.stringValue)"))
    }

    /// astra-502: the log repeated the file's name and the path of its kept text.
    @Test func aRecoveryProblemIsLoggedWithoutItsText() throws {
        let note = try body("func noteRecoveryProblem(", in: "Sources/CedricApp/AppDelegate.swift")
        let line = try #require(note.components(separatedBy: "\n").first { $0.contains("standardError") })
        #expect(!line.contains("\\("), "\(line)")
        #expect(note.contains("recoveryProblems.append(text)"), "GUARD: the window still says it")
    }

    /// astra-191, in the app: opening looks for the same file by another name before it makes a tab.
    @Test func openingLooksForTheSameFileByAnotherName() throws {
        let open = try body("func open(_ url: URL, asText: Bool = false, background: Bool = false,", in: "Sources/CedricApp/AppDelegate.swift")
        let same = try #require(open.range(of: "SameFile.index(of: std"))
        let read = try #require(open.range(of: "if let pending = backgroundOpens[std]"))
        #expect(same.lowerBound < read.lowerBound)
    }

    /// astra-886: ⌘E then ⌘G with the bar hidden only showed the bar.
    @Test func findNextStepsWithTheBarHidden() throws {
        let plain = FindOptions()
        #expect(!FindEngine.stepNeedsBar(hidden: true, query: "owl", options: plain))
        #expect(!FindEngine.stepNeedsBar(hidden: false, query: "owl", options: plain))
        #expect(FindEngine.stepNeedsBar(hidden: true, query: "", options: plain))
        #expect(FindEngine.stepNeedsBar(hidden: false, query: "", options: plain))
        var pattern = FindOptions()
        pattern.regex = true
        #expect(FindEngine.stepNeedsBar(hidden: true, query: "(", options: pattern), "the bar says what is wrong")
        #expect(!FindEngine.stepNeedsBar(hidden: false, query: "(", options: pattern), "already up: it says so itself")
        let step = try body("    func find(backwards: Bool) {", in: "Sources/CedricApp/EditorWindowController.swift")
        #expect(step.contains("FindEngine.stepNeedsBar(hidden: findBar.isHidden"))
    }

    /// astra-743: the "changed on disk" bar said nothing of edits made after it came up.
    @Test func theDiskBarFollowsTheTabsUnsavedState() throws {
        let edit = try body("    func textDidChange(_ notification: Notification) {", in: "Sources/CedricApp/EditorWindowController.swift")
        let turned = try #require(edit.range(of: "if wasDirty != doc.isDirty {"))
        let bar = try #require(edit.range(of: "diskBar?.isHidden == false { showDiskBar() }"))
        #expect(turned.lowerBound < bar.lowerBound)
        #expect(DiskChangeNotice.text(name: "a", dirty: true, formatChanged: false).contains("unsaved edits"))
    }

    /// astra-334: the Mac's daily words follow the time zone (DailyWordTests checks it for iPhone and iPad).
    @Test func dailyWordsFollowTheTimeZone() throws {
        let made = try body("    init(defaults: UserDefaults = .standard, calendar: Calendar", in: "Sources/CedricApp/DailyWords.swift")
        #expect(made.contains("calendar: Calendar = .autoupdatingCurrent"))
    }

    /// astra-723: Preview Replace locked the field that had the keyboard, and nothing had it after that.
    @Test func preparingAPreviewMovesTheKeyboardToCancelAndSaysSo() throws {
        let preview = try body("func previewReplace()", in: "Sources/CedricApp/FindInFilesPanel.swift")
        #expect(preview.contains("makeFirstResponder(cancelPreviewButton)"))
        #expect(preview.contains("announcementRequested"))
        let update = try body("func updateReplaceControls()", in: "Sources/CedricApp/FindInFilesPanel.swift")
        #expect(update.contains("window?.makeFirstResponder(replaceField)"))
    }

    /// An XML property list that another app rewrote as a binary one: ⌘Z brings the XML back, and ⌘S must save it. The
    /// tab therefore stays a binary property list through the undo. When the undo took that back too, the guards that
    /// keep text off a binary property list refused every save (found in a VM before 0.7.6 shipped).
    @Test func textFromBeforeAReloadIntoABinaryPlistCanBeSaved() throws {
        let doc = "Sources/CedricApp/EditorDocument.swift"
        let undoTakesItBack = try body("func restore(_ f: DocumentFormat)", in: doc).contains("isBinaryPlist")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("undo-plist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.plist")
        let before = String(decoding: try PropertyListSerialization.data(fromPropertyList: ["who": "alpha"], format: .xml, options: 0), as: UTF8.self)
        try PropertyListSerialization.data(fromPropertyList: ["who": "beta"], format: .binary, options: 0).write(to: url)
        let read = try #require(PlistFile.load(url))
        let tabIsBinaryPlist = !undoTakesItBack
        try BinaryHeldPolicy.checkBeforeWrite(to: url, tabFile: url, binaryBlocksSave: false, confirmedReplace: false,
                                              editingAllowed: false, tabIsBinaryPlist: tabIsBinaryPlist)
        try PlistFile.guardSave(to: url, tabIsBinaryPlist: tabIsBinaryPlist)
        let saved = try PlistFile.binaryData(fromXMLText: before, original: (read.data, read.text))
        #expect(try PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: String] == ["who": "alpha"])
    }

    /// The spell checker gets a piece of the document, and Check Document Now looks at all of it (`SpellScan`).
    @Test func theSpellCheckerIsAskedAboutAPieceOfTheText() throws {
        let file = "Sources/CedricApp/Spelling.swift"
        #expect(try body("static func misspellings(in ns: NSString", in: file).contains("SpellScan.misspellings(in: ns, scope: s)"))
        let next = try body("func selectNext()", in: file)
        #expect(next.contains("SpellScan.next(in: ns") && !next.contains("500_000"))
    }

    /// astra-429: Open Quickly found no headings while a detached preview's window was in front.
    @Test func openQuicklyKnowsTheDocumentOfADetachedPreview() throws {
        let file = "Sources/CedricApp/CommandPalette.swift"
        #expect(try body("private static func tab(of window: NSWindow?)", in: file).contains("PreviewWindowController)?.tab"))
        #expect(try body("private func headingRows(", in: file).contains("Self.tab(of: parent)"))
    }

    /// astra-232: a failed download's partial file could be deleted nowhere in Settings.
    @Test func settingsOfferToDeleteWhatAFailedDownloadLeft() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        #expect(try source("Sources/CedricApp/Owl/BuiltInModelsView.swift").contains("if downloads.store.failedWithPart(state, model)"))
        #expect(try source("ios/Owlink/SettingsView.swift").contains("case .failed where models.leftAPart(m):"))
    }

    /// astra-215: both ways to save elsewhere ask `PlistFile.savesAsBinary`, and the tab then is what was written.
    @Test func savingElsewhereDecidesWhetherItIsABinaryPlist() throws {
        let write = try body("func write(_ text: String, to url: URL", in: "Sources/CedricApp/EditorDocument.swift")
        #expect(write.contains("let asPlist = PlistFile.savesAsBinary(") && write.contains("tabIsBinaryPlist: asPlist)")
                && write.contains("isBinaryPlist = asPlist"))
        let copy = try body("func saveCopy()", in: "Sources/CedricApp/EditorWindowController.swift")
        #expect(copy.contains("let asPlist = PlistFile.savesAsBinary(") && copy.contains("asBinaryPlist: asPlist)"))
    }

    /// TextKit can loop forever when asked what is at a point below the text's end (the layouthang check).
    @Test func theVisibleRangeNeverAsksBelowTheText() throws {
        let range = try body("var visibleCharacterRange", in: "Sources/CedricApp/EditorTextView.swift")
        #expect(range.contains("textLayoutFragment(for: top)") && !range.contains("textLayoutFragment(for: bottom)"))
        #expect(range.contains("enumerateTextLayoutFragments(from: first.rangeInElement.location"))
        // Nor lays anything out: a long document then no longer scrolled to its end.
        #expect(range.contains("options: []") && range.contains("state == .layoutAvailable") && !range.contains(".ensuresLayout"))
    }

    /// astra-278, in the app: both Fix Typos panels say whether the text
    /// can be changed when they add what a scan found.
    @Test func fixTyposAsksBeforeEachLaterChange() throws {
        for file in ["Sources/CedricApp/SpellStepPanel.swift", "ios/Owlink/FixTypos.swift"] {
            #expect(try body("private func scan(_ chunk: NSRange)", in: file).contains("stepper.add(found, canChange: canEdit)"))
        }
    }
}

#if os(macOS)   // Process
/// astra-44: `cedric +2026-notes.md summary.md` took the first file for a
/// line number and opened only the second, at line "2026-notes.md".
@Suite(.offPool) struct LauncherLineArgumentTests {
    private func urls(_ arguments: [String]) throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("cedric-line-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [root.appendingPathComponent("Scripts/cedric").path] + arguments
        p.currentDirectoryURL = home
        p.environment = ["HOME": home.path, "CEDRIC_DRY_RUN": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    @Test func aFileNameThatStartsWithPlusAndADigitIsOpened() throws {
        let urls = try urls(["+2026-notes.md", "summary.md"])
        #expect(urls.count == 2)
        #expect(urls.first?.contains("2026-notes.md") == true)
        #expect(urls.first?.contains("path=") == true)
        #expect(urls.allSatisfy { !$0.contains("&line=") })
    }

    @Test func aLineNumberBeforeTheFileStillWorks_GUARD() throws {
        let urls = try urls(["+42", "summary.md", "other.md"])
        #expect(urls.count == 2)
        #expect(urls.first?.contains("summary.md&line=42") == true)
        #expect(urls.last?.contains("&line=") == false)
    }
}
#endif
