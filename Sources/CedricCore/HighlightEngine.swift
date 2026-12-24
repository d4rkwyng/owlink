import Foundation

/// Incremental, viewport-driven highlighting. Holds the state at the start
/// of each line for the lines scanned so far; an edit drops the cached
/// states below the edited line, and `tokens(forLines:)` only scans from the
/// last valid state to the end of the requested range. For tokenizers that
/// carry no state between lines (JSON, YAML, plain) nothing above the
/// requested lines is ever scanned, so a jump to the end of a 50 MB file
/// costs the same as the top.
///
/// Not thread-safe: the app calls it on the main thread, against the text
/// storage's current string.
public final class HighlightEngine {
    public private(set) var language: Language
    private var tokenizer: Tokenizer
    /// `states[i]` = state at the start of line i, valid for i < states.count.
    private var states: [UInt32] = [0]
    private var buffer: [UInt16] = []
    private var scratch: [Token] = []

    public init(language: Language) {
        self.language = language
        tokenizer = Languages.tokenizer(for: language)
        states = [tokenizer.initialState]
    }

    public func setLanguage(_ language: Language) {
        self.language = language
        tokenizer = Languages.tokenizer(for: language)
        states = [tokenizer.initialState]
    }

    /// Call after an edit: line `line`'s content changed.
    public func invalidate(fromLine line: Int) {
        droppedStates = []
        if line + 1 < states.count {
            droppedStates = Array(states[(line + 1)...])
            droppedFrom = line + 1
            states.removeSubrange((line + 1)...)
        }
    }

    public func invalidateAll() {
        states = [tokenizer.initialState]
        droppedStates = []
    }

    /// Call after an edit and the `invalidate(fromLine: firstLine)` for it:
    /// lines `firstLine...lastLine` (after the edit) changed and `lineDelta`
    /// lines were added (+) or removed (−). Scans the edited lines and, when
    /// the state at the start of the line after them is what it was before
    /// the edit, puts the dropped states back (shifted by `lineDelta`), so
    /// lines further down need no rescan to be coloured again. Returns
    /// whether those lines keep their start states, and so their colours.
    /// Tokenizers without state between lines always return true.
    public func restoreStatesAfterEdit(firstLine: Int, lastLine: Int, lineDelta: Int,
                                       in text: NSString, index: LineIndex) -> Bool {
        let dropped = droppedStates
        droppedStates = []
        guard tokenizer.carriesState else { return true }
        let from = dropped.isEmpty ? states.count : droppedFrom
        let oldCount = from + dropped.count
        let next = lastLine + 1
        // Nothing below the edited lines.
        guard next < index.lineCount else { return true }
        // The old line that is now line `next`.
        let oldNext = next - lineDelta
        guard oldNext >= 0, oldNext < oldCount else { return false }
        let oldState = oldNext < from ? states[oldNext] : dropped[oldNext - from]
        _ = tokens(forLines: firstLine..<(lastLine + 1), in: text, index: index)
        guard states.count == next + 1, states[next] == oldState else { return false }
        // Old lines after `oldNext` follow, at new line numbers + lineDelta.
        let tail = oldNext + 1 - from
        if tail >= 0, tail < dropped.count { states.append(contentsOf: dropped[tail...]) }
        return true
    }

    /// How many lines have a known start state (for tests and diagnostics).
    public var validStateCount: Int { states.count }

    /// Lines scanned so far (for tests and diagnostics).
    public private(set) var scannedLineCount = 0

    /// After `invalidate(fromLine:)`: the cached start states it dropped,
    /// `droppedStates[i]` for old line `droppedFrom + i`. An edit that
    /// doesn't change the state leaving the edited lines leaves them valid
    /// (shifted by the line delta); `restoreStatesAfterEdit` puts them back.
    private var droppedStates: [UInt32] = []
    private var droppedFrom = 0

    /// Tokens for each line in `lines`, with offsets absolute in `text`.
    public func tokens(forLines lines: Range<Int>, in text: NSString, index: LineIndex) -> [Token] {
        let lines = lines.clamped(to: 0..<index.lineCount)
        guard !lines.isEmpty else { return [] }
        var state: UInt32 = 0
        if tokenizer.carriesState {
            // Walk forward from the last line with a known state.
            scanStates(upTo: lines.lowerBound, in: text, index: index)
            state = states[lines.lowerBound]
        }
        var out: [Token] = []
        for line in lines {
            scratch.removeAll(keepingCapacity: true)
            scan(line: line, text: text, index: index, state: &state, into: &scratch)
            let base = index.starts[line]
            for t in scratch { out.append(Token(base + t.start, t.length, t.kind)) }
            if tokenizer.carriesState, line + 1 == states.count, line + 1 < index.lineCount { states.append(state) }
        }
        return out
    }

    /// Lines `readyLines` scans between two looks at the clock.
    static let linesPerLook = 64

    /// The lines of `lines` that can be colored now, scanning toward them
    /// for at most about `budget` seconds. In a language with state between
    /// lines, a jump far down needs every line above scanned first, which
    /// takes seconds in a very large file: the caller colors what this
    /// returns and asks again on a later turn for the rest. Every call gets
    /// further, so asking again ends.
    public func readyLines(_ lines: IndexSet, in text: NSString, index: LineIndex, budget: TimeInterval) -> IndexSet {
        guard tokenizer.carriesState else { return lines }
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        var ready = IndexSet()
        for r in lines.rangeView {
            let target = min(r.lowerBound, index.lineCount - 1)
            while states.count <= target {
                scanStates(upTo: min(target, states.count - 1 + Self.linesPerLook), in: text, index: index)
                if ProcessInfo.processInfo.systemUptime >= deadline { break }
            }
            guard states.count > target else { return ready }
            ready.insert(integersIn: r)
        }
        return ready
    }

    /// Scans forward from the last line with a known start state until line `line` has one.
    private func scanStates(upTo line: Int, in text: NSString, index: LineIndex) {
        var state = states[states.count - 1]
        while states.count <= line {
            scratch.removeAll(keepingCapacity: true)
            scan(line: states.count - 1, text: text, index: index, state: &state, into: &scratch)
            states.append(state)
        }
    }

    /// One line's tokens (offsets relative to the line start) and the
    /// state at its start and end, for code folding. Walks from the last
    /// known state like `tokens(forLines:)` and extends the cache.
    public func lineTokens(_ line: Int, in text: NSString, index: LineIndex, into out: inout [Token]) -> (start: UInt32, end: UInt32) {
        out.removeAll(keepingCapacity: true)
        guard line >= 0, line < index.lineCount else { return (0, 0) }
        var state: UInt32 = 0
        if tokenizer.carriesState {
            scanStates(upTo: line, in: text, index: index)
            state = states[line]
        }
        let start = state
        scan(line: line, text: text, index: index, state: &state, into: &out)
        if tokenizer.carriesState, line + 1 == states.count, line + 1 < index.lineCount { states.append(state) }
        return (start, state)
    }

    private func scan(line: Int, text: NSString, index: LineIndex, state: inout UInt32, into tokens: inout [Token]) {
        let r = index.contentRange(ofLine: line)
        // Very long lines (minified JSON, logs): colour the first 20k
        // characters; scanning megabytes on every viewport pass isn't worth it.
        scannedLineCount += 1
        let len = min(r.length, 20_000)
        if buffer.count < len { buffer = [UInt16](repeating: 0, count: max(len, 1024)) }
        buffer.withUnsafeMutableBufferPointer { p in
            if len > 0 { text.getCharacters(p.baseAddress!, range: NSRange(location: r.location, length: len)) }
            tokenizer.tokenize(UnsafeBufferPointer(rebasing: p[0..<len]), state: &state, into: &tokens)
        }
    }
}
