import AppKit
import CedricCore
import Network
import WebKit

/// CEDRIC_CHECK=previewblock: with Network off, WebKit's rule list alone keeps the Mac preview off the network, against
/// a server in this process that counts connections. (The iOS preview: PreviewNetworkBlockRuntimeTests, with more cases.)
@MainActor
extension DevChecks {
    private final class CountingServer: @unchecked Sendable {
        private let queue = DispatchQueue(label: "preview-block-server")
        private var listener: NWListener?
        private var paths: Set<String> = []
        private var accepted = 0
        private(set) var port: UInt16 = 0

        func start() -> Bool {
            guard let listener = try? NWListener(using: .tcp, on: .any) else { return false }
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                self.accepted += 1
                connection.start(queue: self.queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    let words = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ", maxSplits: 2)
                    if words.count > 1 { self.paths.insert(String(words[1])) }
                    let answer = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else { return false }
            self.port = port
            self.listener = listener
            return true
        }

        func stop() { listener?.cancel() }
        var seen: (paths: Set<String>, connections: Int) { queue.sync { (paths, accepted) } }
    }

    /// What a search of the page for addresses can miss, and requests that aren't images (`URL`: its address, `ID`: its element).
    private static let blockCases: [(name: String, html: String)] = [
        ("image", #"<img src="URL">"#),
        ("css escape", #"<p style="width:50px;height:50px;background:u\72l(URL)">x</p>"#),
        ("reference to a backslash", #"<p style="width:50px;height:50px;background:u&#92;72l(URL)">x</p>"#),
        ("image-set", #"<p style="width:50px;height:50px;background:image-set('URL' 1x)">x</p>"#),
        ("svg style split by an element", #"<svg><style>#ID{display:block;width:50px;height:50px;background:u<g></g>rl(URL)}</style></svg><b id="ID">x</b>"#),
        ("escaped import", #"<style>@\69mport "URL";</style>"#),
        ("font", #"<style>@font-face{font-family:ID;src:url(URL)}#ID{font-family:ID}</style><p id="ID">x</p>"#),
        ("stylesheet link", #"<link rel="stylesheet" href="URL">"#),
        ("frame", #"<iframe src="URL"></iframe>"#),
        ("video", #"<video src="URL" autoplay muted></video>"#),
    ]

    static func previewBlockCheck(_ app: AppDelegate) {
        let server = CountingServer()
        guard server.start() else { expect(false, "the counting server starts"); finish(); return }
        let tab = app.open(write("block.md", "# Block\n\nThe note's own words.\n"))!
        sized(tab)
        /// Loads the cases past everything the preview does to a page: only what its web view has installed is in the way.
        func loadRaw(_ round: String) -> Step {
            { next in
                guard let web = tab.preview?.webView else { expect(false, "a web preview"); next(); return }
                let body = blockCases.enumerated().map { n, c in
                    c.html.replacingOccurrences(of: "URL", with: "http://127.0.0.1:\(server.port)/\(round)\(n)")
                        .replacingOccurrences(of: "ID", with: "k\(n)")
                }.joined(separator: "\n")
                web.navigationDelegate = nil
                web.loadHTMLString("<!doctype html><html><body>\(body)</body></html>", baseURL: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { next() }
            }
        }
        /// The preview's own page again.
        func reload() { tab.preview?.webView.navigationDelegate = tab.preview; tab.preview?.forceReload(); tab.renderPreview() }
        run([
            sync { focus(tab); if !tab.previewVisible { tab.togglePreview() } },
            waitForPreview(tab, contains: "own words", "the note is shown"),
            sync { expect(tab.preview?.allowNetwork == false, "Network is off") },
            loadRaw("off"),
            sync {
                let seen = server.seen
                expect(seen.connections == 0, "Network off: no connection at all", "\(seen.connections): \(seen.paths.sorted())")
                tab.preview?.allowNetwork = true
                reload()
            },
            waitForPreview(tab, contains: "own words", "the note is shown with Network on"),
            loadRaw("on"),
            sync {
                let seen = server.seen.paths
                for (n, c) in blockCases.enumerated() {
                    // macOS 14 doesn't fetch the frame in this page even with Network on, so there it is no control.
                    if c.name == "frame", ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 15, !seen.contains("/on\(n)") {
                        print("check: note: this macOS doesn't fetch the frame with Network on, so the frame has no control"); continue
                    }
                    expect(seen.contains("/on\(n)"), "control, Network on: \(c.name) is fetched")
                }
                tab.preview?.allowNetwork = false
                PreviewController.checkWithoutRules = true
                reload()
            },
            waitForPreview(tab, contains: PreviewNetworkBlock.failureText, "no rule list: the preview says so"),
            { next in
                previewJS(tab, "document.body.innerText") { value in
                    expect((value as? String)?.contains("own words") == false, "and doesn't show the page without it", "\(value ?? "nil")")
                    next()
                }
            },
            sync { PreviewController.checkWithoutRules = false; tab.renderPreview() },
            waitForPreview(tab, contains: "own words", "the note is back once the list loads"),
            sync { server.stop(); finish() },
        ])
    }
}
