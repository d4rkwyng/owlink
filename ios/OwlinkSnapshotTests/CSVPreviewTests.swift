import XCTest
import UIKit
import CedricCore

@MainActor
final class CSVPreviewTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func editor(_ text: String, extension ext: String = "csv", readOnly: Bool = false) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext))
        doc.language.choose(.csv)
        doc.text = text
        return show(doc, readOnly: readOnly)
    }

    private func show(_ doc: TextDocument, readOnly: Bool = false, phone: Bool = false, pad: Bool? = nil) -> EditorViewController {
        let editor = EditorViewController(document: doc, readModeOnOpen: readOnly)
        if let pad { editor.traitOverrides.userInterfaceIdiom = pad ? .pad : .phone }
        let nav = UINavigationController(rootViewController: editor)
        nav.traitOverrides.horizontalSizeClass = phone ? .compact : .regular
        let window = UIWindow(frame: phone ? CGRect(x: 0, y: 0, width: 402, height: 874) : CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    private func waitForRender(_ grid: CSVPreviewController, after count: Int = 0) async throws {
        let end = ContinuousClock.now + .seconds(60) // a slow GitHub Mac may need long
        while ContinuousClock.now < end {
            if grid.renders > count { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("CSV preview did not finish")
    }

    func testSortAndFieldNavigationKeepSourceUnchanged() async throws {
        let text = "Name,Value\n\"é, x\",10\nbeta,2\n"
        let editor = editor(text)
        XCTAssertTrue(editor.canPerformAction(#selector(EditorViewController.togglePreview), withSender: nil))
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        XCTAssertEqual(grid.data.rows, [["Name", "Value"], ["é, x", "10"], ["beta", "2"]])
        XCTAssertEqual(grid.order, [1, 2])
        let header = try XCTUnwrap(grid.headerForTesting.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "preview.csv.header.1" })
        header.sendActions(for: .primaryActionTriggered)
        try await waitForRender(grid, after: 1)
        XCTAssertEqual(grid.order, [2, 1])
        XCTAssertEqual(header.accessibilityValue, "Ascending")
        XCTAssertTrue(header.accessibilityTraits.contains(.selected))
        let row = grid.tableView(grid.table, cellForRowAt: IndexPath(row: 1, section: 0))
        let field = try XCTUnwrap(row.contentView.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "preview.csv.cell.1.0" })
        field.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(editor.textView.selectedRange.location, (text as NSString).range(of: "é").location)
        XCTAssertEqual(editor.textView.text, text)
        grid.sort(column: 1)
        try await waitForRender(grid, after: 2)
        XCTAssertEqual(grid.order, [1, 2])
        grid.sort(column: 1)
        try await waitForRender(grid, after: 3)
        XCTAssertEqual(grid.order, [1, 2])
        XCTAssertNil(grid.sortColumnForTesting)
        let sortedHeader = try XCTUnwrap(grid.headerForTesting.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "preview.csv.header.1" })
        XCTAssertNil(sortedHeader.accessibilityValue)
    }

    /// The "#" cell above the row numbers restores file order, as on the Mac.
    func testRowNumberHeaderRestoresFileOrder() async throws {
        let text = "Name,Value\nalpha,10\nbeta,2\ngamma,7\n"
        let editor = editor(text)
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        let hash = try XCTUnwrap(grid.headerForTesting.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "preview.csv.header.fileOrder" })
        XCTAssertEqual(hash.configuration?.title, "#")
        XCTAssertTrue(hash.accessibilityTraits.contains(.notEnabled), "nothing to restore yet")
        // A tap while in file order does nothing (no render).
        let before = grid.renders
        hash.sendActions(for: .primaryActionTriggered)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(grid.renders, before)
        grid.sort(column: 1)
        try await waitForRender(grid, after: before)
        XCTAssertEqual(grid.order, [2, 3, 1])
        XCTAssertFalse(hash.accessibilityTraits.contains(.notEnabled))
        hash.sendActions(for: .primaryActionTriggered)
        try await waitForRender(grid, after: before + 1)
        XCTAssertEqual(grid.order, [1, 2, 3])
        XCTAssertNil(grid.sortColumnForTesting)
        XCTAssertEqual(editor.textView.text, text)
        // Column buttons are still one per column, "#" not among them.
        XCTAssertEqual(grid.headerForTesting.subviews.compactMap { $0 as? UIButton }
            .filter { $0.accessibilityIdentifier?.hasPrefix("preview.csv.header.") == true }.count, 3)
    }

    func testTSVFocusJumpsToField() async throws {
        let text = "name\tvalue\nalpha\t7\n"
        let editor = editor(text, extension: "tsv")
        editor.toggleFocusPreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        XCTAssertTrue(editor.focusOn)
        XCTAssertEqual(grid.data.rows, [["name", "value"], ["alpha", "7"]])
        grid.selectField(row: 1, column: 1)
        XCTAssertFalse(editor.focusOn)
        XCTAssertEqual(editor.textView.selectedRange.location, (text as NSString).range(of: "7").location)
    }

    /// `.vcf` is contact cards or genetic variants: a file of variants opens as a table.
    func testAFileOfGeneticVariantsShowsAsATable() async throws {
        let text = "##fileformat=VCFv4.2\n##source=owls\n#CHROM\tPOS\tREF\nchr1\t8810\tA\nchr1\t73082\tN\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".vcf")
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let doc = TextDocument(fileURL: url)
        let opened = await doc.open()
        XCTAssertTrue(opened)
        XCTAssertEqual(doc.language.language, .csv)
        let editor = show(doc)
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        XCTAssertEqual(grid.data.rows, [["#CHROM", "POS", "REF"], ["chr1", "8810", "A"], ["chr1", "73082", "N"]])
        grid.selectField(row: 2, column: 1)
        XCTAssertEqual(editor.textView.selectedRange.location, (text as NSString).range(of: "73082").location)
        XCTAssertEqual(editor.textView.text, text)
        await doc.close()
    }

    func testSwitchingBetweenPreviewLanguagesKeepsPreviewOpen() async throws {
        let editor = editor("name,value\nalpha,7\n")
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        XCTAssertFalse(grid.view.isHidden)
        editor.setLanguage(.markdown)
        XCTAssertTrue(editor.previewOn)
        XCTAssertFalse(try XCTUnwrap(editor.preview?.web).isHidden)
        XCTAssertTrue(grid.view.isHidden)
        editor.setLanguage(.csv)
        XCTAssertTrue(editor.previewOn)
        XCTAssertFalse(grid.view.isHidden)
        XCTAssertTrue(try XCTUnwrap(editor.preview?.web).isHidden)
        editor.setLanguage(.swift)
        XCTAssertFalse(editor.previewOn)
    }

    func testMarkdownPreviewStillOpensWebView() async throws {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md"))
        doc.language.choose(.markdown)
        doc.text = (1...200).map { "Line \($0)\n" }.joined(separator: "\n")
        let editor = EditorViewController(document: doc, readModeOnOpen: false)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = UINavigationController(rootViewController: editor)
        window.makeKeyAndVisible()
        windows.append(window)
        editor.togglePreview()
        XCTAssertTrue(editor.previewOn)
        XCTAssertFalse(try XCTUnwrap(editor.preview?.web).isHidden)
        XCTAssertNil(editor.preview?.csv?.view.window)
    }

    func testTruncationNoticeAndStaleSelection() async throws {
        let editor = editor("h\n" + String(repeating: "row\n", count: 50_002))
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        XCTAssertEqual(grid.table.numberOfRows(inSection: 0), 50_000)
        XCTAssertFalse(grid.note.isHidden)
        XCTAssertTrue(grid.note.text?.contains("50,000") == true)
        var invoked = false
        grid.isSourceCurrent = { false }
        grid.onSelectField = { _, _ in invoked = true }
        editor.textView.text = "changed"
        editor.textViewDidChange(editor.textView)
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        grid.selectField(row: 1, column: 0)
        XCTAssertEqual(editor.textView.selectedRange.location, 0)
        XCTAssertFalse(invoked)
    }

    func testEmptyAndCRLFEmojiSourceJump() async throws {
        let empty = editor("")
        empty.togglePreview()
        let emptyGrid = try XCTUnwrap(empty.preview?.csv)
        try await waitForRender(emptyGrid)
        XCTAssertEqual(emptyGrid.data.rows, [])
        XCTAssertEqual(emptyGrid.table.numberOfRows(inSection: 0), 0)

        let text = "name,value\r\n😀,ok\r\n"
        let document = editor(text)
        document.togglePreview()
        let grid = try XCTUnwrap(document.preview?.csv)
        try await waitForRender(grid)
        grid.selectField(row: 1, column: 0)
        XCTAssertEqual(document.textView.selectedRange.location, (text as NSString).range(of: "😀").location)
    }

    func testUnclosedQuoteAndLargeModeNotes() async throws {
        let editor = editor("name,value\nok,1\nbroken,\"never closes\n")
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        XCTAssertTrue(grid.note.text?.contains("Unclosed quote on line 3") == true)

        let large = "head\n" + String(repeating: "row\n", count: 600_000)
        grid.render(text: large as NSString, fileName: "large.csv", large: true,
                    sourceGeneration: editor.generation, scrollFraction: 0)
        try await waitForRender(grid, after: 1)
        XCTAssertTrue(grid.note.text?.contains("Showing the first") == true)
        XCTAssertTrue(grid.data.truncated)
    }

    func testReadOnlyCellTapDoesNotOpenKeyboard() async throws {
        let editor = editor("name,value\nalpha,1", readOnly: true)
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        grid.selectField(row: 1, column: 1)
        XCTAssertEqual(editor.textView.selectedRange.location, 17)
        XCTAssertFalse(editor.textView.isFirstResponder)
    }

    func testSortTapWhileNewRenderIsParsingAppliesToNewRows() async throws {
        let editor = editor("name,value\nb,2\na,1")
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        let snapshot = "name,value\nc,3\na,1\nb,2" as NSString
        grid.render(text: snapshot, fileName: "x.csv", large: false, sourceGeneration: editor.generation,
                    scrollFraction: 0)
        grid.sort(column: 0)
        try await waitForRender(grid, after: 1)
        XCTAssertEqual(grid.data.rows, [["name", "value"], ["c", "3"], ["a", "1"], ["b", "2"]])
        XCTAssertEqual(grid.order, [2, 3, 1])
        XCTAssertEqual(grid.sourceForTesting as String, snapshot as String)
    }

    private func headerButton(_ grid: CSVPreviewController, _ column: Int) throws -> UIButton {
        try XCTUnwrap(grid.headerForTesting.subviews.compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "preview.csv.header.\(column)" })
    }

    /// Sorting a narrow column cut its heading and lost the arrow.
    func testASortedColumnShowsItsWholeHeadingAndArrow() async throws {
        let editor = editor("Name,Miles,\(String(repeating: "W", count: 60))\nHeron Loop,3.2,1\nFox Hollow,2.1,2\n")
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        grid.sort(column: 1)
        try await waitForRender(grid, after: 1)
        let miles = try headerButton(grid, 1)
        XCTAssertEqual(miles.configuration?.attributedTitle.map { String($0.characters) }, "Miles ↑")
        XCTAssertLessThanOrEqual(miles.intrinsicContentSize.width, miles.bounds.width)
        grid.sort(column: 2)
        try await waitForRender(grid, after: 2)
        let long = try headerButton(grid, 2)
        XCTAssertGreaterThan(long.intrinsicContentSize.width, long.bounds.width, "too long for any column")
        XCTAssertEqual(long.configuration?.titleLineBreakMode, .byTruncatingMiddle, "the arrow at its end stays")
    }

    /// Cedric sat on the last rows of a long file, and they could not be scrolled out from under him.
    func testTheLastRowsScrollClearOfCedric() async throws {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv"))
        doc.language.choose(.csv)
        doc.text = "Name,Miles,Climb,Level\n" + (1...60).map { "Trail \($0),\($0),\($0)0,Easy" }.joined(separator: "\n") + "\n"
        let editor = show(doc, phone: true)
        editor.togglePreview()
        let grid = try XCTUnwrap(editor.preview?.csv)
        try await waitForRender(grid)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        let owl = editor.owlSprite.convert(editor.owlSprite.bounds, to: editor.view)
        XCTAssertTrue(owl.intersects(grid.table.convert(grid.table.bounds, to: editor.view)), "he is over the grid")
        grid.scrollFraction = 1
        grid.table.layoutIfNeeded()
        let last = grid.table.convert(grid.table.rectForRow(at: IndexPath(row: 59, section: 0)), to: editor.view)
        XCTAssertLessThanOrEqual(last.maxY, owl.minY + 0.5)
        editor.togglePreview()
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        XCTAssertEqual(grid.bottomClearance, 0)
    }

    /// iPadOS 26 draws the window's resize handle over the bottom trailing corner.
    func testTheStatusLineEndsBeforeTheWindowHandleOnIPad() throws {
        guard #available(iOS 26.0, *) else { return }
        for pad in [true, false] {
            let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
            doc.text = "one\n"
            let editor = show(doc, pad: pad)
            let end = editor.statusLabel.convert(editor.statusLabel.bounds, to: editor.view).maxX
            if pad { XCTAssertLessThanOrEqual(end, editor.view.bounds.maxX - 40) } else { XCTAssertGreaterThan(end, editor.view.bounds.maxX - 40) }
        }
    }

    /// ios-statuswidth-01: in the narrowest iPad window the caret's line and column are not cut off.
    func testTheStatusLineFitsTheNarrowestIPadWindow() throws {
        guard #available(iOS 26.0, *) else { return }
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt"))
        doc.text = "one\n"
        let editor = show(doc, pad: true)
        let window = try XCTUnwrap(editor.view.window)
        let wide = window.frame.size
        editor.hideKeyboardButton.isHidden = false // as while typing: the fullest the line gets without a word count
        for width in [320, wide.width, 320] {
            window.frame.size.width = width
            window.layoutIfNeeded()
            editor.view.layoutIfNeeded()
            for label in [editor.statusLabel, editor.languageButton.titleLabel, editor.formatButton.titleLabel].compactMap({ $0 }) {
                XCTAssertGreaterThanOrEqual(label.bounds.width + 0.5, label.intrinsicContentSize.width, "\(label.text ?? "") at \(width)")
            }
            XCTAssertLessThanOrEqual(editor.statusLabel.convert(editor.statusLabel.bounds, to: editor.view).maxX, editor.view.bounds.maxX - 40)
        }
    }

    func testSmallGridAndZoomApplyOnlyOnce() async throws {
        let editor = editor("name,value\nalpha,1")
        editor.togglePreview()
        let preview = try XCTUnwrap(editor.preview)
        let grid = try XCTUnwrap(preview.csv)
        try await waitForRender(grid)
        let before = grid.renders
        preview.setZoom(1.5, save: false)
        XCTAssertEqual(grid.renders, before + 1)
        grid.view.frame = CGRect(x: 0, y: 0, width: 100, height: 10)
        grid.view.setNeedsLayout()
        grid.view.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(grid.table.frame.height, 0)
    }
}
