import Foundation
import CedricCore

/// An AI service on the internet, used with the person's own key. Only a
/// question asked in Ask Cedric goes to one: no hint, grammar check or
/// anything else that runs by itself does (`OnlineAsk`).
public enum OnlineService: String, Codable, Sendable, CaseIterable {
    case claude, openAI
    /// A server with an OpenAI-compatible API at an https address (llama.cpp's among them).
    case other

    public var title: String {
        switch self {
        case .claude: return "Claude (Anthropic)"
        case .openAI: return "OpenAI"
        case .other: return String(localized: "Another service (URL)")
        }
    }

    /// Who gets the text, in a sentence.
    public func company(at url: URL) -> String {
        switch self {
        case .claude: return "Anthropic"
        case .openAI: return "OpenAI"
        case .other: return url.host ?? String(localized: "this service")
        }
    }

    /// nil: the person types it.
    public var address: URL? {
        switch self {
        case .claude: return URL(string: "https://api.anthropic.com/v1")
        case .openAI: return URL(string: "https://api.openai.com/v1")
        case .other: return nil
        }
    }

    /// A server of one's own may have no key.
    public var needsKey: Bool { self != .other }
}

/// What Owlink will talk to on the internet: https only.
public enum OnlinePolicy {
    public static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
    }

    /// The address typed for `OnlineService.other`: https is added when no scheme is there, /v1 when no path is.
    public static func parse(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var c = URLComponents(string: s) else { return nil }
        while c.path.hasSuffix("/") { c.path.removeLast() }
        if c.path.isEmpty { c.path = "/v1" }
        guard let url = c.url, isAllowed(url) else { return nil }
        return url
    }
}

/// The keys, in the Keychain on this device, and which services the person said yes to.
public enum OnlineAccess {
    public static let keys: any ServerLoginStore =
        ServerLogins.usesKeychain ? KeychainServerLogins(service: "Owlink online AI key") : MemoryServerLogins()

    public static func key(for url: URL, in store: any ServerLoginStore = keys) -> String? {
        store.login(for: LocalEndpointPolicy.destinationKey(url))?.password
    }

    /// Whether it is stored. An empty key removes the one there.
    @discardableResult
    public static func setKey(_ raw: String, for url: URL, in store: any ServerLoginStore = keys) -> Bool {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines), server = LocalEndpointPolicy.destinationKey(url)
        guard !key.isEmpty else { store.delete(for: server); return true }
        return store.save(ServerLogin(user: nil, password: key), for: server)
    }

    /// Where the person's yes is kept: the AI settings' own defaults (the app's checks have theirs).
    public static let defaults: @Sendable () -> UserDefaults = {
        DevEnvironment.values["CEDRIC_AI_DEFAULTS"].flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    // MARK: The warning

    static let confirmedKey = "CedricOnlineServicesConfirmed"
    /// Bump when the warning's meaning changes: every service then asks again.
    static let noticeVersion = 1
    private static func entry(_ url: URL) -> String { "\(noticeVersion) \(LocalEndpointPolicy.destinationKey(url))" }

    public static func isConfirmed(_ url: URL, in defaults: UserDefaults) -> Bool {
        (defaults.stringArray(forKey: confirmedKey) ?? []).contains(entry(url))
    }

    public static func confirm(_ url: URL, in defaults: UserDefaults) {
        guard !isConfirmed(url, in: defaults) else { return }
        defaults.set((defaults.stringArray(forKey: confirmedKey) ?? []) + [entry(url)], forKey: confirmedKey)
    }

    public static func forget(_ url: URL, in defaults: UserDefaults) {
        defaults.set((defaults.stringArray(forKey: confirmedKey) ?? []).filter { $0 != entry(url) }, forKey: confirmedKey)
    }

    /// The setup form's answer, given under the warning: keeps the key, records the yes and turns the service on.
    /// Otherwise says what is missing, with nothing changed. An empty `key` keeps the one there.
    public static func setUp(_ service: OnlineService, address: String, key: String, in settings: inout LocalAISettings,
                             defaults: UserDefaults, keys: any ServerLoginStore = keys) -> String? {
        guard let url = service.address ?? OnlinePolicy.parse(address) else {
            return String(localized: "Type an address that starts with https://.")
        }
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else {
            return String(localized: "That isn’t an API key: it has a space or a character no key has.")
        }
        guard !typed.isEmpty || !service.needsKey || self.key(for: url, in: keys) != nil else {
            return String(localized: "Paste your API key.")
        }
        if !typed.isEmpty, !setKey(typed, for: url, in: keys) {
            return String(localized: "The key couldn’t be kept in your Keychain, so nothing was changed.")
        }
        guard settings.selectOnline(service, address: url) else { return String(localized: "Type an address that starts with https://.") }
        confirm(url, in: defaults)
        settings.enabled = true
        return nil
    }

    /// Removes the key and the yes, and turns AI off: nothing can be sent there until it is set up again.
    public static func remove(from settings: inout LocalAISettings, defaults: UserDefaults, keys: any ServerLoginStore = keys) {
        setKey("", for: settings.baseURL, in: keys)
        forget(settings.baseURL, in: defaults)
        settings.enabled = false
    }

    /// The service in `settings` may be used: allowed, and its key is there.
    public static func isReady(_ settings: LocalAISettings, defaults: UserDefaults, keys: any ServerLoginStore = keys) -> Bool {
        settings.backend == .online && isConfirmed(settings.baseURL, in: defaults)
            && (!settings.online.needsKey || key(for: settings.baseURL, in: keys) != nil)
    }

    public static func warningTitle(_ service: OnlineService, at url: URL) -> String {
        String(localized: "Send text to \(service.company(at: url))?")
    }

    public static func warningMessage(_ service: OnlineService, at url: URL) -> String {
        let who = service.company(at: url)
        return String(localized: "Online AI is off by default and not recommended, because your text leaves this device. When you ask Cedric something, your question, the text it is about (which can be the whole document), the file’s name and your last questions and answers go to \(who), an online service. What happens to them there is up to \(who) and your account with them, and they may charge you.\n\nBefore anything is sent, Cedric looks for private info on this device and asks you about what he finds. He can miss things. Nothing is sent unless you ask.")
    }
}
