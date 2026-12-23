import XCTest
import UIKit
import CedricCore

/// Every sheet of a workbook can be reached from the viewer's tabs.
@MainActor
final class SheetTabsTests: XCTestCase {
    private var dir: URL!
    private var windows: [UIWindow] = []

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sheets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
        try? FileManager.default.removeItem(at: dir)
    }

    /// A zip of stored parts (the readers don't check the CRC).
    private func zip(_ parts: [(String, String)]) -> Data {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16(v >> 16) }
        var out = Data(), central = Data()
        for (name, text) in parts {
            let n = Array(name.utf8), body = Array(text.utf8), offset = out.count
            let common = u16(0) + u16(0) + u32(0) + u32(0) + u32(body.count) + u32(body.count) + u16(n.count) + u16(0)
            out.append(contentsOf: u32(0x0403_4B50) + u16(20) + common + n + body)
            central.append(contentsOf: u32(0x0201_4B50) + u16(20) + u16(20) + common + u16(0) + u16(0) + u16(0) + u32(0) + u32(offset) + n)
        }
        let start = out.count
        out.append(central)
        out.append(contentsOf: u32(0x0605_4B50) + u16(0) + u16(0) + u16(parts.count) + u16(parts.count) + u32(central.count) + u32(start) + u16(0))
        return out
    }

    private func workbook(_ sheets: [(name: String, rows: [[String]])]) throws -> URL {
        var parts = [("[Content_Types].xml", "<Types/>")]
        parts.append(("xl/workbook.xml", "<workbook xmlns:r=\"r\"><sheets>" + sheets.enumerated().map {
            "<sheet name=\"\($1.name)\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined() + "</sheets></workbook>"))
        parts.append(("xl/_rels/workbook.xml.rels", "<Relationships>" + sheets.indices.map {
            "<Relationship Id=\"rId\($0 + 1)\" Type=\"x/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }.joined() + "</Relationships>"))
        for (i, sheet) in sheets.enumerated() {
            let rows = sheet.rows.map { "<row>" + $0.map { "<c t=\"inlineStr\"><is><t>\($0)</t></is></c>" }.joined() + "</row>" }.joined()
            parts.append(("xl/worksheets/sheet\(i + 1).xml", "<worksheet><sheetData>\(rows)</sheetData></worksheet>"))
        }
        let url = dir.appendingPathComponent("book.xlsx")
        try zip(parts).write(to: url)
        return url
    }

    private let three: [(name: String, rows: [[String]])] = [
        ("Prices", [["Name", "Price"], ["Owl", "3"], ["Ant", "9"]]),
        ("Stock", [["Item", "Count"], ["b", "2"], ["a", "1"]]),
        ("Notes", [["Note"], ["hoot"]]),
    ]

    private func show(_ url: URL, size: CGSize = CGSize(width: 390, height: 844)) -> FileViewerController {
        let viewer = FileViewerController(url: url, plan: ViewerPlan.plan(url: url), scope: SecurityScope(url))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = UINavigationController(rootViewController: viewer)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return viewer
    }

    private func tabs(in viewer: FileViewerController) -> UICollectionView? {
        func find(_ v: UIView) -> UIView? {
            v.accessibilityIdentifier == "viewer.sheet.tabs" ? v : v.subviews.lazy.compactMap(find).first
        }
        return find(viewer.view) as? UICollectionView
    }

    private func tap(_ index: Int, _ tabs: UICollectionView) {
        let path = IndexPath(item: index, section: 0)
        tabs.selectItem(at: path, animated: false, scrollPosition: [])
        tabs.delegate?.collectionView?(tabs, didSelectItemAt: path)
    }

    private func wait(for rows: [[String]], in viewer: FileViewerController) async throws {
        for _ in 0..<100 where viewer.grid?.data.rows != rows { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.grid?.data.rows, rows)
    }

    /// Fails on 0.7.5: the viewer showed the first sheet and nothing said there were more.
    func testEverySheetHasATabThatShowsIt() async throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 820, height: 1180)] {
            let viewer = show(try workbook(three), size: size)
            try await wait(for: three[0].rows, in: viewer)
            let tabs = try XCTUnwrap(tabs(in: viewer), "\(size) no sheet tabs")
            viewer.view.layoutIfNeeded()
            XCTAssertEqual(tabs.numberOfItems(inSection: 0), 3)
            XCTAssertEqual((0..<3).map { tabs.cellForItem(at: IndexPath(item: $0, section: 0))?.accessibilityLabel }, ["Prices", "Stock", "Notes"])
            let frame = tabs.convert(tabs.bounds, to: viewer.view)
            XCTAssertGreaterThanOrEqual(frame.height, 44, "\(size)")
            XCTAssertLessThanOrEqual(frame.maxY, viewer.view.safeAreaLayoutGuide.layoutFrame.maxY + 0.5, "\(size) above the home indicator")
            let grid = try XCTUnwrap(viewer.grid)
            XCTAssertEqual(grid.view.frame.maxY, frame.minY, accuracy: 1, "\(size) the grid ends at the tabs")
            for i in [1, 2, 0] {
                tap(i, tabs)
                try await wait(for: three[i].rows, in: viewer)
                XCTAssertTrue(viewer.banner.text?.contains("“\(three[i].name)”") ?? false, viewer.banner.text ?? "nil")
                XCTAssertEqual(tabs.indexPathsForSelectedItems?.map(\.item), [i])
            }
        }
    }

    func testAnotherSheetStartsUnsortedAndNeverShowsTheLastOnesCells() async throws {
        let viewer = show(try workbook(three))
        try await wait(for: three[0].rows, in: viewer)
        let grid = try XCTUnwrap(viewer.grid)
        grid.sort(column: 1)
        XCTAssertEqual(grid.sortColumnForTesting, 1)
        tap(1, try XCTUnwrap(tabs(in: viewer)))
        XCTAssertTrue(grid.data.rows.isEmpty, "the first sheet's cells are gone at once")
        try await wait(for: three[1].rows, in: viewer)
        XCTAssertNil(grid.sortColumnForTesting)
        XCTAssertEqual(grid.order, [1, 2], "file order")
    }

    func testQuickTapsEndOnTheLastTab() async throws {
        let viewer = show(try workbook(three))
        try await wait(for: three[0].rows, in: viewer)
        let tabs = try XCTUnwrap(tabs(in: viewer))
        for i in [1, 2, 0, 1, 2] { tap(i, tabs) }
        try await wait(for: three[2].rows, in: viewer)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(viewer.grid?.data.rows, three[2].rows)
        XCTAssertEqual(tabs.indexPathsForSelectedItems?.map(\.item), [2])
    }

    /// A first sheet past a limit must not keep the others out of reach.
    func testASheetThatIsTooLargeLeavesTheOthersReachable() async throws {
        let wide = [Array(repeating: "x", count: OfficeLimits.standard.maxColumns + 1)]
        let viewer = show(try workbook([("Wide", wide), three[1]]))
        for _ in 0..<100 where viewer.tooLarge == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.tooLarge, .tooLarge(.columns))
        XCTAssertTrue(viewer.banner.text?.hasPrefix("This sheet is too large") ?? false, viewer.banner.text ?? "nil")
        tap(1, try XCTUnwrap(tabs(in: viewer)))
        try await wait(for: three[1].rows, in: viewer)
        XCTAssertNil(viewer.failure)
        XCTAssertFalse(viewer.grid?.view.isHidden ?? true)
    }

    func testOneSheetHasNoTabsAndAnEmptySheetSaysSo() async throws {
        let one = show(try workbook([three[0]]))
        try await wait(for: three[0].rows, in: one)
        XCTAssertNil(tabs(in: one))
        let viewer = show(try workbook([three[0], ("Blank", [])]))
        try await wait(for: three[0].rows, in: viewer)
        tap(1, try XCTUnwrap(tabs(in: viewer)))
        for _ in 0..<100 where viewer.banner.text != "“Blank” is empty." { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(viewer.banner.text, "“Blank” is empty.")
    }
}
