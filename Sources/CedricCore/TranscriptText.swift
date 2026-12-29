import Foundation

/// Speech turned into text, put together for reading.
public enum TranscriptText {
    /// A stretch of speech: its words as recognized (with their own
    /// spacing) and when they were said, in seconds.
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var start: Double
        public var end: Double

        public init(text: String, start: Double, end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    /// A silence this long starts a new paragraph.
    public static let paragraphGap = 2.0

    /// The segments in order, a blank line between paragraphs and one line
    /// break at the end; "" when nothing was said.
    public static func join(_ segments: [Segment]) -> String { Transcript(segments).text }
}

/// What was said in a recording, as paragraphs with when each one starts.
public struct Transcript: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        /// Seconds from the start of the recording; nil when it isn't known.
        public var start: Double?
        public var text: String

        public init(start: Double?, text: String) {
            self.start = start.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            self.text = text
        }
    }

    public var lines: [Line]
    /// Not in a file yet, so this is the only copy.
    public var isUnsaved: Bool

    public init(lines: [Line], isUnsaved: Bool = true) {
        self.lines = lines
        self.isUnsaved = isUnsaved
    }

    public init(_ segments: [TranscriptText.Segment]) {
        var lines: [Line] = []
        var current = "", start: Double?, end: Double?
        func finish() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append(Line(start: start, text: text)) }
            current = ""
        }
        for s in segments where !s.text.isEmpty {
            if let e = end, s.start - e >= TranscriptText.paragraphGap { finish() }
            if current.isEmpty { start = s.start }
            current += s.text
            // A time that isn't known never breaks a paragraph.
            end = s.end.isFinite ? s.end : nil
        }
        finish()
        self.init(lines: lines)
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// For a file: a blank line between paragraphs, no times.
    public var text: String { lines.isEmpty ? "" : lines.map(\.text).joined(separator: "\n\n") + "\n" }
}
