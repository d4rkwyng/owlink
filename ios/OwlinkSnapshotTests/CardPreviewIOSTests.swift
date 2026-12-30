import CedricCore
import UIKit
import WebKit
import XCTest

/// The calendar and contact card previews in the real editor: offered for
/// .ics and .vcf, drawn with no scripts and nothing remote, and the text
/// left exactly as it was. Pictures go to $OWLINK_SNAPSHOTS.
@MainActor
final class CardPreviewIOSTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func editor(_ text: String, _ language: Language, ext: String, size: CGSize) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext))
        doc.language.choose(language)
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

    /// What the reader sees, as WebKit draws it: this bundle has no app
    /// host, so takeSnapshot is blank. Its PDF of the part in view isn't.
    private func picture(_ p: PreviewController, _ name: String) async throws {
        let config = WKPDFConfiguration()
        config.rect = CGRect(origin: CGPoint(x: 0, y: p.web.scrollView.contentOffset.y), size: p.web.bounds.size)
        let data = try await p.web.pdf(configuration: config)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let page = try XCTUnwrap(CGPDFDocument(provider)?.page(at: 1), "\(name): no PDF of the preview")
        let box = page.getBoxRect(.mediaBox)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: box.size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: box.size))
            ctx.cgContext.translateBy(x: 0, y: box.height)
            ctx.cgContext.scaleBy(x: 1, y: -1)
            ctx.cgContext.drawPDFPage(page)
        }
        XCTAssertGreaterThan(colors(image), 2, "\(name): a blank preview")
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["OWLINK_SNAPSHOTS"] {
            try image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    private func colors(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        let side = 256
        var pixels = [UInt32](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return Set(pixels).count
    }

    /// A past month, this month (so today is on the page) and a long tail.
    private var calendar: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMM"
        let month = f.string(from: Date())
        var s = "BEGIN:VCALENDAR\r\nX-WR-CALNAME:Team\r\n"
        for i in 1...12 { s += "BEGIN:VEVENT\r\nDTSTART:2024\(String(format: "%02d", i))05T090000\r\nSUMMARY:Old \(i)\r\nEND:VEVENT\r\n" }
        for i in 1...28 {
            s += "BEGIN:VEVENT\r\nDTSTART:\(month)\(String(format: "%02d", i))T090000\r\nDURATION:PT30M\r\nSUMMARY:Meeting \(i)\r\nLOCATION:Room \(i)\r\nEND:VEVENT\r\n"
        }
        s += "BEGIN:VEVENT\r\nDTSTART;VALUE=DATE:\(month)10\r\nDTEND;VALUE=DATE:\(month)14\r\nSUMMARY:Conference\r\nDESCRIPTION:See https://example.com\r\nEND:VEVENT\r\n"
        return s + "END:VCALENDAR\r\n"
    }

    /// The scroll view's content size can lag the page by more than a second on a slow device: the calendar opened at
    /// the top instead. Here the size is held back for four seconds.
    func testCalendarOpensAtThisMonthWhenThePageSettlesLate() async throws {
        let e = editor(calendar, .calendar, ext: "ics", size: CGSize(width: 402, height: 874))
        e.togglePreview()
        let p = try XCTUnwrap(e.preview)
        let s = p.web.scrollView
        let opened = Date()
        var loaded: Date?
        var size = CGSize.zero
        while Date().timeIntervalSince(opened) < 60 {
            if loaded == nil, !p.web.isLoading, p.expectedPageURL == nil, p.servedPageHTML?.contains("Meeting 28") == true { loaded = Date() }
            if let loaded, size.height > 0, Date().timeIntervalSince(loaded) > 4 { break }
            if s.contentSize.height > 1 { size = s.contentSize }
            s.contentSize = CGSize(width: size.width, height: 1)
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(size.height, 2_000)
        XCTAssertEqual(p.anchorScrolls, 0, "still waiting for the page")
        s.contentSize = size
        let end = ContinuousClock.now + .seconds(60)
        while p.anchorScrolls == 0, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        let top = try await number(p, "document.getElementById('cal-upcoming').getBoundingClientRect().top")
        XCTAssertLessThan(abs(top), 80, "opens at this month")
    }

    func testCalendarOpensAtThisMonthAndLeavesTheTextAlone() async throws {
        for (size, name) in [(CGSize(width: 402, height: 874), "phone"), (CGSize(width: 1024, height: 768), "pad")] {
            let text = calendar
            let e = editor(text, .calendar, ext: "ics", size: size)
            let before = e.textView.text
            XCTAssertTrue(e.canPerformAction(#selector(EditorViewController.togglePreview), withSender: nil))
            e.togglePreview()
            let p = try XCTUnwrap(e.preview)
            try await waitForPage(p, contains: "Meeting 28")
            let page = try XCTUnwrap(p.servedPageHTML)
            XCTAssertTrue(page.contains("script-src 'none'") && page.contains("connect-src 'none'"))
            // Scrolled past the old months to the one with something to come.
            var top = -1.0
            let end = ContinuousClock.now + .seconds(60)
            while ContinuousClock.now < end {
                top = try await number(p, "document.getElementById('cal-upcoming').getBoundingClientRect().top")
                if abs(top) < 80 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertLessThan(abs(top), 80, "\(name): opens at this month")
            let overflow = try await number(p, "document.documentElement.scrollWidth - window.innerWidth")
            XCTAssertLessThanOrEqual(overflow, 0, "\(name): nothing runs off the side")
            try await picture(p, "card-calendar-\(name)")
            e.togglePreview()
            XCTAssertEqual(e.textView.text, before)
        }
    }

    func testContactsDraw() async throws {
        let text = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ann Lee\r\nTITLE:Lead\r\nORG:Example Inc.\r\nTEL;type=CELL:+1 555 0100\r\nEMAIL;type=WORK:ann@example.com\r\n"
            + "ADR;type=HOME:;;1 Main St;Denver;CO;80202;USA\r\nPHOTO;VALUE=uri:https://tracker.example/p.png\r\nEND:VCARD\r\n"
            + "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Bo Ray\r\nNOTE:Met in Oslo\r\nEND:VCARD\r\n"
        for (size, name) in [(CGSize(width: 402, height: 874), "phone"), (CGSize(width: 1024, height: 768), "pad")] {
            let e = editor(text, .contact, ext: "vcf", size: size)
            e.togglePreview()
            let p = try XCTUnwrap(e.preview)
            try await waitForPage(p, contains: "Bo Ray")
            XCTAssertFalse(try XCTUnwrap(p.servedPageHTML).contains("tracker.example"), "a linked photo is never fetched")
            let cards = try await number(p, "document.querySelectorAll('.vc').length")
            XCTAssertEqual(cards, 2)
            let overflow = try await number(p, "document.documentElement.scrollWidth - window.innerWidth")
            XCTAssertLessThanOrEqual(overflow, 0)
            try await picture(p, "card-contacts-\(name)")
        }
    }

    /// Edits show up, and switching to another kind with a preview keeps it open.
    func testEditsAndLanguageChangesFollow() async throws {
        let e = editor("BEGIN:VCARD\nFN:Ann Lee\nEND:VCARD\n", .contact, ext: "vcf", size: CGSize(width: 1024, height: 768))
        e.togglePreview()
        let p = try XCTUnwrap(e.preview)
        try await waitForPage(p, contains: "Ann Lee")
        e.textView.selectedRange = (e.textView.text as NSString).range(of: "Ann")
        e.textView.insertText("Zoe")
        try await waitForPage(p, contains: "Zoe Lee")
        e.setLanguage(.markdown)
        XCTAssertTrue(e.previewOn)
        try await waitForPage(p, contains: "BEGIN:VCARD")
        e.setLanguage(.plain)
        XCTAssertFalse(e.previewOn)
    }
}
