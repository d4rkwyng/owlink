import UIKit
import XCTest
import CedricCore

/// The CSV grid must keep a real height when the preview's Focus/Detach
/// header is visible. Pinning the grid to that floating stack's bottom
/// (30af00b) stretched the stack and left the grid at height 0.
///
/// The grid's view now fills the preview's safe area and is not tied to
/// the header; its own top safe-area inset moves the column titles and rows
/// below the buttons. So these tests check the grid's content (not the
/// grid's view) against the buttons.
@MainActor
final class CSVGridLayoutTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var temps: [URL] = []

    override func tearDown() {
        windows.forEach { $0.isHidden = true; $0.rootViewController = nil }
        windows = []
        for t in temps { try? FileManager.default.removeItem(at: t) }
        temps = []
        super.tearDown()
    }

    /// A control row at default Dynamic Type: a button with 7 pt insets and
    /// a footnote symbol is about 30 pt; anything near this is not stretched.
    private let compactRow: CGFloat = 80

    /// Frames are compared in points after Auto Layout rounds them to
    /// pixels, so edges that touch may differ by a fraction of a point.
    private let epsilon: CGFloat = 0.5

    private static let standardSize = CGSize(width: 800, height: 600)
    private static let twoColumns = "name,value\n" + (1...100).map { "row\($0),\($0)" }.joined(separator: "\n") + "\n"
    /// A first column wide enough (its title is past the 48-character
    /// measure) to run under the top trailing corner of a narrow window.
    private static let wideFirstColumn = String(repeating: "W", count: 60) + ",value\n"
        + (1...100).map { "row\($0),\($0)" }.joined(separator: "\n") + "\n"

    @discardableResult
    private func host(_ vc: UIViewController, size: CGSize = CSVGridLayoutTests.standardSize,
                      contentSize: UIContentSizeCategory? = nil) -> UIWindow {
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        if let contentSize { window.traitOverrides.preferredContentSizeCategory = contentSize }
        window.rootViewController = vc
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return window
    }

    private func waitForRender(_ grid: CSVPreviewController) async throws {
        let end = ContinuousClock.now + .seconds(60) // a slow GitHub Mac may need long
        while ContinuousClock.now < end {
            if grid.renders > 0 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("CSV preview did not finish")
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 10, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), "timed out: \(what)")
    }

    private enum Header { case hidden, focus, focusAndDetach }

    private func configure(_ preview: PreviewController, _ header: Header) {
        switch header {
        case .hidden:
            preview.configureHeader(focusOn: false, onFocus: nil, onDetach: nil, detachActivity: nil)
        case .focus:
            preview.configureHeader(focusOn: false, onFocus: { }, onDetach: nil, detachActivity: nil)
        case .focusAndDetach:
            preview.configureHeader(focusOn: false, onFocus: { }, onDetach: { }, detachActivity: nil)
        }
    }

    private func layout(_ preview: PreviewController, _ grid: CSVPreviewController) {
        // Twice: the first pass can change the grid's inset (a header that
        // was shown, hidden or resized), the second lays the grid out in it.
        for _ in 0..<2 {
            preview.view.setNeedsLayout()
            preview.view.layoutIfNeeded()
            grid.view.setNeedsLayout()
            grid.view.layoutIfNeeded()
        }
    }

    private func showCSV(header: Header, size: CGSize = CSVGridLayoutTests.standardSize,
                         contentSize: UIContentSizeCategory? = nil,
                         text: String = CSVGridLayoutTests.twoColumns) async throws -> (preview: PreviewController, grid: CSVPreviewController) {
        let preview = PreviewController()
        host(preview, size: size, contentSize: contentSize)
        if header != .hidden { configure(preview, header) }
        preview.showCSV(text: text as NSString, fileName: "a.csv", large: false, sourceGeneration: 1,
                        palette: EditorPalettes.light, scrollFraction: 0, isSourceCurrent: { true },
                        onSelectField: { _, _ in })
        let grid = try XCTUnwrap(preview.csv)
        try await waitForRender(grid)
        layout(preview, grid)
        return (preview, grid)
    }

    private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for sub in view.subviews { if let hit = find(id, in: sub) { return hit } }
        return nil
    }

    /// `id`'s frame in the preview's own coordinates.
    private func frame(_ id: String, in preview: PreviewController,
                       file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        let v = try XCTUnwrap(find(id, in: preview.view), "no \(id)", file: file, line: line)
        return v.convert(v.bounds, to: preview.view)
    }

    private func frame(of view: UIView, in preview: PreviewController) -> CGRect {
        view.convert(view.bounds, to: preview.view)
    }

    private func assertGridKeepsHeight(_ preview: PreviewController, _ grid: CSVPreviewController, minGrid: CGFloat,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let note = "preview=\(preview.view.bounds) grid=\(grid.view.bounds) table=\(grid.table.bounds)"
        XCTAssertGreaterThan(grid.view.bounds.height, minGrid, note, file: file, line: line)
        XCTAssertGreaterThan(grid.table.bounds.height, minGrid, note, file: file, line: line)
    }

    /// The header and each shown button are a compact row.
    private func assertCompactHeader(_ preview: PreviewController, buttons: [String],
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let header = try frame("preview.header", in: preview, file: file, line: line)
        XCTAssertGreaterThan(header.height, 0, "header \(header)", file: file, line: line)
        XCTAssertLessThan(header.height, compactRow, "the header is a control row, not most of the window: \(header)",
                          file: file, line: line)
        for id in buttons {
            let button = try frame(id, in: preview, file: file, line: line)
            XCTAssertGreaterThan(button.height, 0, "\(id) \(button)", file: file, line: line)
            XCTAssertLessThan(button.height, compactRow, "\(id) is not stretched: \(button)", file: file, line: line)
        }
    }

    /// The shown header buttons cover none of the grid's content: not the
    /// first column's title, not the title row, not the rows. All frames
    /// are in the preview's coordinates; only `epsilon` of overlap (pixel
    /// rounding where the edges touch) is let through.
    private func assertButtonsClearGridContent(_ preview: PreviewController, _ grid: CSVPreviewController, buttons: [String],
                                               file: StaticString = #filePath, line: UInt = #line) throws {
        let column = try frame("preview.csv.header.0", in: preview, file: file, line: line)
        XCTAssertGreaterThan(column.width, 0, "first column title \(column)", file: file, line: line)
        XCTAssertGreaterThan(column.height, 0, "first column title \(column)", file: file, line: line)
        let titles = frame(of: grid.headerForTesting, in: preview)
        let table = frame(of: grid.table, in: preview)
        let header = try frame("preview.header", in: preview, file: file, line: line)
        XCTAssertGreaterThanOrEqual(titles.minY, header.maxY - epsilon,
                                    "the column titles start below the header: titles=\(titles) header=\(header)",
                                    file: file, line: line)
        XCTAssertGreaterThanOrEqual(table.minY, header.maxY - epsilon,
                                    "the rows start below the header: table=\(table) header=\(header)",
                                    file: file, line: line)
        for id in buttons {
            let view = try XCTUnwrap(find(id, in: preview.view), "no \(id)", file: file, line: line)
            XCTAssertFalse(view.isHidden, "\(id) shows", file: file, line: line)
            let button = frame(of: view, in: preview)
            XCTAssertGreaterThan(button.height, 0, "\(id) \(button)", file: file, line: line)
            for (name, rect) in [("first column title", column), ("title row", titles), ("rows", table)] {
                let overlap = button.intersection(rect)
                XCTAssertTrue(overlap.isNull || overlap.height <= epsilon || overlap.width <= epsilon,
                              "\(id) \(button) covers the \(name) \(rect): overlap \(overlap)", file: file, line: line)
            }
        }
    }

    // MARK: Side insets (a phone in landscape)

    /// Each column's title stays over its cells, and clear of the camera
    /// side at rest, however far the grid is scrolled sideways.
    func testColumnTitlesStayOverTheirCellsBesideTheCamera() async throws {
        let columns = (0..<12).map { "column\($0)" }.joined(separator: ",") + "\n"
        let wide = String(repeating: columns, count: 40)
        for (name, text) in [("narrow", Self.twoColumns), ("wide", wide)] {
            let (preview, grid) = try await showCSV(header: .hidden, size: CGSize(width: 844, height: 390), text: text)
            preview.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 60, bottom: 0, right: 60)
            layout(preview, grid)
            let scroll = try XCTUnwrap(grid.table.superview?.superview as? UIScrollView)
            XCTAssertEqual(try frame("preview.csv.header.fileOrder", in: preview).minX, preview.view.safeAreaInsets.left,
                           accuracy: epsilon, "\(name): the first title is clear of the camera")
            for x in name == "wide" ? [scroll.contentOffset.x, 40, 300] : [scroll.contentOffset.x] {
                scroll.contentOffset.x = x
                layout(preview, grid)
                for column in 0..<2 {
                    let title = try frame("preview.csv.header.\(column)", in: preview)
                    let cell = try frame("preview.csv.cell.1.\(column)", in: preview)
                    XCTAssertEqual(title.minX, cell.minX, accuracy: epsilon, "\(name) scrolled \(x), column \(column)")
                    XCTAssertEqual(title.width, cell.width, accuracy: epsilon, "\(name) scrolled \(x), column \(column)")
                }
            }
        }
    }

    /// Titles and cells show all of their text when the column has room.
    /// Text with narrow letters lost its end, with no ellipsis.
    func testTitlesAndCellsShowAllOfTheirText() async throws {
        let text = "Total,Item 1.1,Bill\nillicit,\"1,111.11\",Prices 3.0\n"
        let (preview, _) = try await showCSV(header: .hidden, size: CGSize(width: 844, height: 390), text: text)
        for id in (0..<3).flatMap({ ["preview.csv.header.\($0)", "preview.csv.cell.1.\($0)"] }) {
            let button = try XCTUnwrap(find(id, in: preview.view) as? UIButton, id)
            button.layoutIfNeeded()
            let label = try XCTUnwrap(button.titleLabel, id)
            let shown = try XCTUnwrap(label.text, id)
            let font = try XCTUnwrap(label.font, id)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), id)
            let needed = (shown as NSString).size(withAttributes: [.font: font]).width
            XCTAssertGreaterThanOrEqual(label.bounds.width + epsilon, needed, "\(id) cuts off \(shown)")
        }
    }

    // MARK: Grid height

    /// Visible Focus header: the grid keeps at least 400 pt in an 800x600
    /// window, and the preview layout is not ambiguous.
    func testVisibleHeaderLeavesGridAtLeast400Points() async throws {
        let (preview, grid) = try await showCSV(header: .focus)
        let note = "preview=\(preview.view.bounds) grid=\(grid.view.bounds) table=\(grid.table.bounds) ambiguous=\(preview.view.hasAmbiguousLayout)"
        XCTAssertFalse(preview.view.hasAmbiguousLayout, note)
        XCTAssertFalse(grid.view.hasAmbiguousLayout, note)
        XCTAssertGreaterThanOrEqual(grid.view.bounds.height, 400, note)
        XCTAssertGreaterThanOrEqual(grid.table.bounds.height, 400, note)
    }

    func testGridHasHeightWithHeaderHidden() async throws {
        let (preview, grid) = try await showCSV(header: .hidden)
        assertGridKeepsHeight(preview, grid, minGrid: 400)
        let header = try XCTUnwrap(find("preview.header", in: preview.view))
        XCTAssertTrue(header.isHidden)
        XCTAssertLessThan(header.bounds.height, compactRow, "a hidden header is not stretched: \(header.frame)")
        // A hidden header still takes part in Auto Layout: it must not keep
        // a row of space above the grid or above the grid's content.
        let gridFrame = frame(of: grid.view, in: preview)
        XCTAssertEqual(gridFrame.minY, preview.view.safeAreaInsets.top, accuracy: epsilon,
                       "with no header the grid starts at the top: grid=\(gridFrame)")
        XCTAssertEqual(grid.additionalSafeAreaInsets.top, 0, "no header, no inset")
        let titles = frame(of: grid.headerForTesting, in: preview)
        XCTAssertEqual(titles.minY, preview.view.safeAreaInsets.top, accuracy: epsilon,
                       "with no header the column titles start at the top: titles=\(titles)")
    }

    func testGridHasHeightWithCompactHeader() async throws {
        let (preview, grid) = try await showCSV(header: .focus)
        try assertCompactHeader(preview, buttons: ["preview.header.focus"])
        try assertButtonsClearGridContent(preview, grid, buttons: ["preview.header.focus"])
        assertGridKeepsHeight(preview, grid, minGrid: 400)
        // The grid's view is not below the header: it fills the safe area.
        let gridFrame = frame(of: grid.view, in: preview)
        XCTAssertEqual(gridFrame.minY, preview.view.safeAreaInsets.top, accuracy: epsilon, "grid=\(gridFrame)")
    }

    func testGridHasHeightWithTwoButtonHeader() async throws {
        let (preview, grid) = try await showCSV(header: .focusAndDetach)
        let buttons = ["preview.header.focus", "preview.header.detach"]
        try assertCompactHeader(preview, buttons: buttons)
        try assertButtonsClearGridContent(preview, grid, buttons: buttons)
        assertGridKeepsHeight(preview, grid, minGrid: 400)
    }

    func testGridHasHeightWithCompactHeaderInShortWindow() async throws {
        let (preview, grid) = try await showCSV(header: .focus, size: CGSize(width: 375, height: 486))
        try assertCompactHeader(preview, buttons: ["preview.header.focus"])
        try assertButtonsClearGridContent(preview, grid, buttons: ["preview.header.focus"])
        assertGridKeepsHeight(preview, grid, minGrid: 200)
    }

    /// At the largest accessibility size the header is taller, so no fixed
    /// header limit here: the grid still has a real height, and its content
    /// still starts below the (larger) buttons.
    func testGridHasHeightAtAccessibilitySize() async throws {
        let (preview, grid) = try await showCSV(header: .focusAndDetach, contentSize: .accessibilityExtraExtraExtraLarge)
        try assertButtonsClearGridContent(preview, grid, buttons: ["preview.header.focus", "preview.header.detach"])
        assertGridKeepsHeight(preview, grid, minGrid: 100)
        XCTAssertFalse(preview.view.hasAmbiguousLayout)
        XCTAssertFalse(grid.view.hasAmbiguousLayout)
    }

    // MARK: Buttons do not cover the first column

    func testHeaderButtonsDoNotCoverFirstColumn() async throws {
        let (preview, grid) = try await showCSV(header: .focusAndDetach)
        try assertButtonsClearGridContent(preview, grid, buttons: ["preview.header.focus", "preview.header.detach"])
    }

    /// A narrow window and a wide first column: the column's title runs
    /// under the trailing corner where the buttons float, so only the
    /// grid's top inset keeps them apart.
    func testHeaderButtonsDoNotCoverWideFirstColumnInNarrowWindow() async throws {
        let (preview, grid) = try await showCSV(header: .focusAndDetach, size: CGSize(width: 320, height: 480),
                                                text: Self.wideFirstColumn)
        let column = try frame("preview.csv.header.0", in: preview)
        for id in ["preview.header.focus", "preview.header.detach"] {
            let button = try frame(id, in: preview)
            XCTAssertLessThan(column.minX, button.maxX, "the fixture puts the first column under \(id): column=\(column) button=\(button)")
            XCTAssertGreaterThan(column.maxX, button.minX, "the fixture puts the first column under \(id): column=\(column) button=\(button)")
        }
        try assertButtonsClearGridContent(preview, grid, buttons: ["preview.header.focus", "preview.header.detach"])
        assertGridKeepsHeight(preview, grid, minGrid: 200)
    }

    /// Hiding the header gives its row back; showing it again clears the
    /// content again.
    func testGridInsetFollowsHeaderVisibility() async throws {
        let (preview, grid) = try await showCSV(header: .focus)
        try assertButtonsClearGridContent(preview, grid, buttons: ["preview.header.focus"])

        configure(preview, .hidden)
        layout(preview, grid)
        XCTAssertEqual(grid.additionalSafeAreaInsets.top, 0, "no header, no inset")
        let titles = frame(of: grid.headerForTesting, in: preview)
        XCTAssertEqual(titles.minY, preview.view.safeAreaInsets.top, accuracy: epsilon,
                       "with the header gone the column titles are back at the top: titles=\(titles)")
        assertGridKeepsHeight(preview, grid, minGrid: 400)

        configure(preview, .focusAndDetach)
        layout(preview, grid)
        try assertButtonsClearGridContent(preview, grid, buttons: ["preview.header.focus", "preview.header.detach"])
        assertGridKeepsHeight(preview, grid, minGrid: 400)
    }

    /// Dynamic Type changed while the grid shows: the content still clears
    /// the buttons at the new size, and the grid keeps its height.
    func testGridInsetFollowsDynamicType() async throws {
        let preview = PreviewController()
        let window = host(preview)
        configure(preview, .focusAndDetach)
        preview.showCSV(text: Self.twoColumns as NSString, fileName: "a.csv", large: false, sourceGeneration: 1,
                        palette: EditorPalettes.light, scrollFraction: 0, isSourceCurrent: { true },
                        onSelectField: { _, _ in })
        let grid = try XCTUnwrap(preview.csv)
        try await waitForRender(grid)
        layout(preview, grid)
        let buttons = ["preview.header.focus", "preview.header.detach"]
        try assertButtonsClearGridContent(preview, grid, buttons: buttons)

        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.layoutIfNeeded()
        layout(preview, grid)
        try assertButtonsClearGridContent(preview, grid, buttons: buttons)
        assertGridKeepsHeight(preview, grid, minGrid: 100)

        window.traitOverrides.preferredContentSizeCategory = .large
        window.layoutIfNeeded()
        layout(preview, grid)
        try assertButtonsClearGridContent(preview, grid, buttons: buttons)
        try assertCompactHeader(preview, buttons: buttons)
        assertGridKeepsHeight(preview, grid, minGrid: 400)
    }

    // MARK: Markdown

    /// Markdown: once a local link is followed the nav bar shows; it and
    /// the header stay compact rows (pinned only at the top), and the web
    /// view keeps the preview's height.
    func testMarkdownNavBarStaysCompact() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("csv-grid-nav-\(UUID().uuidString)", isDirectory: true)
        temps.append(root)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, text) in [("doc.md", "# Home\n\n[Other](other.md)"), ("other.md", "# Other")] {
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let preview = PreviewController()
        host(preview)
        configure(preview, .focusAndDetach)
        preview.documentURL = root.appendingPathComponent("doc.md")
        preview.show(markdown: "# Home\n\n[Other](other.md)", palette: EditorPalettes.light)
        try await waitFor("home served") { preview.servedPageHTML?.contains("Home") == true }
        let page = try XCTUnwrap(PreviewFolder.pageURL(for: root.standardizedFileURL))
        let other = try XCTUnwrap(URL(string: "other.md", relativeTo: page)?.absoluteURL)
        preview.handleLink(other, command: false)
        try await waitFor("linked page") { preview.servedPageHTML?.contains("Other") == true }
        XCTAssertTrue(preview.navBarVisible, "the nav bar shows after following a link")
        preview.view.layoutIfNeeded()
        XCTAssertFalse(preview.web.isHidden, "Markdown still shows in the web view")
        XCTAssertGreaterThan(preview.web.bounds.height, 400, "the web view keeps the preview's height")

        let bar = preview.navBarFrameInWeb
        XCTAssertGreaterThan(bar.height, 0, "nav bar \(bar)")
        XCTAssertLessThan(bar.height, compactRow, "the nav bar is a control row: \(bar)")
        for id in ["preview.nav.back", "preview.nav.forward", "preview.nav.home"] {
            let button = try frame(id, in: preview)
            XCTAssertGreaterThan(button.height, 0, "\(id) \(button)")
            XCTAssertLessThan(button.height, compactRow, "\(id) is not stretched: \(button)")
        }
        try assertCompactHeader(preview, buttons: ["preview.header.focus", "preview.header.detach"])
    }
}
