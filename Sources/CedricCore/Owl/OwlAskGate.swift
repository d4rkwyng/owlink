import Foundation

/// The decision before an Ask Cedric request leaves the panel (astra-229,
/// astra-228). Pure, so the send boundary can be tested: the panel sends
/// only on `.send`, with the scope it names.
public enum OwlAskGate {
    public enum Decision: Equatable, Sendable {
        /// Send, with this scope.
        case send(OwlChatScope)
        /// Ask Cedric is switched off: nothing is sent.
        case refuseAskOff
        /// The scope is Selection but nothing is selected any more: ask the
        /// user before sending the whole document. Nothing is sent until then.
        case confirmWiden
    }

    /// `scope`: what the chip says. `inline`: Explain/Rewrite Selection, which
    /// has its own selection and is never widened. `wideningConfirmed`: the
    /// user said OK to "Ask about the whole document?".
    public static func decide(askEnabled: Bool, scope: OwlChatScope, hasSelection: Bool, inline: Bool,
                              wideningConfirmed: Bool) -> Decision {
        guard askEnabled else { return .refuseAskOff }
        if scope == .selection, !hasSelection, !inline { return wideningConfirmed ? .send(.wholeDocument) : .confirmWiden }
        return .send(scope)
    }
}
