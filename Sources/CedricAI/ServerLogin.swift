import Foundation
import Security
import CedricCore

/// The sign-in part of a server address ("user:password@", and a query such as "?token=…"), percent-encoded as the URL
/// has it.
public struct ServerLogin: Codable, Sendable, Equatable {
    public var user: String?
    public var password: String?
    /// The whole query: which of its values are secret can't be told.
    public var query: String?

    public init(user: String?, password: String?, query: String? = nil) {
        self.user = user
        self.password = password
        self.query = query
    }

    /// The sign-in in `url`; nil when it has none.
    public init?(_ url: URL?) {
        guard let url, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        password = c.percentEncodedPassword
        user = c.percentEncodedUser ?? password.map { _ in "" }
        query = c.percentEncodedQuery.flatMap { $0.isEmpty ? nil : $0 }
        if user == nil, query == nil { return nil }
    }

    /// Whether it has a part that Settings doesn't show.
    public var hasSecret: Bool { password != nil || query != nil }

    /// `url` with this sign-in.
    public func added(to url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.percentEncodedPassword = nil
        c.percentEncodedUser = user
        if let password { c.percentEncodedPassword = password }
        c.percentEncodedQuery = query
        return c.url ?? url
    }

    /// `url` without any sign-in.
    public static func removed(from url: URL) -> URL {
        ServerLogin(url) == nil ? url : ServerLogin(user: nil, password: nil).added(to: url)
    }

    // MARK: As Settings shows it

    private static let mask = "***"

    private static func masked(_ part: Substring) -> String {
        guard let eq = part.firstIndex(of: "=") else { return mask }
        return part[...eq] + mask
    }

    /// Without the password, and with "***" for each value in the query.
    public var shown: ServerLogin {
        ServerLogin(user: user, password: nil,
                    query: query.map { $0.split(separator: "&", omittingEmptySubsequences: false).map(Self.masked).joined(separator: "&") })
    }

    /// A sign-in typed over the shown one: what still reads as shown is this one's, and nothing is taken from it for
    /// another server (`sameServer`).
    public func completing(_ typed: ServerLogin, sameServer: Bool) -> ServerLogin {
        var out = typed
        if sameServer, typed.password == nil, typed.user != nil, typed.user == user { out.password = password }
        var mine = sameServer ? (query ?? "").split(separator: "&", omittingEmptySubsequences: false) : []
        let parts = typed.query?.split(separator: "&", omittingEmptySubsequences: false).compactMap { part -> Substring? in
            guard Self.masked(part) == part else { return part }
            return mine.firstIndex { Self.masked($0) == part }.map { mine.remove(at: $0) }
        }
        out.query = parts.flatMap { $0.isEmpty ? nil : $0.joined(separator: "&") }
        return out
    }
}

/// Where sign-ins are kept, each under its server (`LocalEndpointPolicy.destinationKey`).
public protocol ServerLoginStore: Sendable {
    /// nil: none, or it can't be read now.
    func login(for server: String) -> ServerLogin?
    /// Whether it is stored.
    @discardableResult func save(_ login: ServerLogin, for server: String) -> Bool
    func delete(for server: String)
}

public enum ServerLogins {
    /// The Keychain in the app; memory in tests and in the app's own checks, which never touch the user's Keychain.
    public static let current: any ServerLoginStore = usesKeychain ? KeychainServerLogins() : MemoryServerLogins()

    static let usesKeychain: Bool = {
        let env = DevEnvironment.values
        let app = Bundle.main.bundleIdentifier.map(CedricVersion.appBundleIdentifiers.contains) ?? false
        let testing = NSClassFromString("XCTestCase") != nil || env["CEDRIC_CHECK"] != nil || env["CEDRIC_AI_DEFAULTS"] != nil
        return app && !testing
    }()
}

public final class MemoryServerLogins: ServerLoginStore, @unchecked Sendable {
    private let lock = NSLock()
    private var logins: [String: ServerLogin] = [:]
    public init() {}
    public func login(for server: String) -> ServerLogin? { lock.withLock { logins[server] } }
    public func save(_ login: ServerLogin, for server: String) -> Bool { lock.withLock { logins[server] = login }; return true }
    public func delete(for server: String) { lock.withLock { logins[server] = nil } }
}

/// One generic password for each server, on this device only (never synced). What was read or saved is remembered,
/// so the settings can be read before every request; one that couldn't be saved works until Owlink quits.
public final class KeychainServerLogins: ServerLoginStore, @unchecked Sendable {
    private let service: String
    private let lock = NSLock()
    private var known: [String: ServerLogin] = [:]

    public init(service: String = "Owlink AI server") { self.service = service }

    private func query(_ server: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: server]
    }

    public func login(for server: String) -> ServerLogin? {
        lock.withLock {
            if let l = known[server] { return l }
            var q = query(server)
            q[kSecReturnData] = true
            q[kSecMatchLimit] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
                  let l = try? JSONDecoder().decode(ServerLogin.self, from: data) else { return nil }
            known[server] = l
            return l
        }
    }

    public func save(_ login: ServerLogin, for server: String) -> Bool {
        lock.withLock {
            known[server] = login
            guard let data = try? JSONEncoder().encode(login) else { return false }
            let new: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            let updated = SecItemUpdate(query(server) as CFDictionary, new as CFDictionary)
            guard updated == errSecItemNotFound else { return updated == errSecSuccess }
            let item = query(server).merging(new) { $1 }
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
    }

    public func delete(for server: String) {
        lock.withLock {
            known[server] = nil
            SecItemDelete(query(server) as CFDictionary)
        }
    }
}
