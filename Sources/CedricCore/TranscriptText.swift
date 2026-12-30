import Foundation

/// Speech turned into text, put together for reading.
public enum TranscriptText {
    /// A stretch of speech: its words as recognized (with their own
    /// spacing) and when they were said, in seconds.
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var start: Double
        public var end: Double
        /// The same, word by word, when their times are known.
        public var words: [Segment]

        public init(text: String, start: Double, end: Double, words: [Segment] = []) {
            self.text = text
            self.start = start
            self.end = end
            self.words = words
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
        /// Who says it: a place in `speakers`. nil when that isn't known.
        public var speaker: Int?

        public init(start: Double?, text: String, speaker: Int? = nil) {
            self.start = start.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            self.text = text
            self.speaker = speaker
        }
    }

    public var lines: [Line]
    /// Not in a file yet, so this is the only copy.
    public var isUnsaved: Bool
    /// The names people gave the speakers, "" for one without. nil: nobody
    /// has looked who speaks; empty: it is one person.
    public var speakers: [String]?
    /// The recording changed on disk after this was made from it.
    public var isOfEarlierRecording: Bool?
    /// What the lines were made of, while the app runs.
    public var segments: [TranscriptText.Segment] = []

    private enum CodingKeys: String, CodingKey { case lines, isUnsaved, speakers, isOfEarlierRecording }

    public init(lines: [Line], isUnsaved: Bool = true, speakers: [String]? = nil) {
        self.lines = lines
        self.isUnsaved = isUnsaved
        self.speakers = speakers
    }

    public init(_ segments: [TranscriptText.Segment]) {
        self.init(lines: Self.paragraphs(segments).compactMap { Self.line($0[...], speaker: nil) })
        self.segments = segments
    }

    /// The same words, in lines of one speaker each. With one speaker the
    /// lines stay as they are.
    public func labeled(_ turns: [SpeakerTurn]) -> Transcript {
        var out = self, numbers: [Int: Int] = [:]
        out.speakers = []
        var lines: [Line] = []
        for paragraph in Self.paragraphs(segments) {
            let words = paragraph.flatMap { $0.words.isEmpty ? [$0] : $0.words }
            for run in SpeakerWords.runs(words, turns) {
                guard var line = Self.line(words[run.words], speaker: nil) else { continue }
                if let speaker = run.speaker {
                    // Numbered in the order they are first heard.
                    let number = numbers[speaker] ?? numbers.count
                    numbers[speaker] = number
                    line.speaker = number
                }
                lines.append(line)
            }
        }
        guard numbers.count > 1 else { return out }
        out.lines = lines
        out.speakers = [String](repeating: "", count: numbers.count)
        out.isUnsaved = true
        return out
    }

    private static func paragraphs(_ segments: [TranscriptText.Segment]) -> [[TranscriptText.Segment]] {
        var out: [[TranscriptText.Segment]] = []
        var end: Double?
        for s in segments where !s.text.isEmpty {
            if let e = end, s.start - e >= TranscriptText.paragraphGap { out.append([]) }
            if out.isEmpty { out.append([]) }
            out[out.count - 1].append(s)
            // A time that isn't known never breaks a paragraph.
            end = s.end.isFinite ? s.end : nil
        }
        return out
    }

    private static func line(_ parts: ArraySlice<TranscriptText.Segment>, speaker: Int?) -> Line? {
        let text = parts.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : Line(start: parts.first?.start, text: text, speaker: speaker)
    }

    /// "Speaker 1", or the name they were given.
    public func name(_ speaker: Int) -> String {
        guard let names = speakers, names.indices.contains(speaker), !names[speaker].isEmpty else { return String(localized: "Speaker \(speaker + 1)") }
        return names[speaker]
    }

    /// The name shown at a line.
    public func speaker(of line: Line) -> String? {
        guard let s = line.speaker, speakers?.indices.contains(s) == true else { return nil }
        return name(s)
    }

    /// Names a speaker in the whole transcript; nothing typed gives "Speaker 1" back.
    public mutating func rename(_ speaker: Int, to name: String) {
        guard var names = speakers, names.indices.contains(speaker) else { return }
        let clean = String(name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(80))
        let new = clean == String(localized: "Speaker \(speaker + 1)") ? "" : clean
        guard new != names[speaker] else { return }
        names[speaker] = new
        speakers = names
        isUnsaved = true
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// For a file: a blank line between paragraphs, who says each, no times.
    public var text: String {
        lines.isEmpty ? "" : lines.map { line in speaker(of: line).map { "\($0): \(line.text)" } ?? line.text }.joined(separator: "\n\n") + "\n"
    }
}
