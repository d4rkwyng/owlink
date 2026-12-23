/// Where ⌘Z and ⇧⌘Z go while Ask Cedric's panel has the keyboard. After
/// Apply the transcript says "Applied. ⌘Z undoes it.", and the keyboard is
/// still in the panel's question field, so the panel hands ⌘Z to the
/// document when Cedric's edit is what the document would undo. Words typed
/// in the question field keep their own undo.
public enum OwlPanelUndo {
    public enum Target: Equatable, Sendable { case panel, document }

    /// - Parameters:
    ///   - documentAction: the name of the document's next undo (or redo)
    ///     step, nil when it has none.
    ///   - editAction: the name Apply gives its step.
    ///   - panelCan: the panel's own undo manager has something to undo (redo).
    ///   - latest: what changed last: the document, by Apply or by ⌘Z from
    ///     the panel, or the question field.
    ///   - composing: an input method is composing text in the panel.
    public static func target(documentAction: String?, editAction: String, panelCan: Bool,
                              latest: Target, composing: Bool) -> Target {
        guard !composing, documentAction == editAction else { return .panel }
        return panelCan && latest == .panel ? .panel : .document
    }
}
