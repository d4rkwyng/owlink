import Foundation
import CedricCore

/// Why an online service gave no answer, in words for the person.
public struct OnlineAIError: Error, Equatable, Sendable, LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Requests to an online service: https only, no redirect followed, the key only in a header.
public struct OnlineClient: Sendable {
    public let service: OnlineService
    public let baseURL: URL
    let session: URLSession
    let key: @Sendable () -> String?
    /// The person said yes to this service, asked again before each request.
    let confirmed: @Sendable () -> Bool
    var firstByteLimit: TimeInterval = 120
    var idleLimit: TimeInterval = 90
    var streamCap: TimeInterval = 15 * 60

    /// The version of the Claude API this was written for.
    static let claudeVersion = "2026-10-21"

    public init(service: OnlineService, baseURL: URL, session: URLSession? = nil,
                key: @escaping @Sendable () -> String?, confirmed: @escaping @Sendable () -> Bool) {
        self.service = service
        self.baseURL = baseURL
        self.key = key
        self.confirmed = confirmed
        if let session { self.session = session } else {
            let cfg = URLSessionConfiguration.ephemeral   // no cookies, no cache on disk
            cfg.timeoutIntervalForRequest = 120
            cfg.timeoutIntervalForResource = 16 * 60
            cfg.waitsForConnectivity = false
            self.session = URLSession(configuration: cfg)
        }
    }

    /// For the saved settings. nil: they aren't for an online service, or its address can't be used.
    public init?(settings: LocalAISettings, defaults: @escaping @Sendable () -> UserDefaults, session: URLSession? = nil,
                 keys: any ServerLoginStore = OnlineAccess.keys) {
        guard settings.backend == .online, OnlinePolicy.isAllowed(settings.baseURL) else { return nil }
        let url = settings.baseURL
        self.init(service: settings.online, baseURL: url, session: session,
                  key: { OnlineAccess.key(for: url, in: keys) }, confirmed: { OnlineAccess.isConfirmed(url, in: defaults()) })
    }

    private var company: String { service.company(at: baseURL) }

    /// Nothing about it is stopped by the policy, the key or the warning.
    func check() throws {
        guard OnlinePolicy.isAllowed(baseURL) else { throw OnlineAIError(message: String(localized: "Only https addresses can be used for an online service.")) }
        guard confirmed() else { throw OnlineAIError(message: String(localized: "Sending text to \(company) isn’t allowed yet. Turn it on in Cedric AI Settings.")) }
        guard !service.needsKey || key() != nil else { throw OnlineAIError(message: String(localized: "There is no API key for \(company). Add one in Cedric AI Settings.")) }
    }

    func request(_ path: String) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path))
        if let key = key() {
            if service == .claude { r.setValue(key, forHTTPHeaderField: "x-api-key") }
            else { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        if service == .claude { r.setValue(Self.claudeVersion, forHTTPHeaderField: "anthropic-version") }
        return r
    }

    /// Never followed: the text would go to an address the person didn't choose.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    // MARK: Models

    /// The models this key can use, as the service lists them. Sends no text.
    public func models() async throws -> [LocalModelInfo] {
        try check()
        var r = request("models")
        if service == .claude, var c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false) {
            c.queryItems = [URLQueryItem(name: "limit", value: "100")]
            r.url = c.url
        }
        r.timeoutInterval = 20
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: r, delegate: NoRedirects()) } catch { throw failure(error) }
        guard let http = response as? HTTPURLResponse else { throw LocalAIError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw failure(status: http.statusCode, body: data) }
        guard case .array(let list)? = OwlJSON.parse(String(decoding: data, as: UTF8.self))?["data"] else { throw LocalAIError.badResponse }
        let ids = list.compactMap { $0["id"]?.string }
        return Self.chatModels(ids, service: service).map { LocalModelInfo(id: $0) }
    }

    /// OpenAI's list also has models for sound, pictures and search indexes.
    static func chatModels(_ ids: [String], service: OnlineService) -> [String] {
        guard service == .openAI else { return ids }
        let other = ["audio", "realtime", "image", "tts", "transcribe", "embedding", "moderation", "whisper", "dall-e", "sora", "instruct"]
        let chat = ids.filter { id in
            (id.hasPrefix("gpt-") || id.hasPrefix("chatgpt-") || id.range(of: "^o[0-9]", options: .regularExpression) != nil)
                && !other.contains(where: id.contains)
        }
        return (chat.isEmpty ? ids : chat).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
    }

    // MARK: Asking

    /// Posts `body` and hands each `data:` payload of the answer to `take` (true: that was the last one).
    func stream(_ path: String, body: [String: Any], take: @escaping @Sendable (String) -> Bool) async throws {
        // Only a question asked in Ask Cedric, on whatever way a request got here.
        guard OnlineAsk.current != nil, BuiltInLoad.intent == .userAsked, SendGate.consent == nil else { throw LocalAIError.cancelled }
        try check()
        guard SendGate.mayRetry() else { throw LocalAIError.cancelled }
        var r = request(path)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        r.timeoutInterval = firstByteLimit
        let watch = StreamWatch(firstByte: firstByteLimit, idle: idleLimit, cap: streamCap)
        do {
            try await withThrowingTaskGroup(of: Bool.self) { [r] group in
                group.addTask { try await read(r, watch: watch, take: take); return true }
                group.addTask {
                    while watch.remaining() > 0 { try await Task.sleep(nanoseconds: UInt64(min(watch.remaining(), 5) * 1_000_000_000) + 1_000_000) }
                    return false
                }
                defer { group.cancelAll() }
                guard try await group.next() == true else { throw LocalAIError.timedOut }
            }
        } catch { throw failure(error) }
    }

    private func read(_ r: URLRequest, watch: StreamWatch, take: @Sendable (String) -> Bool) async throws {
        let (bytes, response) = try await session.bytes(for: r, delegate: NoRedirects())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw LocalAIError.badResponse }
        let failed = !(200..<300).contains(http.statusCode)
        var line: [UInt8] = [], total = 0, lastTouch: UInt64 = 0
        for try await b in bytes {
            total += 1
            let tick = mach_absolute_time()
            if tick &- lastTouch > StreamWatch.touchGapTicks { lastTouch = tick; watch.touch() }
            if failed, total > 16 * 1024 { break }
            guard total <= LocalModelClient.maxResponseBytes * 4 else { throw LocalAIError.transport("response too large") }
            guard b == 0x0A, !failed else { line.append(b); continue }
            try Task.checkCancellation()
            if line.last == 0x0D { line.removeLast() }
            if let p = SSEParser.payload(String(decoding: line, as: UTF8.self)), take(p) { return }
            line.removeAll(keepingCapacity: true)
        }
        if failed { throw failure(status: http.statusCode, body: Data(line)) }
        if let p = SSEParser.payload(String(decoding: line, as: UTF8.self)) { _ = take(p) }
    }

    // MARK: Errors

    func failure(_ error: Error) -> Error {
        switch error {
        case is OnlineAIError, is LocalAIError: return error
        case is CancellationError: return LocalAIError.cancelled
        case let e as URLError where e.code == .cancelled: return LocalAIError.cancelled
        case let e as URLError where e.code == .timedOut: return LocalAIError.timedOut
        case let e as URLError: return OnlineAIError(message: String(localized: "Owlink couldn’t reach \(company): \(e.localizedDescription)"))
        default: return error
        }
    }

    func failure(status: Int, body: Data) -> OnlineAIError {
        let json = OwlJSON.parse(String(decoding: body, as: UTF8.self))
        let said = SecretMask.mask(OpenAIStreamAccumulator.safeMessage(json?["error"]?["message"]?.string ?? "")).text
        let tail = said.isEmpty ? "" : " " + String(localized: "It said: \(said)")
        switch status {
        case 300..<400: return .init(message: String(localized: "\(company) redirects to another address, so Owlink didn’t send your text on. Check the address."))
        case 401, 403: return .init(message: String(localized: "\(company) didn’t accept the API key. Check it in Cedric AI Settings.") + tail)
        case 404: return .init(message: String(localized: "\(company) doesn’t have this model or address. Choose another in Cedric AI Settings.") + tail)
        case 413: return .init(message: String(localized: "Too much text for this model: select less and ask again."))
        case 429: return .init(message: String(localized: "\(company) says you have reached a limit. Wait a little, or check your account there.") + tail)
        case 500...: return .init(message: String(localized: "\(company) can’t answer right now (\(status)). Try again in a little while.") + tail)
        default: return .init(message: String(localized: "\(company) answered with an error (\(status)).") + tail)
        }
    }
}
