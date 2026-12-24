import Foundation

/// Settings › Server on Your Network: the address field's text. It is
/// applied on Return, on Test Connection and, since Done used to lose it
/// (Z4), when Done closes Settings.
public enum ServerAddressDraft {
    public enum Outcome: Equatable {
        /// The address was valid and is now in the settings.
        case applied(URL)
        /// Nothing to apply (a field that isn't shown, empty, or already the saved address).
        case unchanged
        /// The text isn't an address Owlink can use; the message is for the person.
        case rejected(String)
    }

    /// Parses `typed` and, if it is a local address, makes it the server.
    public static func commit(_ typed: String, into settings: inout LocalAISettings) -> Outcome {
        guard let url = LocalAISettings.parseEndpoint(typed) else {
            return .rejected(String(localized: "That isn’t an address Owlink can use."))
        }
        guard LocalEndpointPolicy.isAllowed(url) else {
            return .rejected(String(localized: "Only addresses on your local network are allowed."))
        }
        // A model chosen on another server isn't this one's.
        if url != settings.baseURL { settings.model = nil }
        settings.baseURL = url
        settings.selectBackend(.custom)
        settings.baseURL = url
        return .applied(url)
    }

    /// Done: the text still in the field counts, if the server field is
    /// shown and the text is not already the saved address.
    public static func commitOnDone(_ typed: String, into settings: inout LocalAISettings) -> Outcome {
        guard settings.backend.usesServer else { return .unchanged }
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != settings.baseURL.absoluteString else { return .unchanged }
        return commit(text, into: &settings)
    }
}
