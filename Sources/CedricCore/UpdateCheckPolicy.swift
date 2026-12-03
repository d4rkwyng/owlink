import Foundation

/// Whether Owlink asks about automatic update checks (0.6.5, docs/updates.md).
///
/// The choice lives in Sparkle's own user default, `SUEnableAutomaticChecks`
/// (UpdateConfig.automaticChecksKey). Info.plist no longer sets it, so a
/// stored answer is the only source. Sparkle 2.10.1 has its own permission
/// prompt, but it appears on the second launch (SPUUpdater.h); Owlink asks
/// on the first, with its own alert, and stores the answer in that key
/// before Sparkle starts, which keeps Sparkle's prompt from ever appearing.
public enum UpdateCheckPolicy: Equatable, Sendable {
    /// Fresh install, no stored choice: ask, and run no check before the answer.
    case ask
    /// A stored choice (this one) stands; no prompt.
    case use(Bool)
    /// An existing user from before the question, who was already being
    /// checked daily and never chose: keep checking, without a prompt, and
    /// store that so Settings shows it.
    case keepChecking

    /// Sparkle's user defaults that show an earlier launch or check by a
    /// build that had the updater on.
    public static let priorUseKeys = ["SUHasLaunchedBefore", "SULastCheckTime"]

    public static func decide(stored: Bool?, hadUpdaterBefore: Bool) -> UpdateCheckPolicy {
        if let stored { return .use(stored) }
        return hadUpdaterBefore ? .keepChecking : .ask
    }

    public static func decide(defaults: UserDefaults) -> UpdateCheckPolicy {
        let prior = priorUseKeys.contains { defaults.object(forKey: $0) != nil }
        return decide(stored: defaults.object(forKey: UpdateConfig.automaticChecksKey) as? Bool, hadUpdaterBefore: prior)
    }
}
