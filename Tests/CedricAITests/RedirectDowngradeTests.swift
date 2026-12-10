import Testing
import Foundation
@testable import CedricAI
import CedricCore

/// An https endpoint (default port) that answers every POST with a 307 or 308 to the same host over http, as a
/// misconfigured or hostile server would. Records every request it is given, by scheme.
final class DowngradeStubProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable { let scheme: String; let method: String; let body: String }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String: [Seen]] = [:]
    nonisolated(unsafe) private static var status: [String: Int] = [:]

    static func arm(host: String, status code: Int) { lock.withLock { seen[host] = []; status[host] = code } }
    static func requests(host: String) -> [Seen] { lock.withLock { seen[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host else { return }
        var data = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(contentsOf: buf[0..<n]) }
        }
        let code = Self.lock.withLock { () -> Int in
            Self.seen[host, default: []].append(Seen(scheme: url.scheme ?? "", method: request.httpMethod ?? "", body: String(decoding: data, as: UTF8.self)))
            return Self.status[host] ?? 307
        }
        if url.scheme == "https" {
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            comps.scheme = "http"
            var next = URLRequest(url: comps.url!)
            next.httpMethod = request.httpMethod
            next.httpBody = data
            let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Location": comps.url!.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: resp)
            // Whatever the session decides, this request is over: a followed redirect starts its own.
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
            let json = #"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}]}"#
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

@Suite struct RedirectDowngradeTests {
    static let marker = "REDIRECT-PROBE-BODY"

    private func client(host: String) -> LocalModelClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [DowngradeStubProtocol.self]
        return LocalModelClient(baseURL: URL(string: "https://\(host)/v1")!, session: URLSession(configuration: cfg)).withoutRealDeadline()
    }

    private func check(host: String, code: Int) {
        let seen = DowngradeStubProtocol.requests(host: host)
        #expect(seen.filter { $0.scheme == "https" }.count == 1, "exactly one POST reaches the https endpoint (\(code)): \(seen.map(\.scheme))")
        #expect(seen.first?.body.contains(Self.marker) == true, "that one carries the body")
        #expect(seen.filter { $0.scheme == "http" }.isEmpty, "nothing, and no body, reaches http (\(code)): \(seen.map(\.scheme))")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(307, "10.73.0.1"), (308, "10.73.0.2")])
    func chatIsNotResentOverHttp(code: Int, host: String) async {
        DowngradeStubProtocol.arm(host: host, status: code)
        var failed = false
        do { _ = try await client(host: host).chat(model: "m", messages: [ChatMessage(role: "user", content: Self.marker)], maxTokens: 8) } catch { failed = true }
        #expect(failed, "the refused redirect fails the request (\(code))")
        check(host: host, code: code)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(307, "10.73.0.3"), (308, "10.73.0.4")])
    func chatStreamIsNotResentOverHttp(code: Int, host: String) async {
        DowngradeStubProtocol.arm(host: host, status: code)
        var failed = false
        do {
            _ = try await client(host: host).chatStream(model: "m", messages: [["role": "user", "content": Self.marker]], tools: nil, maxTokens: 8) { _ in }
        } catch { failed = true }
        #expect(failed, "the refused redirect fails the stream (\(code))")
        check(host: host, code: code)
    }
}
