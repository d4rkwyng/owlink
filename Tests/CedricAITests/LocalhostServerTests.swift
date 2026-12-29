import Foundation
import Testing
@testable import CedricAI

/// `localhost` is two addresses, 127.0.0.1 and ::1, and a server may listen on one of them only.
@Suite struct LocalhostServerTests {
    /// A server on ::1 that answers every request with a list of one model.
    private final class SixOnly: @unchecked Sendable {
        let fd: Int32
        let port: Int

        init() throws {
            let fd = socket(AF_INET6, SOCK_STREAM, 0)
            self.fd = fd
            var a = sockaddr_in6()
            a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            a.sin6_family = sa_family_t(AF_INET6)
            a.sin6_addr = in6addr_loopback
            var size = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let ok = withUnsafeMutablePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, size) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &size) == 0
                }
            }
            port = Int(UInt16(bigEndian: a.sin6_port))
            try #require(ok, "no socket on ::1")
            Thread.detachNewThread {
                while case let c = accept(fd, nil, nil), c >= 0 {
                    var on: Int32 = 1
                    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                    var buf = [UInt8](repeating: 0, count: 4096)
                    if read(c, &buf, buf.count) > 0 {
                        let body = #"{"data":[{"id":"six"}]}"#
                        let answer = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                        _ = answer.withCString { write(c, $0, strlen($0)) }
                    }
                    close(c)
                }
            }
        }

        deinit { close(fd) }

        /// Another program may have the same port on 127.0.0.1, and would answer there: then another port.
        static func alone() throws -> SixOnly {
            for _ in 0..<20 {
                let s = try SixOnly()
                if LocalEndpointPolicy.refusesConnection("127.0.0.1", port: s.port) { return s }
            }
            throw POSIXError(.EADDRINUSE)
        }
    }

    private func client(_ url: String, refusing: Set<String>) throws -> LocalModelClient {
        var c = LocalModelClient(baseURL: try #require(URL(string: url)))
        c.resolver = { _ in ["127.0.0.1", "::1"] }
        c.refusesConnection = { address, _ in refusing.contains(address) }
        return c
    }

    @Test(.timeLimit(.minutes(5))) func aServerOnTheIPv6AddressOnlyIsReached() async throws {
        let server = try SixOnly.alone()
        // A busy runner takes longer than the real 20 s deadline to get to the request.
        var c = LocalModelClient(baseURL: try #require(URL(string: "http://localhost:\(server.port)/v1"))).withoutRealDeadline()
        c.resolver = { _ in ["127.0.0.1", "::1"] }
        let models = try await c.listModels()
        #expect(models.map(\.id) == ["six"])
        #expect(!LocalEndpointPolicy.refusesConnection("::1", port: server.port))
        #expect(LocalEndpointPolicy.refusesConnection("127.0.0.1", port: server.port))
        withExtendedLifetime(server) {}
    }

    @Test func theOtherAddressIsUsedOnlyWhenTheFirstRefuses() async throws {
        let url = "http://localhost:1234/v1"
        #expect(try await client(url, refusing: []).checkLocal().address == "127.0.0.1")
        #expect(try await client(url, refusing: ["::1"]).checkLocal().address == "127.0.0.1")
        #expect(try await client(url, refusing: ["127.0.0.1"]).checkLocal().address == "::1")
        #expect(try await client(url, refusing: ["127.0.0.1", "::1"]).checkLocal().address == "127.0.0.1", "no server at all")
    }

    /// Only this device's own addresses are ever tried ahead of a request.
    @Test func noOtherHostIsTried() async throws {
        var c = LocalModelClient(baseURL: try #require(URL(string: "http://studio.local:1234/v1")))
        c.resolver = { _ in ["192.168.1.20", "fd00::5"] }
        c.refusesConnection = { address, _ in Issue.record("\(address) was tried"); return true }
        #expect(try await c.checkLocal().address == "192.168.1.20")
        #expect(!LocalEndpointPolicy.refusesConnection("192.168.1.20", port: 1234))
    }
}
