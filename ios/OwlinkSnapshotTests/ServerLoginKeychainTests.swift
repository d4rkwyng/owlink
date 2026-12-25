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
        // A new store each time: what the last one remembered doesn't count.
        func store() -> KeychainServerLogins { KeychainServerLogins(service: service) }
        defer { store().delete(for: server) }
        XCTAssertNil(store().login(for: server))
        let first = ServerLogin(user: "ann", password: "one"), second = ServerLogin(user: "ann", password: "two%40")
        // A test bundle signed without entitlements has no Keychain (GitHub); any other refusal is a failure.
        // There the store says it saved nothing, still has the sign-in until it goes away, and leaves nothing behind.
        if status == errSecMissingEntitlement {
            let refused = store()
            XCTAssertFalse(refused.save(first, for: server))
            XCTAssertEqual(refused.login(for: server), first)
            XCTAssertNil(store().login(for: server))
            refused.delete(for: server)
            XCTAssertNil(refused.login(for: server))
            return
        }
        XCTAssertEqual(status, errSecSuccess)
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
