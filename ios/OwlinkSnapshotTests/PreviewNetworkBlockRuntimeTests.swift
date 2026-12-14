import XCTest
import UIKit
import WebKit
import Network
import CedricCore

/// r1213-01: runtime proof that the iOS preview's Network-off content rule
/// list ("owlink-block-network-v1") stops remote loads, against a counting
/// HTTP server on 127.0.0.1 inside the test process.
///
/// Real path: PreviewController itself (show(markdown:), allowNetwork) with a
/// real WKWebView in a window. The "scrub bypassed" cases load a raw page with
/// `PreviewController.web.loadHTMLString` AFTER a Network-off render, so the
/// rule list the controller installed (ucc.add) is the one under test; only the
/// HTML scrub is skipped (the page string is supplied by the test).
/// Local http works: Owlink-Info.plist sets NSAllowsLocalNetworking.
final class CountingServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "counting-server")
    private var listener: NWListener?
    private var counts: [String: Int] = [:]
    /// Every accepted connection, counted before any parsing, so a request whose
    /// first packet does not hold the whole request line still counts (Copilot 2026-12-13).
    private var accepted = 0
    private(set) var port: UInt16 = 0

    func start() throws {
        let l = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        l.newConnectionHandler = { [weak self] c in
            self?.queue.async { self?.accepted += 1 }
            c.start(queue: self?.queue ?? .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                if let data, let text = String(data: data, encoding: .utf8) {
                    let parts = text.split(separator: " ", maxSplits: 2)
                    if parts.count >= 2 {
                        let path = String(parts[1])
                        self?.queue.async { self?.counts[path, default: 0] += 1 }
                    }
                }
                let body = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                c.send(content: body.data(using: .utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        l.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let p = l.port?.rawValue else {
            // Fail loudly, never skip: a privacy proof that silently did not run proves nothing (HK-47 2026-12-13).
            XCTFail("listener didn't start within 5 s")
            throw NSError(domain: "CountingServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "listener didn't start within 5 s"])
        }
        port = p
        listener = l
    }

    func stop() { listener?.cancel() }
    func hits(_ path: String) -> Int { queue.sync { counts[path] ?? 0 } }
    func all() -> [String: Int] { queue.sync { counts } }
    func connections() -> Int { queue.sync { accepted } }
}

@MainActor
final class PreviewNetworkBlockRuntimeTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var temps: [URL] = []
    private var server = CountingServer()

    override func setUpWithError() throws {
        server = CountingServer()
        try server.start()
    }

    override func tearDown() async throws {
        server.stop()
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        for t in temps { try? FileManager.default.removeItem(at: t) }
        temps = []
    }

    private func makePreview() throws -> PreviewController {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("r1213-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        temps.append(temp)
        let doc = temp.appendingPathComponent("doc.md")
        try "# x\n".write(to: doc, atomically: true, encoding: .utf8)
        let preview = PreviewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = preview
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        windows.append(window)
        preview.documentURL = doc
        return preview
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 20, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(done(), "timed out: \(what)")
    }

    private func settle() async throws { try await Task.sleep(nanoseconds: 2_500_000_000) }

    private func loaded(_ p: PreviewController) -> Bool {
        p.web.url != nil && p.web.url == p.pageURL && !p.web.isLoading
    }

    private func marker(_ p: PreviewController) async throws -> Bool {
        (try await p.web.callAsyncJavaScript("return document.readyState === 'complete' && !!document.getElementById('probe')",
                                             arguments: [:], in: nil, contentWorld: .defaultClient) as? Bool) ?? false
    }

    private func loadRaw(_ p: PreviewController, _ html: String) async throws {
        // The controller's navigation delegate only allows the page it expects;
        // detach it for the raw load. The content rule list stays on the
        // web view's userContentController (that is what is under test).
        p.web.navigationDelegate = nil
        p.web.loadHTMLString(html, baseURL: nil)
        var ok = false
        let end = Date().addingTimeInterval(15)
        while !ok, Date() < end {
            ok = try await marker(p)
            if !ok { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        XCTAssertTrue(ok, "raw page probe element present")
        try await settle()
    }

    private func origin() -> String { "http://127.0.0.1:\(server.port)" }

    private var markdownWithRemote: String {
        "# t\n\n<img src=\"\(origin())/x\">\n\n<div id=\"probe\" style=\"background:url(\(origin())/y)\">probe</div>\n\n<style>#probe{background-image:url(\(origin())/y)}</style>\n"
    }

    /// One element per declaration, so a later shorthand cannot override an
    /// earlier one and hide a fetch.
    private func rawPage(escaped: Bool, comment: Bool) -> String {
        let box = "width:50px;height:50px;"
        var html = "<!doctype html><html><body><img src=\"\(origin())/x\">"
        html += "<div id=\"probe\" style=\"\(box)background:url(\(origin())/y)\">y</div>"
        if escaped { html += "<div style=\"\(box)background:u\\72l(\(origin())/z)\">z</div>" }
        if comment { html += "<div style=\"\(box)background:u/**/rl(\(origin())/w)\">w</div>" }
        return html + "</body></html>"
    }

    private func report(_ label: String) {
        print("R1213 \(label) port=\(server.port) hits=\(server.all().sorted { $0.key < $1.key })")
    }

    /// Case A: Network OFF, real PreviewController render (scrub + rules).
    func testA_networkOff_realPreviewPath_zeroHits() async throws {
        let p = try makePreview()
        XCTAssertFalse(p.allowNetwork)
        p.show(markdown: markdownWithRemote, palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        XCTAssertTrue(p.networkRulesInstalled, "rule list installed with Network off")
        try await settle()
        report("A networkOff real path")
        XCTAssertEqual(server.hits("/x"), 0)
        XCTAssertEqual(server.hits("/y"), 0)
        XCTAssertEqual(server.connections(), 0, "no connection at all reached the server")
    }

    /// Case B: Network OFF, rules installed by the controller, scrub bypassed.
    func testB_networkOff_scrubBypassed_escapedAndCommentUrl_zeroHits() async throws {
        let p = try makePreview()
        p.show(markdown: "# t\n", palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        XCTAssertTrue(p.networkRulesInstalled, "rule list installed with Network off")
        try await loadRaw(p, rawPage(escaped: true, comment: true))
        report("B networkOff scrub bypassed")
        for path in ["/x", "/y", "/z", "/w"] { XCTAssertEqual(server.hits(path), 0, path) }
        XCTAssertEqual(server.connections(), 0, "no connection at all reached the server")
    }

    /// Case C: CONTROL, Network ON through PreviewController (no rule list).
    func testC_networkOn_control_realPreviewPath_hits() async throws {
        let p = try makePreview()
        p.show(markdown: "# t\n", palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        p.allowNetwork = true
        try await waitFor("network page") { !p.networkRulesInstalled && loaded(p) }
        p.show(markdown: markdownWithRemote, palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        XCTAssertFalse(p.networkRulesInstalled)
        try await settle()
        report("C networkOn control real path")
        XCTAssertGreaterThan(server.hits("/x"), 0, "control: img fetched with Network on")
        XCTAssertGreaterThan(server.hits("/y"), 0, "control: css url fetched with Network on")
    }

    /// Case C2: CONTROL on the raw page too (no rules, no scrub), so case B's
    /// zero is compared to a page that WebKit does fetch. /z recorded, not asserted.
    func testD_networkOn_scrubBypassed_recordsEscapedAndComment() async throws {
        let p = try makePreview()
        p.show(markdown: "# t\n", palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        p.allowNetwork = true
        try await waitFor("network page") { !p.networkRulesInstalled && loaded(p) }
        try await loadRaw(p, rawPage(escaped: true, comment: true))
        report("D networkOn raw escaped (z is the escaped form)")
        XCTAssertGreaterThan(server.hits("/x"), 0, "control: raw img fetched with Network on")
        XCTAssertGreaterThan(server.hits("/y"), 0, "control: raw css url fetched with Network on")
        print("R1213 D escaped /z fetched: \(server.hits("/z") > 0) (hits \(server.hits("/z"))); comment /w fetched: \(server.hits("/w") > 0) (hits \(server.hits("/w")))")
    }

    /// Case E: probe for the quoted end-tag claim. Network ON, raw page, no rules.
    /// `</style foo='x>...` : does the browser treat the rest as CSS (claim) or as
    /// the end tag's attribute value (our reading)? /q recorded and asserted 0.
    func testE_networkOn_raw_quotedStyleEndTag_probe() async throws {
        let p = try makePreview()
        p.show(markdown: "# t\n", palette: EditorPalettes.light)
        try await waitFor("loaded") { loaded(p) }
        p.allowNetwork = true
        try await waitFor("network page") { !p.networkRulesInstalled && loaded(p) }
        let o = origin()
        let html = "<!doctype html><html><body><p id=\"probe\">t</p><div id=\"x0\"><img src=\"\(o)/x\"></div>"
            + "<style>#probe{background-image:url(\(o)/y)}</style>"
            + "<style>a{}</style foo='x>#probe{background:url(\(o)/q)}"
        print("R1213 E page=\(html)")
        try await loadRaw(p, html)
        report("E networkOn raw quotedStyleEndTag")
        XCTAssertGreaterThan(server.hits("/x"), 0, "control: img fetched")
        XCTAssertGreaterThan(server.hits("/y"), 0, "control: normal style url fetched")
        print("R1213 E /q hits=\(server.hits("/q"))")
        XCTAssertEqual(server.hits("/q"), 0, "/q must not load")
    }
}
