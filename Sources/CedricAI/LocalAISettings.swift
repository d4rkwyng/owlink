import Foundation

/// The user-facing settings for the owl's local-AI hints.
///
/// Privacy defaults: `enabled` is **false**. When enabled, requests go only
/// to `baseURL`, which must be a loopback, `.local`, or private-network
/// (RFC 1918 / CGNAT / link-local) host — see `LocalEndpointPolicy`. The one
/// exception is `Backend.online`, which only Ask Cedric uses (`OnlineAsk`).
public struct LocalAISettings: Codable, Sendable, Equatable {
    /// Where the AI runs ("engine"), in Settings › Cedric's order.
    /// `custom` is another Mac on the network (raw value kept for saved
    /// settings). `builtIn` is Cedric's own engine (llama.cpp, models
    /// downloaded in the app); `apple` is Apple Intelligence's on-device model.
    public enum Backend: String, Codable, Sendable, CaseIterable {
        case builtIn, lmStudio, ollama, custom, apple
        /// A service on the internet (`OnlineService`), with the person's own key. Never used by anything automatic.
        case online

        public var defaultBaseURL: URL {
            switch self {
            case .ollama: return URL(string: "http://localhost:11434/v1")!
            case .online: return OnlineService.claude.address!
            default: return URL(string: "http://localhost:1234/v1")!
            }
        }

        /// Talks to an OpenAI-compatible server at `baseURL`.
        /// (`usesLocalServer`), or to an online service.
        public var usesServer: Bool { usesLocalServer || self == .online }

        /// Its server is on this Mac or the local network.
        public var usesLocalServer: Bool { self == .lmStudio || self == .ollama || self == .custom }
    }

    public var enabled: Bool
    public var backend: Backend
    /// The OpenAI-compatible root, ending in `/v1`.
    public var baseURL: URL
    /// The address typed for Custom, kept while another engine is chosen (nil: none was).
    public private(set) var customURL: URL?
    /// Which online service was chosen last (nil: none was).
    public private(set) var onlineService: OnlineService?
    /// The address typed for `OnlineService.other`, kept while something else is chosen.
    public private(set) var onlineURL: URL?
    /// Custom's sign-in is stored but couldn't be read (the Keychain is locked): saving these settings keeps it.
    private var loginUnread = false
    /// The model id as `/v1/models` lists it; nil = `ModelPicker.pick`: the loaded one, else a small Qwen.
    public var model: String?
    /// Minimum seconds between two requests for the same document.
    public var minInterval: TimeInterval
    /// Typing must pause this long before a check is considered.
    public var pauseDelay: TimeInterval
    /// Hard cap on one request, cancelled sooner by a new edit.
    public var timeout: TimeInterval
    /// A document must have been open and idle this long before the AI
    /// looks at it (any engine). Not shown in Settings; tests shorten it.
    public var minIdle: TimeInterval
    /// Ask the model on its own after typing pauses. Off by default for
    /// servers and on Intel Macs; "Ask AI Now" remains available.
    public var automaticChecks: Bool
    /// Built-in engine only: load the model when Owlink starts (and when
    /// this is turned on), off the main thread and under the watchdog.
    /// Off by default: then the built-in model is loaded only when the user
    /// asks (Ask Cedric, Review, Ask AI Now, Check Grammar with Cedric…),
    /// and automatic hints use it only after that. Settings saved before
    /// this existed load with it off.
    public var loadModelAtLaunch: Bool

    /// True on Apple silicon for on-device engines; false on Intel, where
    /// a model on the CPU would compete with typing.
    public static var defaultAutomaticChecks: Bool {
        #if arch(x86_64)
        return false
        #else
        return true
        #endif
    }

    public static func defaultAutomaticChecks(for backend: Backend) -> Bool {
        backend.usesServer ? false : defaultAutomaticChecks
    }

    public static func shouldShowAutomaticServerNotice(backend: Backend, automaticChecks: Bool,
                                                       acknowledged: Bool) -> Bool {
        backend.usesServer && automaticChecks && !acknowledged
    }

    /// The first notice's approval (version 1): a Bool saved after the old "visible text"
    /// notice. It is never read as approval any more (see `serverConsentVersionKey`).
    public static let serverAutomaticChecksAcknowledgedKey = "CedricServerAutomaticChecksAcknowledged"

    /// The version of the automatic-checks notice the user confirmed, an Int
    /// (absent = never). Version 2 is the wording that says what is really
    /// sent: the text around the viewport, or a short document whole.
    public static let serverConsentVersionKey = "CedricServerAutomaticChecksConsentVersion"
    /// Bump when the notice's meaning changes; every older approval then
    /// stops counting until it is confirmed again.
    public static let currentServerConsentVersion = 2

    /// Whether the stored approval is for the current notice. The old Bool
    /// key (version 1) and an unreadable value both count as not approved.
    public static func hasCurrentServerConsent(in defaults: UserDefaults) -> Bool {
        defaults.integer(forKey: serverConsentVersionKey) >= currentServerConsentVersion
    }

    /// Records approval of the current notice.
    public static func recordServerConsent(in defaults: UserDefaults) {
        let saved = load(from: defaults, defaultBackend: .builtIn)
        if saved.backend.usesServer { recordServerConsent(in: defaults, for: saved.baseURL) }
        else {
            migrateServerConsent(in: defaults)
            defaults.set(currentServerConsentVersion, forKey: serverConsentVersionKey)
        }
    }

    // MARK: One-time re-consent prompt

    /// The notice version the one-time re-consent prompt was last shown for
    /// (an Int; absent = never). "Not now" stores the current version here
    /// so the prompt never comes back for it.
    public static let reconsentPromptShownVersionKey = "CedricServerAutomaticChecksConsentPromptShownVersion"

    /// Whether an automatic check that is about to send to a server must
    /// first show the one-time re-consent prompt: the saved settings have
    /// the AI and automatic checks on for a server (so they were on under
    /// the old notice, whose approval no longer counts), the current notice
    /// is not approved, and the prompt has not been shown for it. A fresh
    /// install never has automatic checks on for a server, so it never asks.
    public static func reconsentPromptNeeded(in defaults: UserDefaults) -> Bool {
        migrateServerConsent(in: defaults)
        let saved = load(from: defaults, defaultBackend: .builtIn)
        guard saved.enabled, saved.backend.usesServer, saved.automaticChecks,
              !hasServerConsent(for: saved.baseURL, in: defaults) else { return false }
        let shown = defaults.stringArray(forKey: reconsentPromptShownDestinationsKey) ?? []
        return !shown.contains(LocalEndpointPolicy.destinationKey(saved.baseURL))
    }

    /// "Not now": the prompt is spent for this notice version, and automatic
    /// checks are saved as off (turning them on again in Settings shows the
    /// Settings notice, as before).
    public static func declineReconsent(in defaults: UserDefaults) {
        var saved = load(from: defaults, defaultBackend: .builtIn)
        saved.automaticChecks = false
        saved.save(to: defaults)
        if saved.backend.usesServer { recordReconsentPromptShown(in: defaults, for: saved.baseURL) }
        defaults.set(currentServerConsentVersion, forKey: reconsentPromptShownVersionKey)
    }

    // MARK: Notice wording (shared by the Settings dialog and the prompt, Mac and iOS)

    /// "LM Studio at host", "Ollama at host" or "the server at host"; nil for
    /// engines without a server.
    public var consentServerName: String? {
        let host = baseURL.host ?? baseURL.absoluteString
        switch backend {
        case .lmStudio: return String(localized: "LM Studio at \(host)")
        case .ollama: return String(localized: "Ollama at \(host)")
        case .custom: return String(localized: "the server at \(host)")
        // Nothing automatic goes there, so there is nothing to allow.
        case .builtIn, .apple, .online: return nil
        }
    }

    public static func consentTitle(server: String) -> String {
        String(localized: "Allow automatic checks to send text to \(server)?")
    }

    public static func consentMessage(server: String) -> String {
        String(localized: "While automatic checks are on, Cedric will send the text around what you're looking at (up to 8 KB; a short document is sent whole) and the file's name to \(server) for automatic checks and automatic AI grammar. Such a server must be at a private address (your local network or your Tailscale network), not a public one; a Tailscale address can be a computer outside your home.")
    }

    /// Added under the notice in the one-time prompt. `settingsPath` is where
    /// the checkbox is: "Settings › Cedric" on the Mac, "Settings › Cedric AI" on iOS.
    public static func reconsentNote(settingsPath: String) -> String {
        String(localized: "You had automatic checks on before this notice was reworded, so they are paused until you confirm. Not now leaves them off; turn them on again in \(settingsPath), under “Check automatically”.")
    }

    /// Leaves unacknowledged automatic server checks off without changing saved settings.
    public func applyingServerAutomaticAcknowledgement(_ acknowledged: Bool) -> LocalAISettings {
        var settings = self
        if Self.shouldShowAutomaticServerNotice(backend: backend, automaticChecks: automaticChecks,
                                                acknowledged: acknowledged) {
            settings.automaticChecks = false
        }
        return settings
    }

    public init(enabled: Bool = false,
                backend: Backend = .builtIn,
                baseURL: URL? = nil,
                model: String? = nil,
                minInterval: TimeInterval = 90,
                pauseDelay: TimeInterval = 5,
                timeout: TimeInterval = 20,
                minIdle: TimeInterval = 10,
                automaticChecks: Bool? = nil,
                loadModelAtLaunch: Bool = false) {
        self.enabled = enabled
        self.backend = backend
        self.baseURL = baseURL ?? backend.defaultBaseURL
        self.model = model
        self.minInterval = minInterval
        self.pauseDelay = pauseDelay
        self.timeout = timeout
        self.minIdle = minIdle
        self.automaticChecks = backend != .online && (automaticChecks ?? Self.defaultAutomaticChecks(for: backend))
        self.loadModelAtLaunch = loadModelAtLaunch
    }

    enum CodingKeys: String, CodingKey {
        case enabled, backend, baseURL, model, minInterval, pauseDelay, timeout, minIdle, automaticChecks, loadModelAtLaunch, customURL,
             onlineService, onlineURL
    }

    /// An address is written without its sign-in, which `save(to:)` stores apart.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(backend, forKey: .backend)
        try c.encode(ServerLogin.removed(from: baseURL), forKey: .baseURL)
        try c.encodeIfPresent(customURL.map(ServerLogin.removed(from:)), forKey: .customURL)
        try c.encodeIfPresent(onlineService, forKey: .onlineService)
        try c.encodeIfPresent(onlineURL, forKey: .onlineURL)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encode(minInterval, forKey: .minInterval)
        try c.encode(pauseDelay, forKey: .pauseDelay)
        try c.encode(timeout, forKey: .timeout)
        try c.encode(minIdle, forKey: .minIdle)
        try c.encode(automaticChecks, forKey: .automaticChecks)
        try c.encode(loadModelAtLaunch, forKey: .loadModelAtLaunch)
    }

    /// Settings saved before `minIdle` or `automaticChecks` existed still
    /// load (with this Mac's defaults).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        backend = try c.decode(Backend.self, forKey: .backend)
        baseURL = try c.decode(URL.self, forKey: .baseURL)
        customURL = try? c.decodeIfPresent(URL.self, forKey: .customURL)
        onlineService = try? c.decodeIfPresent(OnlineService.self, forKey: .onlineService)
        onlineURL = try? c.decodeIfPresent(URL.self, forKey: .onlineURL)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        minInterval = try c.decode(TimeInterval.self, forKey: .minInterval)
        pauseDelay = try c.decode(TimeInterval.self, forKey: .pauseDelay)
        timeout = try c.decode(TimeInterval.self, forKey: .timeout)
        minIdle = try c.decodeIfPresent(TimeInterval.self, forKey: .minIdle) ?? 10
        automaticChecks = try c.decodeIfPresent(Bool.self, forKey: .automaticChecks) ?? Self.defaultAutomaticChecks(for: backend)
        if backend == .online { automaticChecks = false }
        loadModelAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .loadModelAtLaunch) ?? false
    }

    /// Settings › Cedric, under "Load model at launch": the one line shown
    /// (the full note below is its tooltip).
    public static let loadModelAtLaunchShortNote = "Off: automatic hints wait until you first ask Cedric."
    /// Settings › Cedric's tooltip for "Load model at launch", word for word.
    public static let loadModelAtLaunchNote = "Off: automatic hints use the built-in model only after you have asked Cedric something since Owlink started. On: Owlink loads it in the background when it starts."

    public static let `default` = LocalAISettings()

    public static let defaultsKey = "CedricLocalAISettings"

    /// The saved settings; with nothing saved, the defaults with the best
    /// engine this Mac has (`AIEngines.defaultBackend`). Still off.
    public static func load(from defaults: UserDefaults = .standard,
                            defaultBackend: @autoclosure () -> Backend = AIEngines.defaultBackend(),
                            logins: any ServerLoginStore = ServerLogins.current) -> LocalAISettings {
        guard var s = stored(in: defaults) else { return LocalAISettings(backend: defaultBackend()) }
        if ServerLogin(s.baseURL) != nil || ServerLogin(s.customURL) != nil {
            s = movingLogin(in: defaults, logins: logins) ?? s
        } else if let server = defaults.string(forKey: loginServerKey), let url = s.serverAddress,
                  server == LocalEndpointPolicy.destinationKey(url) {
            if let login = logins.login(for: server) { s.serverAddress = login.added(to: url) } else { s.loginUnread = true }
        }
        return s
    }

    /// The server (`LocalEndpointPolicy.destinationKey`) whose sign-in is in the login store. Absent for an address
    /// without one, and then the store is never asked.
    static let loginServerKey = "CedricLocalAILoginServer"

    private static let savingLock = NSRecursiveLock()

    private static func stored(in defaults: UserDefaults) -> LocalAISettings? {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(LocalAISettings.self, from: $0) }
    }

    /// Custom's address, in use or kept while another engine is chosen: the only one that can have a sign-in.
    private var serverAddress: URL? {
        get { backend == .custom ? baseURL : customURL }
        set {
            guard let newValue else { return }
            if backend == .custom { baseURL = newValue } else { customURL = newValue }
        }
    }

    /// Settings saved by an earlier version, saved again as this one does. If the sign-in can't be stored they stay
    /// as they are, and the next read tries again.
    private static func movingLogin(in defaults: UserDefaults, logins: any ServerLoginStore) -> LocalAISettings? {
        savingLock.withLock {
            // Read again: another thread may have saved since.
            guard var s = stored(in: defaults) else { return nil }
            if let url = s.serverAddress, var login = ServerLogin(url) {
                let server = LocalEndpointPolicy.destinationKey(url)
                // 0.7.7 stored the user and password, and left a query in the settings.
                if login.user == nil, defaults.string(forKey: loginServerKey) == server {
                    guard let kept = logins.login(for: server) else { s.loginUnread = true; return s }
                    login = ServerLogin(user: kept.user, password: kept.password, query: login.query)
                    s.serverAddress = login.added(to: url)
                }
                if !logins.save(login, for: server) { return s }
            }
            s.save(to: defaults, logins: logins)
            return s
        }
    }

    /// One change made in a Settings window: applied to the settings as they are saved now, never to the copy the
    /// window has shown since it opened. With two windows, saving that copy brought back what had been changed in
    /// the other one (Cedric AI or its automatic checks, turned off there). `shown` becomes what is saved.
    @discardableResult
    public static func change<R>(_ shown: inout LocalAISettings, in defaults: UserDefaults,
                                 load: (UserDefaults) -> LocalAISettings, _ edit: (inout LocalAISettings) -> R) -> R {
        var saved = load(defaults)
        let wereOn = saved.automaticChecks
        let result = edit(&saved)
        saved.saveKeepingHeldChecks(to: defaults, turnedOff: wereOn && !saved.automaticChecks)
        shown = saved
        return result
    }

    /// Saves what a Settings window shows. Automatic checks that wait for the notice are shown as off
    /// (`applyingServerAutomaticAcknowledgement`), so saving them as shown turned them off for good: Confirm in the
    /// notice then had nothing left to turn on (astra-577). They stay saved as on while the same server still waits
    /// for its first answer. Nothing is sent on its own before Confirm either way.
    /// `turnedOff`: they were shown as on and the user turned them off, which is always saved.
    public func saveKeepingHeldChecks(to defaults: UserDefaults, turnedOff: Bool = false) {
        var kept = self
        if !turnedOff, !automaticChecks, backend.usesServer {
            let before = Self.load(from: defaults, defaultBackend: .builtIn)
            let server = LocalEndpointPolicy.destinationKey(baseURL)
            if before.automaticChecks, before.backend == backend, LocalEndpointPolicy.destinationKey(before.baseURL) == server,
               !Self.hasServerConsent(for: baseURL, in: defaults),
               !(defaults.stringArray(forKey: Self.reconsentPromptShownDestinationsKey) ?? []).contains(server) {
                kept.automaticChecks = true
            }
        }
        kept.save(to: defaults)
    }

    public func save(to defaults: UserDefaults = .standard, logins: any ServerLoginStore = ServerLogins.current) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        Self.savingLock.withLock {
            let server = serverAddress.map(LocalEndpointPolicy.destinationKey)
            let before = defaults.string(forKey: Self.loginServerKey)
            var now: String?
            if let server, var login = ServerLogin(serverAddress) {
                // The user and password there couldn't be read before: they stay.
                if loginUnread, server == before, login.user == nil, let kept = logins.login(for: server) {
                    login.user = kept.user
                    login.password = kept.password
                }
                if logins.login(for: server) != login { logins.save(login, for: server) }
                now = server
            } else if loginUnread, server == before {
                now = before
            }
            if now != before { defaults.set(now, forKey: Self.loginServerKey) }
            defaults.set(data, forKey: Self.defaultsKey)
            if let before, before != now { logins.delete(for: before) }
        }
    }

    // MARK: The address in Settings

    /// The address as Settings shows it: never with the password or a value in the query.
    public var shownAddress: String {
        guard let login = ServerLogin(baseURL), login.hasSecret else { return baseURL.absoluteString }
        return login.shown.added(to: baseURL).absoluteString
    }

    /// The address typed in Settings (`parseEndpoint`). The field doesn't show the password, so an address for the
    /// same user on the same server, typed without one, keeps the one it has. So does a query value left as "***".
    public func typedAddress(_ raw: String) -> URL? {
        guard let url = Self.parseEndpoint(raw) else { return nil }
        guard let typed = ServerLogin(url), let has = ServerLogin(baseURL) else { return url }
        let same = LocalEndpointPolicy.destinationKey(url) == LocalEndpointPolicy.destinationKey(baseURL)
        return has.completing(typed, sameServer: same).added(to: url)
    }
}

/// The one-time re-consent prompt ignores input for its first second, so a
/// key pressed while typing (a space) when it appears can't answer it. The
/// Mac sheet and the iOS alert keep their buttons disabled for `inputDelay`
/// (Not now keeps the focus; it is the safe answer), and every answer goes
/// through `respond`, which refuses one that arrives sooner.
public struct ReconsentSheetGate: Sendable {
    public static let inputDelay: TimeInterval = 1.0

    public enum Choice: Sendable { case confirm, notNow }
    public enum Outcome: Sendable, Equatable { case ignored, confirmed, declined }

    public let shownAt: TimeInterval

    public init(shownAt: TimeInterval = ProcessInfo.processInfo.systemUptime) { self.shownAt = shownAt }

    public func acceptsInput(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        now - shownAt >= Self.inputDelay
    }

    /// Applies the answer and records it, or ignores it (nothing recorded,
    /// the prompt stays due) if it came inside the input delay.
    public func respond(_ choice: Choice, at now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                        in defaults: UserDefaults) -> Outcome {
        guard acceptsInput(at: now) else { return .ignored }
        switch choice {
        case .confirm:
            LocalAISettings.recordServerConsent(in: defaults)
            return .confirmed
        case .notNow:
            LocalAISettings.declineReconsent(in: defaults)
            return .declined
        }
    }
}

/// Keeps the provider on-device or on the LAN. Anything that resolves to a
/// public hostname or address is refused before a request is built.
public enum LocalEndpointPolicy {
    /// One server's identity: the scheme, the lower-cased host and the port, with the scheme's default port (80,
    /// 443) filled in when the URL has none; the path and anything after it do not count. Shared with astra-465's
    /// consent key.
    public static func destinationKey(_ url: URL) -> String {
        let scheme = (url.scheme ?? "").lowercased()
        var host = (url.host ?? "").lowercased()
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") { return true }
        if !host.contains(".") && !host.contains(":") { return true }   // bare LAN name, e.g. "studio"
        // Tailnet MagicDNS. A Funnel host is public; the client also
        // requires every resolved address to be private (resolvesPrivately).
        if host.hasSuffix(".ts.net") { return true }
        if host.contains(":") {
            // IPv6: loopback, unique-local fc00::/7, link-local fe80::/10
            // (with or without a zone, "fe80::1%en0").
            return isPrivateAddress(host)
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else {
            return false   // a dotted public hostname
        }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true   // CGNAT / Tailscale
        default: return false
        }
    }
}

extension LocalEndpointPolicy {
    /// A redirect stays on the same scheme-allowed host (and port), and never
    /// drops from https to http: that would resend the request body (the
    /// document's text) in cleartext.
    public static func allowsRedirect(from: URL, to: URL) -> Bool {
        guard isAllowed(to), let a = from.host?.lowercased(), let b = to.host?.lowercased(), a == b else { return false }
        if from.scheme?.lowercased() == "https", to.scheme?.lowercased() != "https" { return false }
        return from.port == to.port
    }

    /// An address split from its IPv6 zone: "fe80::1%en0" → ("fe80::1", "en0").
    /// The zone is the decoded form (as `URL.host` and getnameinfo give
    /// it, not "%25en0"), an interface name or number. nil when there is a
    /// "%" but the zone is empty or has other characters. The address part
    /// is not checked here.
    static func splitZone(_ ip: String) -> (address: String, zone: String?)? {
        guard let pct = ip.firstIndex(of: "%") else { return (ip, nil) }
        let zone = ip[ip.index(after: pct)...]
        guard !zone.isEmpty, zone.count <= 32,
              zone.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._-".unicodeScalars.contains($0) })
        else { return nil }
        return (String(ip[..<pct]), String(zone))
    }

    /// An IPv6 link-local address (fe80::/10), with or without a zone.
    static func isLinkLocalV6(_ ip: String) -> Bool {
        var a6 = in6_addr()
        guard let (addr, _) = splitZone(ip), inet_pton(AF_INET6, addr, &a6) == 1 else { return false }
        let b = withUnsafeBytes(of: a6) { Array($0) }
        return b[0] == 0xfe && b[1] & 0xc0 == 0x80
    }

    /// An IPv4 or IPv6 address (an IPv6 one may carry a zone), not a name.
    static func isAddress(_ s: String) -> Bool {
        guard let (addr, zone) = splitZone(s) else { return false }
        var a = in_addr(), a6 = in6_addr()
        if zone == nil, inet_pton(AF_INET, addr, &a) == 1 { return true }
        return inet_pton(AF_INET6, addr, &a6) == 1
    }

    /// Loopback, RFC 1918, CGNAT (Tailscale), link-local, IPv6 unique-local.
    /// An IPv6 address may carry a zone ("fe80::1%en0", as a link-local
    /// address from a name lookup or a connection's peer has); an IPv4 one
    /// may not.
    public static func isPrivateAddress(_ ip: String) -> Bool {
        guard let (bare, zone) = splitZone(ip) else { return false }
        var a = in_addr(), a6 = in6_addr()
        if zone != nil {
            // Only IPv6 has zones.
            guard inet_pton(AF_INET6, bare, &a6) == 1 else { return false }
            return isPrivateAddress(bare)
        }
        let ip = bare
        if inet_pton(AF_INET, ip, &a) == 1 {
            let v = UInt32(bigEndian: a.s_addr)
            let b0 = v >> 24, b1 = (v >> 16) & 0xff
            switch (b0, b1) {
            case (127, _), (10, _), (192, 168), (169, 254), (172, 16...31), (100, 64...127): return true
            default: return false
            }
        }
        if inet_pton(AF_INET6, ip, &a6) == 1 {
            let b = withUnsafeBytes(of: a6) { Array($0) }
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }          // ::1
            if b[0] & 0xfe == 0xfc { return true }                                     // fc00::/7
            if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return true }                     // fe80::/10
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {    // ::ffff:a.b.c.d
                return isPrivateAddress("\(b[12]).\(b[13]).\(b[14]).\(b[15])")
            }
            return false
        }
        return false
    }

    /// Every address `host` resolves to (off the caller's thread).
    public static func resolve(_ host: String) async -> [String] {
        let h = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        return await withCheckedContinuation { (c: CheckedContinuation<[String], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var res: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(h, nil, &hints, &res) == 0 else { c.resume(returning: []); return }
                defer { freeaddrinfo(res) }
                var out: [String] = []
                var p = res
                while let ai = p {
                    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        // A link-local IPv6 address keeps its zone ("fe80::1%en0"):
                        // without it the address can't be connected to.
                        out.append(String(cString: buf))
                    }
                    p = ai.pointee.ai_next
                }
                c.resume(returning: out)
            }
        }
    }

    static func isLoopbackName(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h.hasSuffix(".localhost")
    }

    /// Whether this device refuses a connection to its own `address` (127.0.0.1 or ::1), as it does at once when
    /// nothing listens there. Nothing is sent. Any other address, and any other outcome, is false.
    static func refusesConnection(_ address: String, port: Int) -> Bool {
        guard address == "::1" || address.hasPrefix("127."), (1...65535).contains(port) else { return false }
        var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        guard getaddrinfo(address, String(port), &hints, &res) == 0, let ai = res else { return false }
        defer { freeaddrinfo(res) }
        let fd = socket(ai.pointee.ai_family, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        if connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 { return false }
        guard errno == EINPROGRESS else { return errno == ECONNREFUSED }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&p, 1, 200) > 0 else { return false }
        var failure: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0 && failure == ECONNREFUSED
    }

    /// The host resolves, and only to private addresses.
    public static func resolvesPrivately(_ host: String) async -> Bool {
        let addrs = await resolve(host)
        return !addrs.isEmpty && addrs.allSatisfy(isPrivateAddress)
    }
}

// MARK: - Settings › Cedric's model

extension LocalAISettings.Backend {
    /// The endpoint preset's name in Settings › Cedric.
    public var title: String {
        switch self {
        case .builtIn: return "Built-in (on this Mac)"
        case .lmStudio: return "LM Studio on this Mac"
        case .ollama: return "Ollama on this Mac"
        case .custom: return "Another Mac on your network (URL)"
        case .apple: return "Apple Intelligence (on this Mac, private)"
        case .online: return "Online service (not recommended)"
        }
    }
}

extension LocalAISettings {
    /// Shown under the endpoint in Settings › Cedric, word for word.
    public static let privacyNote = "Hints and grammar checks send only the text around what you're looking at (up to 8 KB; a short document is sent whole) and the file's name. Ask Cedric sends what you ask about, which can be the whole document. All of it goes to the address above, only if it is a private address (your local network or your Tailscale network), never a public one."
    /// The same promise for engines without an address.
    public static let privacyNoteOnDevice = "Hints and grammar checks use only the text around what you're looking at (up to 8 KB; a short document is used whole) and the file's name. Ask Cedric uses what you ask about, which can be the whole document. All of it stays on this Mac."
    /// The same for an online service.
    public var privacyNoteOnline: String {
        let who = online.company(at: baseURL)
        return String(localized: "Online AI is off by default and not recommended. Only Ask Cedric uses \(who), and only when you ask. Your question, what it is about (which can be the whole document), the file's name and your last questions and answers go to \(who). Before that, Cedric looks for private info on this device and asks you about what he finds. Hints and grammar checks never use an online service. The key is kept in your Keychain.")
    }
    /// Shown when the chosen (or only available) model is ≤ 2B.
    public static let weakModelNote = "Small models give weaker hints."
    /// The interval menu, in seconds (default 90).
    public static let intervalChoices: [TimeInterval] = [30, 60, 90, 120, 300]

    /// Picks an endpoint preset. LM Studio and Ollama set their localhost
    /// URL; Custom brings back the address it had, or keeps the current URL for
    /// the user to edit when it never had one. A different server means a different model list, so the model goes back to auto.
    public mutating func selectBackend(_ b: Backend) {
        guard b != backend else { return }
        if backend == .custom { customURL = baseURL }
        backend = b
        switch b {
        case .online: onlineService = onlineService ?? .claude; baseURL = onlineAddress(online) ?? b.defaultBaseURL
        case .custom:
            // Never an online service's address: this engine is for the local network.
            if let customURL { baseURL = customURL } else if !LocalEndpointPolicy.isAllowed(baseURL) { baseURL = b.defaultBaseURL }
        default: baseURL = b.defaultBaseURL
        }
        model = nil
        if b.usesServer { automaticChecks = false }
    }

    /// The online service in use, or the one offered first.
    public var online: OnlineService { onlineService ?? .claude }

    /// Where `service` is: its own address, or the one typed for `.other` (nil: none yet).
    public func onlineAddress(_ service: OnlineService) -> URL? { service.address ?? onlineURL }

    /// Chooses an online service. False, with nothing changed, for `.other` without an address that can be used.
    @discardableResult
    public mutating func selectOnline(_ service: OnlineService, address: URL? = nil) -> Bool {
        guard let url = service.address ?? address ?? onlineURL, OnlinePolicy.isAllowed(url) else { return false }
        let before = (backend, baseURL)
        selectBackend(.online)
        onlineService = service
        if service == .other { onlineURL = url }
        baseURL = url
        automaticChecks = false
        if before != (.online, url) { model = nil }
        return true
    }

    /// Parses what the user typed in the Custom URL field: adds `http://`
    /// when there is no scheme and `/v1` when there is no path. nil when it
    /// isn't a URL or the host isn't local/LAN (`LocalEndpointPolicy`).
    public static func parseEndpoint(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "http://" + s }
        guard var c = URLComponents(string: s), c.host?.isEmpty == false else { return nil }
        // An IPv6 zone typed as "%en0": written "%25en0" in the URL (RFC 6874).
        if let h = c.host, h.hasPrefix("["), h.hasSuffix("]"),
           let (addr, zone) = LocalEndpointPolicy.splitZone(String(h.dropFirst().dropLast())), let zone {
            c.percentEncodedHost = "[\(addr)%25\(zone)]"
        }
        if c.path.isEmpty || c.path == "/" { c.path = "/v1" }
        while c.path.count > 1 && c.path.hasSuffix("/") { c.path.removeLast() }
        guard let url = c.url, LocalEndpointPolicy.isAllowed(url) else { return nil }
        return url
    }

    /// Ready to register: on, with a local/LAN endpoint.
    public var isUsable: Bool { enabled && (!backend.usesServer || isAddressAllowed) }

    /// The server's address is one this engine may send to.
    public var isAddressAllowed: Bool { backend == .online ? OnlinePolicy.isAllowed(baseURL) : LocalEndpointPolicy.isAllowed(baseURL) }

    /// The Cedric settings controls, as they stand when one of them changes.
    public struct ControlDraft: Sendable, Equatable {
        public var enabled: Bool
        public var backend: Backend
        /// The Address field. Read only when `backend` is `.custom`.
        public var addressText: String
        public var model: String?
        public var minInterval: TimeInterval
        public var automaticChecks: Bool
        /// nil: unchanged.
        public var loadModelAtLaunch: Bool?

        public init(enabled: Bool, backend: Backend, addressText: String, model: String?,
                    minInterval: TimeInterval, automaticChecks: Bool, loadModelAtLaunch: Bool? = nil) {
            self.enabled = enabled
            self.backend = backend
            self.addressText = addressText
            self.model = model
            self.minInterval = minInterval
            self.automaticChecks = automaticChecks
            self.loadModelAtLaunch = loadModelAtLaunch
        }
    }

    /// What `readControls` decided. An address that isn't on this Mac or the
    /// LAN never changes where text goes, but any change that only REDUCES
    /// sending (AI off, automatic checks off, a longer interval) still
    /// applies: "off" always works, whatever the address text says.
    public enum ControlRead: Sendable, Equatable {
        /// Address is local, or this engine has none. Apply `settings`.
        case apply(LocalAISettings)
        /// Address is not local, and the draft reduces sending. Apply this:
        /// only the reductions; backend, address and model stay as saved,
        /// and the address is still rejected.
        case reduce(LocalAISettings)
        /// Address is not local and nothing in the draft only reduces sending. Apply nothing.
        case invalidAddress
    }

    /// Validates the address before changing anything.
    public func readControls(_ draft: ControlDraft) -> ControlRead {
        if draft.backend == .custom, Self.parseEndpoint(draft.addressText) == nil {
            // Only reductions of what is sent; turning anything on, or changing the
            // target (backend, address, model), needs a valid address.
            var reduced = self
            if enabled, !draft.enabled { reduced.enabled = false }
            if automaticChecks, !draft.automaticChecks { reduced.automaticChecks = false }
            if draft.minInterval > minInterval { reduced.minInterval = draft.minInterval }
            return reduced == self ? .invalidAddress : .reduce(reduced)
        }
        let switchedToServer = draft.backend != backend && draft.backend.usesServer
        var next = self
        next.enabled = draft.enabled
        if draft.backend != next.backend { next.selectBackend(draft.backend) }
        // While another engine was chosen the field showed that engine's address: left as it was, it isn't Custom's.
        let untouched = backend != .custom && draft.addressText == shownAddress
        if draft.backend == .custom, !untouched, let url = next.typedAddress(draft.addressText), url != next.baseURL {
            next.baseURL = url
        }
        // The model still shown was picked for the engine or server before this one: back to automatic.
        let otherPlace = next.backend != backend || (next.backend == .custom && next.baseURL != baseURL)
        next.model = otherPlace && draft.model == model ? nil : draft.model
        next.minInterval = draft.minInterval
        next.automaticChecks = switchedToServer || next.backend == .online ? false : draft.automaticChecks
        if let v = draft.loadModelAtLaunch { next.loadModelAtLaunch = v }
        return .apply(next)
    }
}

// MARK: Consent per server (astra-465)

extension LocalAISettings {
    /// The servers (`LocalEndpointPolicy.destinationKey`) the user confirmed the automatic-checks notice for.
    public static let serverConsentDestinationsKey = "CedricServerAutomaticChecksConsentDestinations"
    /// The servers the one-time re-consent prompt was spent for ("Not now").
    public static let reconsentPromptShownDestinationsKey = "CedricServerAutomaticChecksPromptShownDestinations"

    /// The old consent was one global value. It carries over to the server saved right now and to
    /// no other: every other server asks. Runs once (the list's presence marks it done); every
    /// reader calls it first, so it cannot be skipped.
    public static func migrateServerConsent(in defaults: UserDefaults) {
        let saved = load(from: defaults, defaultBackend: .builtIn)
        if defaults.object(forKey: serverConsentDestinationsKey) == nil {
            var list: [String] = []
            if hasCurrentServerConsent(in: defaults), saved.backend.usesServer {
                list = [LocalEndpointPolicy.destinationKey(saved.baseURL)]
            }
            defaults.set(list, forKey: serverConsentDestinationsKey)
        }
        if defaults.object(forKey: reconsentPromptShownDestinationsKey) == nil {
            var list: [String] = []
            if defaults.integer(forKey: reconsentPromptShownVersionKey) >= currentServerConsentVersion, saved.backend.usesServer {
                list = [LocalEndpointPolicy.destinationKey(saved.baseURL)]
            }
            defaults.set(list, forKey: reconsentPromptShownDestinationsKey)
        }
    }

    /// The user confirmed the notice for this server (and the notice's current version).
    public static func hasServerConsent(for url: URL, in defaults: UserDefaults) -> Bool {
        migrateServerConsent(in: defaults)
        // Nothing automatic is ever sent to the internet, whatever was recorded.
        guard hasCurrentServerConsent(in: defaults), LocalEndpointPolicy.isAllowed(url) else { return false }
        return (defaults.stringArray(forKey: serverConsentDestinationsKey) ?? [])
            .contains(LocalEndpointPolicy.destinationKey(url))
    }

    /// Asked with the address an automatic request is about to POST to: the user confirmed that server, and it is
    /// still the saved one. Consent stays with a server after the address changes (coming back needs no new
    /// question), so on its own it let a request begun before the change go to the old server after it.
    /// `address`: used in place of the saved one (the Mac checks' CEDRIC_AI_URL).
    public static func mayPostAutomatically(to url: URL, in defaults: UserDefaults, address: URL? = nil) -> Bool {
        guard hasServerConsent(for: url, in: defaults) else { return false }
        let saved = load(from: defaults, defaultBackend: .custom)
        guard let now = address ?? (saved.backend.usesServer ? saved.baseURL : nil) else { return false }
        return LocalEndpointPolicy.destinationKey(now) == LocalEndpointPolicy.destinationKey(url)
    }

    public static func recordServerConsent(in defaults: UserDefaults, for url: URL) {
        migrateServerConsent(in: defaults)
        var list = defaults.stringArray(forKey: serverConsentDestinationsKey) ?? []
        let key = LocalEndpointPolicy.destinationKey(url)
        if !list.contains(key) { list.append(key) }
        defaults.set(list, forKey: serverConsentDestinationsKey)
        defaults.set(currentServerConsentVersion, forKey: serverConsentVersionKey)
    }

    static func recordReconsentPromptShown(in defaults: UserDefaults, for url: URL) {
        migrateServerConsent(in: defaults)
        var list = defaults.stringArray(forKey: reconsentPromptShownDestinationsKey) ?? []
        let key = LocalEndpointPolicy.destinationKey(url)
        if !list.contains(key) { list.append(key) }
        defaults.set(list, forKey: reconsentPromptShownDestinationsKey)
    }
}
