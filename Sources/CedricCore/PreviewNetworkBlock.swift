import Foundation

/// The content rule list both previews install while Network is off: WebKit then refuses every remote load itself,
/// whatever the page asks for and however it is written. (Removing remote addresses from the page and its
/// Content-Security-Policy come before it.) A preview whose list doesn't load shows no page.
public enum PreviewNetworkBlock {
    /// WebKit keeps compiled lists by name: another one whenever `rules` changes.
    public static let identifier = "owlink-block-network-v3"
    /// WebKit's rule patterns have no alternation: one rule per scheme.
    public static let rules = #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},"#
        + #"{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},"#
        + #"{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}]"#
    /// What the preview says instead of the page.
    public static var failureText: String { String(localized: "Could not load the preview’s network protection.") }
}
