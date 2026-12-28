import CedricCore
import UIKit
import WebKit
import XCTest

/// The email (.eml) preview in the real editor: drawn with no scripts and nothing remote, within the screen, and the
/// text left exactly as it was. Pictures go to $OWLINK_SNAPSHOTS.
@MainActor
final class EmailPreviewIOSTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        for window in windows { window.isHidden = true; window.rootViewController = nil }
        windows = []
    }

    private func editor(_ text: String, encoding: TextEncoding = .utf8, size: CGSize) -> EditorViewController {
        let doc = TextDocument(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".eml"))
        doc.language.choose(.email)
        doc.text = text
        doc.encoding = encoding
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

    private func waitForPage(_ p: PreviewController, contains needle: String) async throws {
        for _ in 0..<200 {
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

    func testEmailShowsAndLoadsNothing() async throws {
        let server = CountingServer()
        try server.start()
        let u = "http://127.0.0.1:\(server.port)"
        let text = "From: Ann Lee <ann@example.com>\nTo: bo@example.com\nSubject: Trip\nDate: Tue, 5 Jan 2027 09:30:00 -0700\nMIME-Version: 1.0\nContent-Type: multipart/alternative; boundary=b\n\n"
            + "--b\nContent-Type: text/plain\n\nPlain words\n--b\nContent-Type: text/html\n\n<style>@import '\(u)/import';</style><script src='\(u)/script'></script>"
            + "<table width=640><tr><td style=\"background: url(\(u)/css)\">Formatted words</td></tr></table><img src='\(u)/pixel'><iframe src='\(u)/frame'></iframe>\n--b--\n"
        for (size, name) in [(CGSize(width: 402, height: 874), "phone"), (CGSize(width: 1024, height: 768), "pad")] {
            let e = editor(text, size: size)
            XCTAssertTrue(e.canPerformAction(#selector(EditorViewController.togglePreview), withSender: nil))
            e.togglePreview()
            let p = try XCTUnwrap(e.preview)
            // As if it had been allowed for another kind of document.
            p.allowNetwork = true
            e.refreshPreview()
            try await waitForPage(p, contains: "Plain words")
            let page = try XCTUnwrap(p.servedPageHTML)
            XCTAssertTrue(page.contains("script-src 'none'") && page.contains("connect-src 'none'"))
            XCTAssertFalse(page.contains("127.0.0.1"))
            try await picture(p, "email-plain-\(name)")
            let shown = try await number(p, "(document.querySelector('.eml-both > summary').click(), document.querySelector('.eml-html').offsetHeight > 0 && document.querySelector('.eml-text').offsetHeight == 0 ? 1 : 0)")
            XCTAssertEqual(shown, 1, "\(name): Show Formatted swaps the two")
            let overflow = try await number(p, "document.documentElement.scrollWidth - window.innerWidth")
            XCTAssertLessThanOrEqual(overflow, 0, "\(name): nothing runs off the side")
            try await picture(p, "email-formatted-\(name)")
            e.togglePreview()
            XCTAssertEqual(e.textView.text, text)
        }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(server.connections(), 0)
    }

    /// The editor read the file as Western text; the email says it is Central European.
    func testEightBitEmailIsReadInItsOwnCharacterSet() async throws {
        let e = editor("From: a@b.c\nContent-Type: text/plain; charset=iso-8859-2\n\n±æ\n", encoding: .windows1252, size: CGSize(width: 402, height: 874))
        e.togglePreview()
        try await waitForPage(try XCTUnwrap(e.preview), contains: "ąć")
    }
}
