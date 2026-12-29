import Foundation

/// What Cedric says about where the text goes, chosen from the engine
/// actually in use: on this Mac (built-in, Apple Intelligence) or the AI
/// server the user set up (LM Studio, Ollama, another Mac), and whether
/// the automatic AI grammar pass also sends prose without being asked.
public struct AIPrivacyWording: Sendable, Equatable {
    public enum Engine: Sendable, Equatable {
        /// No engine ready.
        case none
        /// Runs on this Mac.
        case local
        /// A server the user set up; `host` as shown (nil if unknown).
        case server(host: String?)
        /// A service on the internet, asked only in Ask Cedric.
        case online(company: String)
    }

    public var engine: Engine
    /// Automatic checks are on: the text around the
    /// viewport (up to 8 KB, a short document whole) goes to the engine.
    public var autoChecks: Bool
    /// Automatic AI grammar is on: prose is checked on its own.
    public var autoGrammar: Bool

    public init(engine: Engine, autoChecks: Bool = false, autoGrammar: Bool) {
        self.engine = engine; self.autoChecks = autoChecks; self.autoGrammar = autoGrammar
    }

    /// "the AI server you set up (192.168.1.20)".
    private var serverName: String {
        if case .server(let host?) = engine, !host.isEmpty { return String(localized: "the AI server you set up (\(host))") }
        return String(localized: "the AI server you set up")
    }

    /// The last sentence of the owl's one-time Ask Cedric bubble.
    public var introSentence: String {
        switch engine {
        case .none, .local: return String(localized: "It stays on this Mac.")
        case .server: return String(localized: "What you ask goes to \(serverName), nowhere else.")
        case .online(let company): return String(localized: "What you ask goes to \(company), an online service.")
        }
    }

    /// What is sent automatically, in the consent notice's words.
    private var automaticScope: String {
        autoGrammar ? String(localized: "for automatic checks and automatic AI grammar")
                    : String(localized: "for automatic checks")
    }

    /// The last sentences of the Ask Cedric setting's tooltip.
    public var settingsSentence: String {
        if case .online(let company) = engine {
            return String(localized: "Text is sent to \(company), an online service, only when you ask: what you ask about, which can be the whole document. Cedric looks for private info first and asks you about what he finds.")
        }
        if autoChecks {
            switch engine {
            case .none, .online:
                break
            case .local:
                return String(localized: "The engine runs on this Mac and nothing leaves it. While automatic checks are on, the text around what you're looking at (up to 8 KB; a short document is used whole) and the file's name are also checked by it \(automaticScope), without asking.")
            case .server:
                return String(localized: "Text is sent to \(serverName) when you ask: what you ask about, which can be the whole document. While automatic checks are on, Cedric also sends the text around what you're looking at (up to 8 KB; a short document is sent whole) and the file's name to it \(automaticScope), without asking. Owlink only sends to a private address (your local network or your Tailscale network), never to a public one; a Tailscale address can be a computer outside your home.")
            }
        }
        switch (engine, autoGrammar) {
        case (.none, _), (.online, _):
            return String(localized: "Nothing is sent until an engine is set up and you ask.")
        case (.local, false):
            return String(localized: "The engine runs on this Mac: nothing leaves it, and nothing is read until you ask.")
        case (.local, true):
            return String(localized: "The engine runs on this Mac and nothing leaves it. With automatic AI grammar on, prose you write is also checked by it, without asking.")
        case (.server, false):
            return String(localized: "Text is sent to \(serverName) only when you ask: what you ask about, which can be the whole document.")
        case (.server, true):
            return String(localized: "Text is sent to \(serverName) when you ask (what you ask about, which can be the whole document), and, with automatic AI grammar on, prose you write is also sent to it, without asking. Owlink only sends to a private address (your local network or your Tailscale network), never to a public one; a Tailscale address can be a computer outside your home.")
        }
    }
}
