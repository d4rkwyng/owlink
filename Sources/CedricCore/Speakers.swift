import Foundation

/// One person talking: from when to when, in seconds. Turns can overlap.
public struct SpeakerTurn: Equatable, Sendable {
    public var speaker: Int
    public var start: Double
    public var end: Double

    public init(speaker: Int, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

/// Puts the voices heard in many short windows of a recording together:
/// which of them are the same person, and when each one talks.
///
/// The steps and numbers are those of pyannote's community-1 pipeline:
/// centroid linkage, then variational Bayes over PLDA features (VBx, Landini
/// et al. 2022), then the voices of one window go to different people.
public enum SpeakerGrouping {
    /// A voice in one window.
    public struct Voice: Sendable {
        public var window: Int
        /// The part of the window in which it talks, in equal steps.
        public var active: [Bool]
        /// Talks alone for long enough to be told from others.
        public var isClear: Bool
        /// Its sound print, of length 1.
        public var print: [Float]
        /// The same as PLDA features.
        public var features: [Float]

        public init(window: Int, active: [Bool], isClear: Bool, print: [Float], features: [Float]) {
            self.window = window
            self.active = active
            self.isClear = isClear
            self.print = print
            self.features = features
        }
    }

    static let cut: Float = 0.6, fa: Float = 0.07, fb: Float = 0.8
    /// More than this are not compared with each other (time and memory grow
    /// with the square); the others join the nearest person.
    static let compared = 3000

    /// Who each voice is. `spread`: the PLDA model's between-speaker variances.
    public static func people(_ voices: [Voice], spread: [Float]) -> [Int] {
        guard !voices.isEmpty else { return [] }
        var clear = voices.indices.filter { voices[$0].isClear }
        if clear.count < 2 { clear = Array(voices.indices) }
        if clear.count > compared {
            let step = Double(clear.count) / Double(compared)
            clear = (0..<compared).map { clear[Int(Double($0) * step)] }
        }
        let groups = link(clear.map { voices[$0].print }, cut: cut)
        let shares = refine(clear.map { voices[$0].features }, groups: groups, spread: spread)
        // The middle of each person's voice.
        let size = voices[0].print.count
        var middles: [[Float]] = []
        for s in 0..<groups.count {
            var sum = [Float](repeating: 0, count: size), weight: Float = 0
            for (i, v) in clear.enumerated() where shares[i][s] > 0 {
                weight += shares[i][s]
                for d in 0..<size { sum[d] += shares[i][s] * voices[v].print[d] }
            }
            if weight / Float(clear.count) > 1e-7 { middles.append(unit(sum)) }
        }
        var who = [Int](repeating: 0, count: voices.count)
        for (_, together) in Dictionary(grouping: voices.indices, by: { voices[$0].window }) {
            for (v, person) in zip(together, apart(together.map { v in middles.map { dot($0, voices[v].print) } })) { who[v] = person }
        }
        return who
    }

    /// When each person talks. `step`: seconds from one window's start to the
    /// next; `length`: seconds in a window.
    public static func turns(_ voices: [Voice], people: [Int], step: Double, length: Double, duration: Double) -> [SpeakerTurn] {
        let rate = 100.0, frames = max(0, Int(duration * rate)), wide = Int(length * rate)
        guard let last = people.max(), frames > 0, wide > 0 else { return [] }
        let count = last + 1
        var votes = [Float](repeating: 0, count: frames * count)
        var windows = [Float](repeating: 0, count: frames)
        for w in 0...(voices.map(\.window).max() ?? 0) {
            let from = Int(Double(w) * step * rate)
            for f in from..<max(from, min(frames, from + wide)) { windows[f] += 1 }
        }
        for (v, person) in zip(voices, people) where !v.active.isEmpty {
            let from = Int(Double(v.window) * step * rate)
            for f in from..<max(from, min(frames, from + wide)) where v.active[(f - from) * v.active.count / wide] { votes[f * count + person] += 1 }
        }
        var out: [SpeakerTurn] = []
        var open = [Int?](repeating: nil, count: count)
        for f in 0...frames {
            var on = Set<Int>()
            if f < frames {
                let all = (0..<count).map { votes[f * count + $0] }
                // As many people as the windows heard at once, on average.
                let several = Int((all.reduce(0, +) / max(1, windows[f])).rounded())
                on = Set(all.indices.filter { all[$0] > 0 }.sorted { (all[$1], $0) < (all[$0], $1) }.prefix(several))
            }
            for p in 0..<count {
                if on.contains(p) {
                    if open[p] == nil { open[p] = f }
                } else if let start = open[p] {
                    out.append(SpeakerTurn(speaker: p, start: Double(start) / rate, end: Double(f) / rate))
                    open[p] = nil
                }
            }
        }
        return out.sorted { ($0.start, $0.speaker) < ($1.start, $1.speaker) }
    }

    // MARK: Steps

    /// Centroid linkage: the two nearest groups become one until none are
    /// nearer than `cut`. The indices in each group.
    static func link(_ points: [[Float]], cut: Float) -> [[Int]] {
        let n = points.count
        var groups = points.indices.map { [$0] }
        guard n > 1 else { return groups }
        // Squared distances, kept up to date as groups join (Lance and Williams).
        var gap = [Float](repeating: .infinity, count: n * n)
        for i in 0..<n {
            for j in (i + 1)..<max(i + 1, n) {
                let d = max(0, 2 - 2 * dot(points[i], points[j]))
                gap[i * n + j] = d
                gap[j * n + i] = d
            }
        }
        var alive = [Bool](repeating: true, count: n), nearest = [Int](repeating: 0, count: n)
        func find(_ i: Int) {
            var best = i, d = Float.infinity
            for j in 0..<n where alive[j] && j != i && gap[i * n + j] < d { best = j; d = gap[i * n + j] }
            nearest[i] = best
        }
        for i in 0..<n { find(i) }
        while true {
            var at = -1, d = Float.infinity
            for i in 0..<n where alive[i] && nearest[i] != i && gap[i * n + nearest[i]] < d { at = i; d = gap[i * n + nearest[i]] }
            guard at >= 0, d <= cut * cut else { break }
            let i = min(at, nearest[at]), j = max(at, nearest[at])
            let a = Float(groups[i].count), b = Float(groups[j].count)
            alive[j] = false
            groups[i] += groups[j]
            groups[j] = []
            for k in 0..<n where alive[k] && k != i {
                let new = max(0, (a * gap[i * n + k] + b * gap[j * n + k]) / (a + b) - a * b * d / ((a + b) * (a + b)))
                gap[i * n + k] = new
                gap[k * n + i] = new
            }
            for k in 0..<n where alive[k] && k != i {
                if nearest[k] == i || nearest[k] == j { find(k) } else if gap[k * n + i] < gap[k * n + nearest[k]] { nearest[k] = i }
            }
            find(i)
        }
        return groups.filter { !$0.isEmpty }
    }

    /// VBx without the speaker-change model: how much each voice belongs to
    /// each group, once groups that say nothing new have faded.
    static func refine(_ features: [[Float]], groups: [[Int]], spread: [Float]) -> [[Float]] {
        let people = groups.count, size = spread.count, ratio = fa / fb
        let sure = exp(Float(7)), rest = 1 / (sure + Float(people - 1))
        var shares = features.map { _ in [Float](repeating: rest, count: people) }
        for (g, members) in groups.enumerated() { for i in members { shares[i][g] = sure * rest } }
        guard people > 1 else { return shares }
        var weight = [Float](repeating: 1 / Float(people), count: people)
        for _ in 0..<20 {
            var means = [[Float]](), costs = [Float]()
            for s in 0..<people {
                var n: Float = 0
                var mean = [Float](repeating: 0, count: size)
                for i in features.indices where shares[i][s] > 1e-9 {
                    n += shares[i][s]
                    for d in 0..<size { mean[d] += shares[i][s] * features[i][d] }
                }
                var cost: Float = 0
                for d in 0..<size {
                    let v = 1 / (1 + ratio * n * spread[d])
                    mean[d] *= ratio * v
                    cost += (v + mean[d] * mean[d]) * spread[d]
                }
                means.append(mean)
                costs.append(cost)
            }
            for i in features.indices {
                let l = (0..<people).map { fa * (dot(features[i], means[$0]) - 0.5 * costs[$0]) + log(weight[$0] + 1e-8) }
                let top = l.max() ?? 0, e = l.map { exp($0 - top) }, sum = e.reduce(0, +)
                shares[i] = e.map { $0 / sum }
            }
            weight = (0..<people).map { s in shares.reduce(Float(0)) { $0 + $1[s] } / Float(shares.count) }
        }
        return shares
    }

    /// The people for voices heard together: each a different one, as alike as can be.
    static func apart(_ likeness: [[Float]]) -> [Int] {
        var best: (sum: Float, people: [Int]) = (-.infinity, likeness.map { _ in 0 })
        func go(_ sum: Float, _ people: [Int]) {
            if people.count == likeness.count {
                if sum > best.sum { best = (sum, people) }
                return
            }
            let row = likeness[people.count]
            // Three at most in a window; where people are fewer, some share.
            for p in row.indices where row.count < likeness.count || !people.contains(p) { go(sum + row[p], people + [p]) }
        }
        go(0, [])
        return best.people
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                var sum: Float = 0
                for i in 0..<min(a.count, b.count) { sum += a[i] * b[i] }
                return sum
            }
        }
    }

    public static func unit(_ v: [Float]) -> [Float] {
        let n = dot(v, v).squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }
}

/// Which words are whose.
enum SpeakerWords {
    /// Less talk than this between others' isn't put down to anyone: the
    /// voices are too often mixed up.
    static let shortest = 1.0

    struct Run: Equatable {
        var speaker: Int?
        var words: Range<Int>
    }

    /// One paragraph's words in runs of one speaker each.
    static func runs(_ words: [TranscriptText.Segment], _ turns: [SpeakerTurn]) -> [Run] {
        guard !words.isEmpty else { return [] }
        var who = words.map { word -> Int? in
            var time: [Int: Double] = [:]
            for t in turns where t.start < word.end && t.end > word.start { time[t.speaker, default: 0] += min(t.end, word.end) - max(t.start, word.start) }
            return time.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }
        // Between turns: with the words before, or at the start those after.
        for i in who.indices.dropFirst() where who[i] == nil { who[i] = who[i - 1] }
        for i in who.indices.dropLast().reversed() where who[i] == nil { who[i] = who[i + 1] }

        func grouped() -> [Run] {
            var out: [Run] = []
            for i in who.indices {
                if let last = out.last, last.speaker == who[i] { out[out.count - 1].words = last.words.lowerBound..<(i + 1) } else { out.append(Run(speaker: who[i], words: i..<(i + 1))) }
            }
            return out
        }
        // A change of speaker is heard a word or two early or late: move it to the end of the sentence.
        func endsSentence(_ i: Int) -> Bool {
            words[i].text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'”’»)"))).last.map { ".?!…。？！".contains($0) } ?? false
        }
        for run in grouped().dropFirst() {
            let at = run.words.lowerBound
            guard !endsSentence(at - 1) else { continue }
            for move in [1, -1, 2, -2] where (1..<words.count).contains(at + move) && endsSentence(at + move - 1) {
                let speaker = move > 0 ? who[at - 1] : who[at]
                for i in min(at, at + move)..<max(at, at + move) { who[i] = speaker }
                break
            }
        }
        func length(_ r: Run) -> Double { words[r.words.upperBound - 1].end - words[r.words.lowerBound].start }
        var runs = grouped()
        guard runs.count > 1 else { return runs }
        for (i, run) in runs.enumerated() where length(run) < shortest {
            let before = i > 0 ? runs[i - 1].speaker : nil, after = i + 1 < runs.count ? runs[i + 1].speaker : nil
            // In the middle of a sentence by one speaker it is a mistake; else it is someone, but who is a guess.
            let inside = i > 0 && before == after && !endsSentence(run.words.lowerBound - 1)
            for w in run.words { who[w] = inside ? before : nil }
        }
        runs = grouped()
        return runs
    }
}
