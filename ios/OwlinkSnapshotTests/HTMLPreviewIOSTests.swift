import CedricCore
import UIKit
import WebKit
import XCTest

/// The HTML and SVG preview in the real editor: the same eye as Markdown's,
/// drawn with no scripts and nothing remote, on a white page whatever the
/// theme, and the text left exactly as it was. Pictures go to $OWLINK_SNAPSHOTS.
@MainActor
final class HTMLPreviewIOSTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func editor(_ text: String, ext: String, size: CGSize) throws -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext))
        doc.language.choose(try XCTUnwrap(LanguageDetector.language(forFileName: "a." + ext)))
        doc.text = text
        let editor = EditorViewController(document: doc)
        let nav = UINavigationController(rootViewController: editor)
        nav.traitOverrides.horizontalSizeClass = size.width > 600 ? .regular : .compact
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        return editor
    }

    /// Up to a minute, as a slow GitHub Mac may need: it only has to stop a hang.
    private func waitForPage(_ p: PreviewController, contains needle: String) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < end {
            if !p.web.isLoading, p.expectedPageURL == nil, p.servedPageHTML?.contains(needle) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no page with \(needle)")
    }

    private func number(_ p: PreviewController, _ js: String) async throws -> Double {
        let v = try await p.web.callAsyncJavaScript("return " + js, arguments: [:], in: nil, contentWorld: .defaultClient)
        return (v as? NSNumber)?.doubleValue ?? -1
    }

    private func picture(_ p: PreviewController, _ name: String) async throws {
        guard let dir = ProcessInfo.processInfo.environment["OWLINK_SNAPSHOTS"] else { return }
        let config = WKPDFConfiguration()
        config.rect = CGRect(origin: .zero, size: p.web.bounds.size)
        try await p.web.pdf(configuration: config).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".pdf"))
    }

    private let sizes = [(CGSize(width: 402, height: 874), "phone"), (CGSize(width: 1024, height: 768), "pad")]

    func testHTMLShowsAndLoadsNothing() async throws {
        let server = CountingServer()
        try server.start()
        let u = "http://127.0.0.1:\(server.port)"
        let text = "<!doctype html>\n<html><head><title>Trip</title><style>@import '\(u)/import';</style><style>h1 { color: rgb(200, 0, 0) }</style><link rel=stylesheet href='\(u)/css'></head>\n"
            + "<body onload=\"document.title='ran'\"><h1>Lantern Ridge</h1><script>document.body.innerHTML = 'ran'</script><img src='\(u)/pixel'><iframe src='\(u)/frame'></iframe><p>Bring a lamp.</p></body></html>\n"
        for (size, name) in sizes {
            let e = try editor(text, ext: "html", size: size)
            XCTAssertFalse(e.previewOn, "the text opens first")
            XCTAssertTrue(e.navigationItem.trailingItemGroups.flatMap(\.barButtonItems).contains { $0.accessibilityIdentifier == "editor.preview" }
                          || e.navigationItem.rightBarButtonItems?.contains { $0.accessibilityIdentifier == "editor.preview" } == true, "\(name): the eye")
            XCTAssertTrue(e.canPerformAction(#selector(EditorViewController.togglePreview), withSender: nil))
            e.togglePreview()
            let p = try XCTUnwrap(e.preview)
            // As if they had been allowed for another kind of document.
            p.allowNetwork = true
            p.allowJavaScript = true
            e.refreshPreview()
            try await waitForPage(p, contains: "Bring a lamp.")
            let page = try XCTUnwrap(p.servedPageHTML)
            XCTAssertTrue(page.contains("script-src 'none'") && page.contains("connect-src 'none'"))
            XCTAssertFalse(page.contains("127.0.0.1"))
            XCTAssertFalse(p.web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
            XCTAssertTrue(p.networkRulesInstalled)
            let drawn = try await number(p, "document.querySelector('h1').offsetHeight > 0 && getComputedStyle(document.querySelector('h1')).color == 'rgb(200, 0, 0)' && document.title == 'Trip' ? 1 : 0")
            XCTAssertEqual(drawn, 1, "\(name): drawn with its own styles, and its scripts didn't run")
            XCTAssertTrue(p.web.isOpaque, "\(name): on a white page, not the editor's color")
            XCTAssertTrue(e.canRefreshPreview)
            try await picture(p, "html-\(name)")
            e.togglePreview()
            XCTAssertEqual(e.textView.text, text)
        }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(server.connections(), 0)
    }

    /// On an iPhone the bar has room for two buttons: the eye is one of them
    /// for every file with a preview (Find is in the ••• menu too), and Edit
    /// still comes first. A file without a preview keeps Find there.
    func testTheEyeStaysOnAnIPhonesBar() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("no bar priorities before iOS 27") }
        EditorViewController.barPrioritiesOverrideForTests = true
        defer { EditorViewController.barPrioritiesOverrideForTests = nil }
        for ext in ["html", "svg", "md", "csv", "tsv", "ics", "vcf", "eml", "txt", "swift"] {
            let e = try editor("text", ext: ext, size: CGSize(width: 402, height: 874))
            let items = (e.navigationItem.rightBarButtonItems ?? []) + e.navigationItem.trailingItemGroups.flatMap(\.barButtonItems)
                + (e.navigationItem.pinnedTrailingGroup?.barButtonItems ?? [])
            func priority(_ id: String) throws -> Int { try XCTUnwrap(items.first { $0.accessibilityIdentifier == id }, "\(ext): \(id)").visibilityPriority.rawValue }
            let find = try priority("editor.find"), edit = try priority("editor.edit")
            XCTAssertGreaterThan(edit, find, ext)
            if e.document.language.language.hasPreview {
                let eye = try priority("editor.preview")
                XCTAssertGreaterThan(eye, find, ext)
                XCTAssertGreaterThan(edit, eye, ext)
            } else {
                XCTAssertTrue(["txt", "swift"].contains(ext), ext)
                XCTAssertFalse(items.contains { $0.accessibilityIdentifier == "editor.preview" }, ext)
            }
        }
    }

    func testSVGShowsWholeAndZooms() async throws {
        let text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!-- An owl -->\n<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1600\" height=\"800\" viewBox=\"0 0 1600 800\">"
            + "<script>document.title = 'ran'</script><circle cx=\"800\" cy=\"400\" r=\"300\"/></svg>\n"
        for (size, name) in sizes {
            let e = try editor(text, ext: "svg", size: size)
            e.togglePreview()
            let p = try XCTUnwrap(e.preview)
            p.setZoom(1, save: false)
            try await waitForPage(p, contains: "<circle")
            let fits = try await number(p, "document.documentElement.scrollWidth - innerWidth")
            XCTAssertLessThanOrEqual(fits, 0, "\(name): the whole picture, not its corner")
            let shape = try await number(p, "(r => r.width / r.height)(document.querySelector('svg').getBoundingClientRect())")
            XCTAssertEqual(shape, 2, accuracy: 0.02, "\(name): not stretched")
            let ran = try await number(p, "document.title == 'ran' ? 1 : 0")
            XCTAssertEqual(ran, 0)
            try await picture(p, "svg-\(name)")
            p.setZoom(2, save: false)
            let end = ContinuousClock.now + .seconds(60)
            var over = 0.0
            while over <= 0, ContinuousClock.now < end {
                over = try await number(p, "document.documentElement.scrollWidth - innerWidth")
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertGreaterThan(over, 0, "\(name): a pinch makes it bigger than the screen")
            p.setZoom(1, save: false)
            e.togglePreview()
            XCTAssertEqual(e.textView.text, text)
        }
    }

    /// Back in Markdown, the page has the editor's own color again; in a language without a preview it goes.
    func testLanguageChangeKeepsOrClosesThePreview() async throws {
        let e = try editor("# Notes\n", ext: "html", size: CGSize(width: 402, height: 874))
        e.togglePreview()
        let p = try XCTUnwrap(e.preview)
        try await waitForPage(p, contains: "# Notes")
        e.setLanguage(.markdown)
        XCTAssertTrue(e.previewOn)
        try await waitForPage(p, contains: "<h1")
        XCTAssertFalse(p.web.isOpaque)
        e.setLanguage(.swift)
        XCTAssertFalse(e.previewOn)
        XCTAssertFalse(e.textView.isHidden)
    }
}
