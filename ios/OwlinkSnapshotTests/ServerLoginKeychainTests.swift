import XCTest
import CedricAI
import Security

/// astra-785: the store the app uses, on the simulator's own Keychain (a service name of its own).
final class ServerLoginKeychainTests: XCTestCase {
    func testASignInIsKeptChangedAndDeleted() throws {
        let service = "Owlink tests \(UUID().uuidString)", server = "http://studio.local:1234"
        let probe: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "probe",
                                      kSecValueData: Data("x".utf8)]
        let status = SecItemAdd(probe as CFDictionary, nil)
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
        // A test bundle signed without entitlements has no Keychain; any other refusal is a failure.
        try XCTSkipIf(status == errSecMissingEntitlement, "no Keychain for a test bundle without entitlements")
        XCTAssertEqual(status, errSecSuccess)
        // A new store each time: what the last one remembered doesn't count.
        func store() -> KeychainServerLogins { KeychainServerLogins(service: service) }
        defer { store().delete(for: server) }
        XCTAssertNil(store().login(for: server))
        let first = ServerLogin(user: "ann", password: "one"), second = ServerLogin(user: "ann", password: "two%40")
        XCTAssertTrue(store().save(first, for: server))
        XCTAssertEqual(store().login(for: server), first)
        XCTAssertNil(store().login(for: "http://other.local:1234"), "only for its own server")
        XCTAssertTrue(store().save(second, for: server))
        XCTAssertEqual(store().login(for: server), second)
        store().delete(for: server)
        XCTAssertNil(store().login(for: server))
    }

    func testTheAppsTestsKeepSignInsInMemory() { XCTAssertTrue(ServerLogins.current is MemoryServerLogins) }
}
