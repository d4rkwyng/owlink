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
    public static func join(_ segments: [Segment]) -> String {
        var paragraphs: [String] = []
        var current = ""
        var end: Double?
        for s in segments where !s.text.isEmpty {
            if let e = end, s.start - e >= paragraphGap {
                paragraphs.append(current)
                current = ""
            }
            current += s.text
            // A time that isn't known never breaks a paragraph.
            end = s.end.isFinite ? s.end : nil
        }
        paragraphs.append(current)
        let text = paragraphs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return text.isEmpty ? "" : text + "\n"
    }
}
