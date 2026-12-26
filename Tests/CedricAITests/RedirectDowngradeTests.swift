import Testing
import Foundation
@testable import CedricAI
import CedricCore

/// astra-784: an https AI server that answers a POST with a 307 or 308 to the same host and port
/// over plain http must not get the request body (the document's text) resent in cleartext.
/// Driven through the shared `StubServer` (its `Response.location`), not a second URLProtocol.
@Suite(.userAsked) struct RedirectDowngradeTests {
    static let marker = "REDIRECT-PROBE-BODY"
    static let okJSON = #"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}]}"#

    /// Each request's scheme and body, as the server saw them.
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(scheme: String, body: String)] = []
        func add(_ scheme: String, _ body: String) { lock.withLock { items.append((scheme, body)) } }
        var all: [(scheme: String, body: String)] { lock.withLock { items } }
    }

    /// The server: https on its port redirects with `code` to http on the same host and port;
    /// http answers 200, so a followed redirect would succeed and be seen.
    private func arm(code: Int) -> (StubServer, Seen) {
        let server = StubServer(), seen = Seen()
        server.route("/v1/chat/completions") { request, body in
            let scheme = request.url?.scheme ?? ""
            seen.add(scheme, String(decoding: body ?? Data(), as: UTF8.self))
            guard scheme == "https", let url = request.url,
                  var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return StubServer.Response(status: 200, body: Data(Self.okJSON.utf8))
            }
            c.scheme = "http"
            return StubServer.Response(status: code, body: Data(), location: c.url!)
        }
        return (server, seen)
    }

    private func client(_ server: StubServer) -> LocalModelClient {
        LocalModelClient(baseURL: URL(string: "https://localhost:\(server.port)/v1")!, session: server.session).withoutRealDeadline()
    }

    private func check(_ seen: Seen, code: Int) {
        let all = seen.all
        #expect(all.filter { $0.scheme == "https" }.count == 1, "exactly one POST reaches the https endpoint (\(code)): \(all.map(\.scheme))")
        #expect(all.first?.body.contains(Self.marker) == true, "that one carries the body")
        #expect(all.filter { $0.scheme == "http" }.isEmpty, "nothing, and no body, reaches http (\(code)): \(all.map(\.scheme))")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [307, 308])
    func chatIsNotResentOverHttp(code: Int) async {
        let (server, seen) = arm(code: code)
        var failed: (any Error)?
        do { _ = try await client(server).chat(model: "m", messages: [ChatMessage(role: "user", content: Self.marker)], maxTokens: 8) } catch { failed = error }
        #expect(failed as? LocalAIError == .redirectRefused(insecure: true), "the refused redirect fails the request, and says why (\(code))")
        check(seen, code: code)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [307, 308])
    func chatStreamIsNotResentOverHttp(code: Int) async {
        let (server, seen) = arm(code: code)
        var failed: (any Error)?
        do {
            _ = try await client(server).chatStream(model: "m", messages: [["role": "user", "content": Self.marker]], tools: nil, maxTokens: 8) { _ in }
        } catch { failed = error }
        #expect(failed as? LocalAIError == .redirectRefused(insecure: true), "the refused redirect fails the stream, and says why (\(code))")
        check(seen, code: code)
    }

    @Test func anotherAddressIsNamedAsSuch() async {
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in
            StubServer.Response(status: 307, body: Data(), location: URL(string: "https://elsewhere.example/v1/chat/completions")!)
        }
        await #expect(throws: LocalAIError.redirectRefused(insecure: false)) {
            _ = try await client(server).chat(model: "m", messages: [ChatMessage(role: "user", content: "x")], maxTokens: 8)
        }
    }

    /// GUARD: an ordinary error keeps its number.
    @Test func anErrorIsStillAnError() async {
        let server = StubServer()
        server.route("/v1/chat/completions") { _, _ in StubServer.Response(status: 503, body: Data()) }
        await #expect(throws: LocalAIError.http(503)) {
            _ = try await client(server).chat(model: "m", messages: [ChatMessage(role: "user", content: "x")], maxTokens: 8)
        }
    }

    /// astra-630: a redirect Owlink follows sends the text a second time, so it asks the gate again.
    @Test(arguments: [false, true]) func aRedirectAsksTheGateAgain(quietBegan: Bool) async {
        let server = StubServer(), seen = Seen(), quiet = Locked(false)
        server.route("/v1/chat/completions") { request, body in
            seen.add(request.url?.path ?? "", String(decoding: body ?? Data(), as: UTF8.self))
            quiet.mutate { $0 = quietBegan }
            return StubServer.Response(status: 307, body: Data(), location: URL(string: "https://localhost:\(server.port)/v1/other")!)
        }
        server.route("/v1/other") { request, body in
            seen.add(request.url?.path ?? "", String(decoding: body ?? Data(), as: UTF8.self))
            return StubServer.Response(status: 200, body: Data(Self.okJSON.utf8))
        }
        var failed: (any Error)?
        do {
            _ = try await SendGate.$current.withValue(SendGate.Check { quiet.mutate { !$0 } }) {
                try await client(server).chat(model: "m", messages: [ChatMessage(role: "user", content: Self.marker)], maxTokens: 8)
            }
        } catch { failed = error }
        #expect(seen.all.map(\.scheme) == (quietBegan ? ["/v1/chat/completions"] : ["/v1/chat/completions", "/v1/other"]))
        #expect(failed as? LocalAIError == (quietBegan ? .cancelled : nil))
    }
}
