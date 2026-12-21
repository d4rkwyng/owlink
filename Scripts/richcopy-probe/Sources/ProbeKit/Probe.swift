import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import CedricCore

/// A loopback HTTP server that logs every request line and answers 200, so a fetch by the system HTML
/// importer shows up as a count.
public final class CountingServer {
    public private(set) var port: UInt16 = 0
    private var lines: [(String, String)] = []   // (path, verbatim log line)
    private let lock = NSLock()
    private var fd: Int32 = -1
    public init() {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        precondition(r == 0, "bind failed")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = UInt16(bigEndian: addr.sin_port)
        listen(fd, 64)
        let t = Thread { [self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { continue }
                DispatchQueue.global().async { self.handle(c) }
            }
        }
        t.start()
    }
    private func handle(_ c: Int32) {
        var buf = [UInt8](repeating: 0, count: 8192)
        let n = read(c, &buf, buf.count)
        if n > 0 {
            let req = String(decoding: buf[0..<n], as: UTF8.self)
            let first = req.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let parts = first.split(separator: " ")
            let path = parts.count > 1 ? String(parts[1]) : "?"
            let ua = req.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("user-agent:") } ?? "user-agent: (none)"
            lock.lock(); lines.append((path, "\(first) | \(ua)")); lock.unlock()
            var ctype = "image/gif"; var body = Data([0x47,0x49,0x46,0x38,0x39,0x61,1,0,1,0,0x80,0,0,0,0,0,0xff,0xff,0xff,0x21,0xf9,4,1,0,0,0,0,0x2c,0,0,0,0,1,0,1,0,0,2,2,0x44,1,0,0x3b])
            if path.contains("css") || path.contains("import") { ctype = "text/css"; body = Data("body{}".utf8) }
            let head = "HTTP/1.1 200 OK\r\nContent-Type: \(ctype)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var resp = Data(head.utf8); resp.append(body)
            resp.withUnsafeBytes { _ = write(c, $0.baseAddress, resp.count) }
        }
        close(c)
    }
    public func snapshot() -> [(String, String)] { lock.lock(); defer { lock.unlock() }; return lines }
}

/// The product's importer call, verbatim: Mac MarkdownExport.writeRichText (CedricApp) and iOS
/// EditorViewController copy (ios/Owlink).
func importHTML(_ html: String) -> Bool {
    #if canImport(UIKit)
    return (try? NSAttributedString(data: Data(html.utf8),
        options: [.documentType: NSAttributedString.DocumentType.html,
                  .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)) != nil
    #else
    return NSAttributedString(html: Data(html.utf8), options: [.characterEncoding: String.Encoding.utf8.rawValue],
                              documentAttributes: nil) != nil
    #endif
}

func pump(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

public struct ProbeResult {
    public let json: String
    public let summary: String
    public let ok: Bool
}

/// Controls (no RichCopyHTML: the importer given raw markup) must each fetch; every probe through
/// `RichCopyHTML` must give no request. Fixtures: cases.json and cases2.json in `fixtures`.
public func runAll(fixtures: String) -> ProbeResult {
    precondition(Thread.isMainThread)
    let srv = CountingServer()
    let port = srv.port
    var report: [String: Any] = ["port": port]
    #if canImport(UIKit)
    let platform = "iOS \(UIDevice.current.systemVersion) (\(ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "?"))"
    #else
    let platform = "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
    #endif
    report["platform"] = platform
    let H = "http://127.0.0.1:\(port)"
    func reqs(_ id: String) -> [String] { srv.snapshot().filter { $0.0 == "/" + id || $0.0.hasPrefix("/" + id + "_") || $0.0.hasPrefix("/" + id + "?") }.map { $0.1 } }

    // Server self-test: the server is reachable from inside this process (a 0 below is then not vacuous).
    var selftest = "none"
    do {
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URL(string: "\(H)/selftest")!) { _, r, e in
            selftest = (r as? HTTPURLResponse).map { "status \($0.statusCode)" } ?? "error \(String(describing: e))"; sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 5)
    }
    report["selftest"] = selftest

    // CONTROLS: the importer on raw markup, WITHOUT RichCopyHTML.
    let controls: [(String, String)] = [
        ("ctrl-img", "<img src=\"\(H)/ctrl-img\">"),
        ("ctrl-css", "<p style=\"background:url(\(H)/ctrl-css)\">x</p>"),
        ("ctrl-import", "<style>@import url(\(H)/ctrl-import);</style>"),
    ]
    var ctl: [[String: Any]] = []
    var controlsOK = true
    for (id, html) in controls {
        let ok = importHTML(html)
        pump(1.5)
        let r = reqs(id)
        if r.isEmpty { controlsOK = false }
        ctl.append(["id": id, "input": html, "imported": ok, "requests": r])
    }
    report["controls"] = ctl

    // PROBES: every input through RichCopyHTML (as HTML and as Markdown, the product's way), then the importer.
    func load(_ name: String) -> [String] { (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: fixtures + "/" + name))) as? [String]) ?? [] }
    var inputs: [(String, String)] = []   // (id, html)
    for (set, cs) in [("c1", load("cases.json")), ("c2", load("cases2.json"))] {
        for (i, raw) in cs.enumerated() { inputs.append(("\(set)-\(i)", raw)) }
    }
    let loaded = inputs.count
    // file: sources naming a host (HK-47 2026-12-14): the HTTP server cannot see an SMB/WebDAV loader, so these
    // check the output (src removed) as well as the request count.
    let fileRows = ["file://127.0.0.1:\(port)/share/x.png", "file://127.0.0.1/Volumes/share/x.png", "file:///Volumes/share/x.png",
                    "file:///net/127.0.0.1/x.png", "file://localhost/Volumes/share/x.png", "file:////127.0.0.1:\(port)/f-x.png"]
    for (i, src) in fileRows.enumerated() { inputs.append(("f-\(i)", "<img src=\"\(src)\">")) }
    var probes: [[String: Any]] = []
    var fileSrcKept = 0
    for (id, raw) in inputs {
        let input = raw.replacingOccurrences(of: "evil.test/x", with: "127.0.0.1:\(port)/\(id)")
                       .replacingOccurrences(of: "evil.test/y", with: "127.0.0.1:\(port)/\(id)_y")
        for mode in ["html", "markdown"] {
            let key = id + "~" + mode
            let page = mode == "html" ? RichCopyHTML.sanitize(input) : RichCopyHTML.make(markdown: input, vault: nil)
            // attribute requests to this probe by renaming its port path
            let doc = page.replacingOccurrences(of: "127.0.0.1:\(port)/\(id)", with: "127.0.0.1:\(port)/\(key)")
            if id.hasPrefix("f-"), page.contains("<img") { fileSrcKept += 1 }
            let ok = importHTML(doc)
            pump(0.25)
            probes.append(["id": id, "mode": mode, "imported": ok, "survives": page.contains("127.0.0.1"), "requests": [] as [String], "_key": key])
        }
    }
    pump(2.0)   // late loads
    var fetched = 0
    var fetchedIDs: [String] = []
    for i in 0..<probes.count {
        let r = reqs(probes[i]["_key"] as! String)
        probes[i]["requests"] = r; probes[i].removeValue(forKey: "_key")
        if !r.isEmpty { fetched += 1; fetchedIDs.append("\(probes[i]["id"]!)~\(probes[i]["mode"]!)") }
    }
    report["probes"] = probes
    report["serverLog"] = srv.snapshot().map { $0.1 }
    let controlLines = ctl.map { "CONTROL \($0["id"]!): requests=\(($0["requests"] as! [String]).count) \(($0["requests"] as! [String]).first ?? "-")" }
    // Any request at all after the controls, attributed to a probe or not.
    let stray = srv.snapshot().filter { !$0.0.hasPrefix("/selftest") && !$0.0.hasPrefix("/ctrl-") }.count
    let ok = controlsOK && fetched == 0 && stray == 0 && selftest.hasPrefix("status 200") && fileSrcKept == 0 && loaded == 296
    let summary = (["PLATFORM \(platform)", "SELFTEST \(selftest)"] + controlLines + [
        "INPUTS html-fixtures=\(loaded) file-rows=\(fileRows.count) probes-run=\(probes.count) (each as html and markdown)",
        "PROBES fetched=\(fetched) \(fetchedIDs.prefix(10)) non-control-requests=\(stray)", "FILE-ROWS kept-img=\(fileSrcKept)",
        "SERVER-LOG-LINES \(srv.snapshot().count)"] + srv.snapshot().map { "  server: " + $0.1 } + [ok ? "PROBE PASS" : "PROBE FAIL"]).joined(separator: "\n")
    let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    return ProbeResult(json: String(decoding: data, as: UTF8.self), summary: summary, ok: ok)
}
