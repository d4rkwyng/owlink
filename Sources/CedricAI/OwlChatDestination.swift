import Foundation
import CedricCore

/// Where an Ask Cedric conversation's text goes: an on-device engine, or one server (its normalized scheme, host and
/// port). The earlier Q&A of a chat is sent as history only to the destination it was asked at, so on-device Q&A
/// (which can quote the document) never reaches a server after a switch, and one server's never reaches another.
public enum OwlChatDestination {
    /// The destination of a request that names none (a caller that predates tagging): no tagged entry is admitted.
    public static let unspecified = "device:unspecified"

    /// The tag of a question or answer added before the engine that answers is known. It is on-device and names no
    /// engine, so it matches no destination: never sent to a server, and replaced (`retagTrailing`) once the
    /// engine is made. One that stays (no engine, a failed make, Stop) is never sent anywhere.
    public static let pending = "device:pending"

    public static func device(_ engine: String) -> String { "device:\(engine)" }

    /// "server:" and the server's `LocalEndpointPolicy.destinationKey` (scheme, host, port).
    public static func server(_ url: URL) -> String { "server:" + LocalEndpointPolicy.destinationKey(url) }

    /// The destination the saved AI settings send to.
    public static func of(_ settings: LocalAISettings) -> String {
        switch settings.backend {
        case .builtIn: return device("builtIn")
        case .apple: return device("apple")
        case .lmStudio, .ollama, .custom, .online: return server(settings.baseURL)
        }
    }

    public static func isServer(_ tag: String) -> Bool { tag.hasPrefix("server:") }

    /// The host of a server tag, for the note ("Earlier conversation not sent to 192.168.1.5").
    public static func host(of tag: String) -> String? {
        guard isServer(tag), let url = URL(string: String(tag.dropFirst("server:".count))) else { return nil }
        return url.host
    }

    /// Whether an entry tagged `entry` may go in a request to `current`. Equal destinations only. An entry with no tag
    /// is admitted to an on-device destination (its text stays on this Mac) and never to a server.
    public static func admits(_ entry: String?, to current: String) -> Bool {
        guard let entry else { return !isServer(current) }
        return entry == current
    }

    /// The note the transcript shows when a question goes to a different destination than the one before it; nil when
    /// nothing needs saying. The earlier conversation stays visible; the note says where it is not sent.
    public static func dividerNote(previous: String?, current: String) -> String? {
        guard isServer(current), previous != current, previous != pending else { return nil }
        if let previous, isServer(previous) {
            return String(localized: "Earlier conversation not sent to \(host(of: current) ?? "this server")")
        }
        return String(localized: "Earlier conversation stays on this Mac")
    }

    /// The history with its pending question and answer (the trailing user and Cedric entries) tagged `destination`.
    /// The engine that answers ("Auto" picks a server) is known only after the question was added, and its
    /// destination is the one that counts.
    public static func retagTrailing(_ history: [OwlChatEntry], to destination: String) -> [OwlChatEntry] {
        var h = history
        for i in trailingTurn(h) { h[i].destination = destination }
        return h
    }

    /// The history with the same trailing question and answer marked as being about `subject`.
    public static func markTrailing(_ history: [OwlChatEntry], about subject: OwlChatSubject) -> [OwlChatEntry] {
        var h = history
        for i in trailingTurn(h) { h[i].subject = subject }
        return h
    }

    /// Where the trailing answer and its question are in `h`; empty when `h` doesn't end with an answer.
    private static func trailingTurn(_ h: [OwlChatEntry]) -> [Int] {
        guard let last = h.indices.last, h[last].role == .owl else { return [] }
        // The question is the nearest one before the answer, past a scan line or a note (the script check adds both).
        var i = last - 1
        while i >= 0, h[i].role != .user, h[i].role != .owl { i -= 1 }
        return i >= 0 && h[i].role == .user ? [i, last] : [last]
    }

    /// The tag an entry gets when it is added, with `current` the destination the saved settings name now (nil: no
    /// engine set up). Only a question or an answer is ever sent; a note, scan or tool line carries none.
    public static func appendTag(role: OwlChatEntry.Role, current: String?) -> String? {
        // `current` is where the settings point now; the engine made for the question may differ (the settings can
        // change meanwhile, "Auto" picks a server), so a question or answer is `pending` until `retagTrailing`.
        _ = current
        return role == .user || role == .owl ? pending : nil
    }

    /// `history` with `entry` added: tagged by `appendTag`, and a question that follows one asked at another
    /// destination preceded by the note (`dividerNote`).
    public static func appending(_ entry: OwlChatEntry, to history: [OwlChatEntry], current: String?) -> [OwlChatEntry] {
        var e = entry
        var h = history
        if e.destination == nil { e.destination = appendTag(role: e.role, current: current) }
        if e.role == .user, let current,
           let previous = h.last(where: { $0.role == .user || $0.role == .owl }),
           let note = dividerNote(previous: previous.destination, current: current) {
            h.append(OwlChatEntry(role: .note, text: note))
        }
        h.append(e)
        return h
    }
}
