import Foundation

public struct OwlHint: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case tip, fix, explain, warning }
    public let id: String            // stable, for dedupe/snooze
    public let kind: Kind
    public let title: String         // ≤ 60 chars, shown in the bubble
    public let detail: String?       // optional longer text
    public let range: NSRange?       // text range it refers to, if any
    public let replacement: String?  // if set, bubble offers "Apply"
    public let source: String        // "rules" | "apple" | "local:<model>"

    public init(id: String, kind: Kind, title: String, detail: String? = nil, range: NSRange? = nil,
                replacement: String? = nil, source: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.range = range
        self.replacement = replacement
        self.source = source
    }

    /// What VoiceOver says when the hint appears.
    public var spoken: String {
        guard let detail, !detail.isEmpty else { return title }
        let ended = title.last.map { ".?!…".contains($0) } ?? true
        return title + (ended ? " " : ". ") + detail
    }
}

public struct OwlContext: Sendable {
    public let fileName: String?; public let language: String
    public let text: String           // only the visible range + ~40 lines margin, capped at 8 KB
    public let textStart: Int         // UTF-16 offset of `text` in the document; hint ranges are relative to `text`
    public let visibleRange: NSRange; public let selection: NSRange?
    public let documentID: UUID; public let editGeneration: Int
    /// `text` is the whole document (not a window of a longer one): a
    /// claim about the whole file (it isn't valid JSON) can only be
    /// checked then.
    public let isWholeDocument: Bool

    public init(fileName: String?, language: String, text: String, textStart: Int, visibleRange: NSRange, selection: NSRange?,
                documentID: UUID, editGeneration: Int, isWholeDocument: Bool = true) {
        self.isWholeDocument = isWholeDocument
        self.fileName = fileName
        self.language = language
        self.text = text
        self.textStart = textStart
        self.visibleRange = visibleRange
        self.selection = selection
        self.documentID = documentID
        self.editGeneration = editGeneration
    }
}

public protocol OwlHintProvider: Sendable {
    var name: String { get }
    func hints(for context: OwlContext) async -> [OwlHint]
    /// The same, but a check that failed throws, so it isn't taken for one that found nothing.
    func checkedHints(for context: OwlContext) async throws -> [OwlHint]
}

extension OwlHintProvider {
    public func checkedHints(for context: OwlContext) async throws -> [OwlHint] { await hints(for: context) }
}
