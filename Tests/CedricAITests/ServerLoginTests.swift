import Foundation
import Testing
@testable import CedricAI

/// astra-785: a sign-in in the AI server's address goes to the login store, and works as before.
@Suite struct ServerLoginTests {
    /// A store that can refuse to save or read, as a locked Keychain does. Counts what it is asked.
    private final class Store: ServerLoginStore, @unchecked Sendable {
        private let lock = NSLock()
        private var _logins: [String: ServerLogin] = [:], _asked = 0, _locked = false
        var logins: [String: ServerLogin] { lock.withLock { _logins } }
        var asked: Int { lock.withLock { _asked } }
        var locked: Bool { get { lock.withLock { _locked } } set { lock.withLock { _locked = newValue } } }
        func login(for server: String) -> ServerLogin? { lock.withLock { _asked += 1; return _locked ? nil : _logins[server] } }
        func save(_ login: ServerLogin, for server: String) -> Bool {
            lock.withLock { _asked += 1; if !_locked { _logins[server] = login }; return !_locked }
        }
        func delete(for server: String) { lock.withLock { _asked += 1; _logins[server] = nil } }
    }

    private let address = "http://ann:s3cr%40t@studio.local:1234/v1"
    private let server = "http://studio.local:1234"

    private func custom(_ url: String) -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: url)!, model: "m")
    }

    private func with(_ run: (UserDefaults, Store) throws -> Void) rethrows {
        let (d, suite) = TestDefaults.make("cedric-tests-")
        defer { TestDefaults.remove(suite) }
        try run(d, Store())
    }

    /// Everything in the suite, as text.
    private func written(_ d: UserDefaults) -> String {
        let blob = d.data(forKey: LocalAISettings.defaultsKey).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return blob + " " + (d.string(forKey: "CedricLocalAILoginServer") ?? "")
    }

    private func isClean(_ d: UserDefaults) -> Bool { !written(d).contains("s3cr") && !written(d).contains("ann") }

    @Test func aSignInIsNotWrittenToTheSettings() {
        with { d, store in
            custom(address).save(to: d, logins: store)
            #expect(isClean(d), "\(written(d))")
            #expect(store.logins == [server: ServerLogin(user: "ann", password: "s3cr%40t")])
            #expect(LocalAISettings.load(from: d, logins: store) == custom(address), "requests go out as before")
        }
    }

    @Test func settingsFromAnEarlierVersionAreMovedWhenRead() throws {
        for backend in ["custom", "builtIn"] {
            try with { d, store in
                // As 0.7.6 wrote them: with another engine chosen, the address is in customURL.
                var json: [String: Any] = ["enabled": true, "backend": backend, "minInterval": 90, "pauseDelay": 5, "timeout": 20]
                json["baseURL"] = backend == "custom" ? address : "http://localhost:1234/v1"
                json["customURL"] = address
                d.set(try JSONSerialization.data(withJSONObject: json), forKey: LocalAISettings.defaultsKey)
                store.locked = true
                var s = LocalAISettings.load(from: d, logins: store)
                s.selectBackend(.custom)
                #expect(s.baseURL.absoluteString == address, "\(backend): not lost when it can't be stored")
                #expect(!isClean(d))
                store.locked = false
                s = LocalAISettings.load(from: d, logins: store)
                #expect(isClean(d), "\(backend): \(written(d))")
                s = LocalAISettings.load(from: d, logins: store)
                s.selectBackend(.custom)
                #expect(s.baseURL.absoluteString == address, "\(backend)")
                #expect(s.enabled)
            }
        }
    }

    @Test func itIsKeptWithAnotherEngineAndGoesWithTheAddress() {
        with { d, store in
            var s = custom(address)
            s.save(to: d, logins: store)
            s.selectBackend(.builtIn)
            s.save(to: d, logins: store)
            #expect(isClean(d) && store.logins.count == 1)
            s = LocalAISettings.load(from: d, logins: store)
            s.selectBackend(.custom)
            #expect(s.baseURL.absoluteString == address)
            // Another server: the old sign-in is deleted, and never goes to the new one.
            #expect(ServerAddressDraft.commit("other.local:1234", into: &s) == .applied(URL(string: "http://other.local:1234/v1")!))
            s.save(to: d, logins: store)
            #expect(store.logins.isEmpty)
            #expect(LocalAISettings.load(from: d, logins: store).baseURL.absoluteString == "http://other.local:1234/v1")
        }
    }

    @Test func aLockedStoreDoesNotLoseIt() {
        with { d, store in
            custom(address).save(to: d, logins: store)
            store.locked = true
            var s = LocalAISettings.load(from: d, logins: store)
            #expect(s.baseURL.absoluteString == "http://studio.local:1234/v1")
            s.minInterval = 300
            s.save(to: d, logins: store)
            store.locked = false
            s = LocalAISettings.load(from: d, logins: store)
            #expect(s.minInterval == 300 && s.baseURL.absoluteString == address)
        }
    }

    @Test func theSettingsFieldDoesNotShowThePassword() {
        with { d, store in
            var s = custom(address)
            #expect(s.shownAddress == "http://ann@studio.local:1234/v1")
            #expect(custom("http://studio.local:1234/v1").shownAddress == "http://studio.local:1234/v1")
            // Left alone, or its path changed: the same sign-in.
            #expect(ServerAddressDraft.commitOnDone(s.shownAddress, into: &s) == .unchanged)
            _ = ServerAddressDraft.commit(s.shownAddress, into: &s)
            #expect(s.baseURL.absoluteString == address && s.model == "m")
            let draft = LocalAISettings.ControlDraft(enabled: true, backend: .custom, addressText: s.shownAddress, model: "m",
                                                     minInterval: 300, automaticChecks: s.automaticChecks)
            if case .apply(let next) = s.readControls(draft) { #expect(next.baseURL.absoluteString == address && next.model == "m") }
            else { Issue.record("the field's own text is accepted") }
            // Another user or server has none; without the user it is removed.
            #expect(s.typedAddress("http://bob@studio.local:1234/v1")?.absoluteString == "http://bob@studio.local:1234/v1")
            #expect(s.typedAddress("http://ann@other.local:1234/v1")?.absoluteString == "http://ann@other.local:1234/v1")
            s.save(to: d, logins: store)
            _ = ServerAddressDraft.commit("http://studio.local:1234/v1", into: &s)
            s.save(to: d, logins: store)
            #expect(store.logins.isEmpty && ServerLogin(LocalAISettings.load(from: d, logins: store).baseURL) == nil)
        }
    }

    /// Password only, user only, and characters that need escaping come back as typed.
    @Test func everyFormComesBack() {
        for login in [":pw@", "ann@", "ann:@", "a%3Ab:p%2Fw%25@"] {
            with { d, store in
                let typed = "http://\(login)studio.local:1234/v1"
                custom(typed).save(to: d, logins: store)
                #expect(LocalAISettings.load(from: d, logins: store).baseURL.absoluteString == typed)
                #expect(!written(d).contains("@"), "\(login)")
            }
        }
    }

    // MARK: A query (astra-904)

    private let tokenAddress = "http://studio.local:1234/v1?token=s3cr%2Bt&v=2"

    @Test func aTokenIsNotWrittenToTheSettingsEither() throws {
        try with { d, store in
            custom(tokenAddress).save(to: d, logins: store)
            #expect(isClean(d) && !written(d).contains("token"), "\(written(d))")
            #expect(LocalAISettings.load(from: d, logins: store) == custom(tokenAddress), "requests go out as before")
            // As an earlier version wrote it.
            let (e, suite) = TestDefaults.make("cedric-tests-")
            defer { TestDefaults.remove(suite) }
            e.set(try JSONSerialization.data(withJSONObject: ["enabled": true, "backend": "custom", "minInterval": 90, "pauseDelay": 5,
                                                              "timeout": 20, "baseURL": tokenAddress]), forKey: LocalAISettings.defaultsKey)
            let fresh = Store()
            #expect(LocalAISettings.load(from: e, logins: fresh).baseURL.absoluteString == tokenAddress)
            #expect(isClean(e) && LocalAISettings.load(from: e, logins: fresh).baseURL.absoluteString == tokenAddress)
        }
    }

    /// 0.7.7 moved the user and password, and left the query behind.
    @Test func aTokenJoinsTheSignInThatWasMovedBefore() throws {
        try with { d, store in
            _ = store.save(ServerLogin(user: "ann", password: "s3cr%40t"), for: server)
            d.set(server, forKey: "CedricLocalAILoginServer")
            d.set(try JSONSerialization.data(withJSONObject: ["enabled": true, "backend": "custom", "minInterval": 90, "pauseDelay": 5,
                                                              "timeout": 20, "baseURL": tokenAddress]), forKey: LocalAISettings.defaultsKey)
            let both = "http://ann:s3cr%40t@studio.local:1234/v1?token=s3cr%2Bt&v=2"
            store.locked = true
            #expect(LocalAISettings.load(from: d, logins: store).baseURL.absoluteString == tokenAddress)
            #expect(store.logins[server]?.password == "s3cr%40t")
            store.locked = false
            for _ in 0..<2 { #expect(LocalAISettings.load(from: d, logins: store).baseURL.absoluteString == both) }
            #expect(isClean(d), "\(written(d))")
        }
    }

    @Test func theSettingsFieldMasksTheQuery() {
        with { d, store in
            var s = custom(tokenAddress)
            #expect(s.shownAddress == "http://studio.local:1234/v1?token=***&v=***")
            #expect(custom("http://studio.local:1234/v1?s3cr").shownAddress == "http://studio.local:1234/v1?***")
            #expect(ServerAddressDraft.commitOnDone(s.shownAddress, into: &s) == .unchanged)
            _ = ServerAddressDraft.commit(s.shownAddress, into: &s)
            #expect(s.baseURL.absoluteString == tokenAddress && s.model == "m")
            func typed(_ t: String) -> String? { s.typedAddress(t)?.absoluteString }
            #expect(typed("http://studio.local:1234/v1?token=***&v=3") == "http://studio.local:1234/v1?token=s3cr%2Bt&v=3")
            #expect(typed("http://studio.local:1234/v2?v=***&token=***") == "http://studio.local:1234/v2?v=2&token=s3cr%2Bt")
            #expect(typed("http://studio.local:1234/v1?token=new") == "http://studio.local:1234/v1?token=new")
            #expect(typed("http://studio.local:1234/v1") == "http://studio.local:1234/v1", "deleted")
            // Another server gets neither the values nor the mask.
            #expect(typed("http://other.local:1234/v1?token=***&v=***") == "http://other.local:1234/v1")
            s.save(to: d, logins: store)
            _ = ServerAddressDraft.commit("http://studio.local:1234/v1", into: &s)
            s.save(to: d, logins: store)
            #expect(store.logins.isEmpty)
        }
    }

    /// Without a sign-in the store (the Keychain) is never asked.
    @Test func anAddressWithoutOneNeverAsksTheStore() {
        with { d, store in
            var s = custom("http://studio.local:1234/v1")
            s.save(to: d, logins: store)
            s = LocalAISettings.load(from: d, logins: store)
            s.selectBackend(.builtIn)
            s.save(to: d, logins: store)
            _ = LocalAISettings.load(from: d, logins: store)
            #expect(store.asked == 0)
        }
    }

    /// GUARD: tests never use the real Keychain by default.
    @Test func testsKeepSignInsInMemory() { #expect(ServerLogins.current is MemoryServerLogins) }
}
