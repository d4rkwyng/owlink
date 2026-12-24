import Foundation

/// A line diff (Myers' O(ND) algorithm, no dependencies) and its
/// side-by-side layout for File › Compare › Compare With….
public enum LineDiff {
    public enum Op: Equatable, Sendable {
        case equal(Int, Int)   // a line, b line
        case delete(Int)       // a line
        case insert(Int)       // b line
    }

    public enum RowKind: Equatable, Sendable { case same, removed, added, changed }

    /// One row of the side-by-side view: a line on the left, the right, or both.
    public struct Row: Equatable, Sendable {
        public var kind: RowKind
        public var left: Int?
        public var right: Int?
        public init(_ kind: RowKind, _ left: Int?, _ right: Int?) { self.kind = kind; self.left = left; self.right = right }
    }

    /// A jump can leave context rows above the block or be clamped by the viewport.
    /// Use the selected block until the visible top row changes.
    public static func adjacentBlock(in rows: [Row], top: Int, lastJump: (block: Int, top: Int)?,
                                     forward: Bool) -> Int? {
        let anchor = if let lastJump, lastJump.top == top { lastJump.block } else { top }
        func startsBlock(_ i: Int) -> Bool {
            rows[i].kind != .same && (i == 0 || rows[i - 1].kind == .same)
        }
        if forward { return rows.indices.first { $0 > anchor && startsBlock($0) } }
        return rows.indices.last { $0 < anchor && startsBlock($0) }
    }

    /// Beyond this many differences the middle part is reported as one
    /// replaced block instead (memory is O(D²)).
    public static let maxEditDistance = 4000

    /// The shortest edit script turning `a` into `b`, in order.
    public static func diff(_ a: [String], _ b: [String]) -> [Op] {
        diffWithStatus(a, b).ops
    }

    /// Compare's diff: lines match only when their Unicode scalars are the
    /// same. String equality is canonical equivalence, so an NFC line and
    /// its NFD spelling counted as the same line and Compare hid the change
    /// (astra-542).
    public static func diffTextWithStatus(_ a: [String], _ b: [String], isCancelled: () -> Bool = { false })
        -> (ops: [Op], approximate: Bool) {
        diffWithStatus(a.map(ScalarLine.init), b.map(ScalarLine.init), key: { $0 }, isCancelled: isCancelled)
    }

    /// A line compared by its exact scalars, not by canonical equivalence.
    struct ScalarLine: Hashable, Sendable {
        let scalars: [Unicode.Scalar]
        init(_ s: String) { scalars = Array(s.unicodeScalars) }
        static func == (l: ScalarLine, r: ScalarLine) -> Bool { l.scalars == r.scalars }
        func hash(into hasher: inout Hasher) {
            hasher.combine(scalars.count)
            for s in scalars { hasher.combine(s.value) }
        }
    }

    /// `diff`, and whether the 4000 edit-distance limit was hit, so the
    /// middle is one replaced block rather than the real differences
    /// (astra-387: Compare says so).
    public static func diffWithStatus(_ a: [String], _ b: [String]) -> (ops: [Op], approximate: Bool) {
        diffWithStatus(a, b, key: { $0 })
    }

    static func diffWithStatus<K: Hashable>(_ a: [K], _ b: [K]) -> (ops: [Op], approximate: Bool) {
        diffWithStatus(a, b, key: { $0 })
    }

    static func diffWithStatus<L, K: Hashable>(_ a: [L], _ b: [L], key: (L) -> K, isCancelled: () -> Bool = { false })
        -> (ops: [Op], approximate: Bool) {
        // Lines as integers: hashing once makes the inner loop cheap.
        var ids: [K: Int] = [:]
        let x = a.map { s in let k = key(s); return ids[k] ?? { let n = ids.count; ids[k] = n; return n }() }
        let y = b.map { s in let k = key(s); return ids[k] ?? { let n = ids.count; ids[k] = n; return n }() }
        var ops: [Op] = []
        // Common prefix and suffix need no search.
        var pre = 0
        while pre < x.count, pre < y.count, x[pre] == y[pre] { ops.append(.equal(pre, pre)); pre += 1 }
        var suf = 0
        while suf < x.count - pre, suf < y.count - pre, x[x.count - 1 - suf] == y[y.count - 1 - suf] { suf += 1 }
        let xa = Array(x[pre..<(x.count - suf)]), yb = Array(y[pre..<(y.count - suf)])
        let mid = middle(xa, yb, isCancelled: isCancelled)
        ops += mid.ops.map {
            switch $0 {
            case .equal(let i, let j): return .equal(i + pre, j + pre)
            case .delete(let i): return .delete(i + pre)
            case .insert(let j): return .insert(j + pre)
            }
        }
        for k in 0..<suf { ops.append(.equal(x.count - suf + k, y.count - suf + k)) }
        return (ops, mid.approximate)
    }

    /// Cancelled, it stops where it is and answers as past the limit: the
    /// caller asks again and drops the result (astra-619).
    static func middle(_ x: [Int], _ y: [Int], isCancelled: () -> Bool = { false }) -> (ops: [Op], approximate: Bool) {
        let n = x.count, m = y.count
        if n == 0 { return ((0..<m).map { .insert($0) }, false) }
        if m == 0 { return ((0..<n).map { .delete($0) }, false) }
        let maxD = min(n + m, maxEditDistance)
        let off = maxD + 1
        var v = [Int32](repeating: 0, count: 2 * maxD + 3)
        // trace[d] holds v[-d...d] after step d.
        var trace: [[Int32]] = []
        var found = -1
        outer: for d in 0...maxD {
            if d & 15 == 15, isCancelled() { break }
            for k in stride(from: -d, through: d, by: 2) {
                var px: Int
                if k == -d || (k != d && v[off + k - 1] < v[off + k + 1]) {
                    px = Int(v[off + k + 1])          // down: insertion
                } else {
                    px = Int(v[off + k - 1]) + 1      // right: deletion
                }
                var py = px - k
                while px < n, py < m, x[px] == y[py] { px += 1; py += 1 }
                v[off + k] = Int32(px)
                if px >= n && py >= m {
                    trace.append(Array(v[(off - d)...(off + d)]))
                    found = d
                    break outer
                }
            }
            trace.append(Array(v[(off - d)...(off + d)]))
        }
        guard found >= 0 else {
            // Too different: one replaced block. The distance is at most
            // n + m, so this only happens once the limit (or a cancel) cut the search short.
            return ((0..<n).map { .delete($0) } + (0..<m).map { .insert($0) }, true)
        }
        // Walk back through the trace.
        var ops: [Op] = []
        var px = n, py = m
        for d in stride(from: found, to: 0, by: -1) {
            let prev = trace[d - 1]                  // v after step d-1, indexed k + (d-1)
            func pv(_ k: Int) -> Int { Int(prev[k + d - 1]) }
            let k = px - py
            let down = k == -d || (k != d && pv(k - 1) < pv(k + 1))
            let pk = down ? k + 1 : k - 1
            let sx = pv(pk), sy = sx - pk
            let mx = down ? sx : sx + 1
            let my = mx - k
            while px > mx && py > my { px -= 1; py -= 1; ops.append(.equal(px, py)) }
            if down { ops.append(.insert(sy)) } else { ops.append(.delete(sx)) }
            px = sx; py = sy
        }
        while px > 0 && py > 0 { px -= 1; py -= 1; ops.append(.equal(px, py)) }
        return (ops.reversed(), false)
    }

    /// Side-by-side rows: a run of deletions followed by insertions pairs
    /// up as changed lines; the leftovers are removed or added lines with
    /// a blank on the other side.
    public static func rows(_ ops: [Op]) -> [Row] {
        var rows: [Row] = []
        var dels: [Int] = [], ins: [Int] = []
        func flush() {
            let paired = min(dels.count, ins.count)
            for k in 0..<paired { rows.append(Row(.changed, dels[k], ins[k])) }
            for k in paired..<dels.count { rows.append(Row(.removed, dels[k], nil)) }
            for k in paired..<ins.count { rows.append(Row(.added, nil, ins[k])) }
            dels = []; ins = []
        }
        for op in ops {
            switch op {
            case .equal(let i, let j): flush(); rows.append(Row(.same, i, j))
            case .delete(let i): dels.append(i)
            case .insert(let j): ins.append(j)
            }
        }
        flush()
        return rows
    }

    /// Splits text into lines for diffing. Empty text has no lines, and "\n"
    /// is one empty line. A trailing newline doesn't add an extra line.
    public static func lines(_ text: String) -> [String] {
        var l = text.components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l
    }

    /// Shown on the side that doesn't end with a newline, when the other
    /// side does (astra-542).
    public static var noFinalNewlineMarker: String { String(localized: "No newline at end of file") }

    /// The two sides of a Compare, split into lines, with a final-newline
    /// difference and lines that differ only in canonical equivalence shown
    /// as differences (astra-542). lines drops a trailing newline, so a text
    /// with and without one gave the same lines, and String equality folds
    /// NFC and NFD together: Conflict Compare showed no difference, and Keep
    /// then wrote the tab's ending and spelling over the file's.
    public static func compareTexts(_ leftText: String, _ rightText: String, isCancelled: () -> Bool = { false })
        -> (left: [String], right: [String], ops: [Op], approximate: Bool) {
        var a = lines(leftText), b = lines(rightText)
        let endsA = leftText.hasSuffix("\n"), endsB = rightText.hasSuffix("\n")
        // Only when exactly one side lacks it, and that side has a last
        // line to lack it after: "" against a lone newline already differ.
        let lacking = endsA ? b : a
        if endsA != endsB, !lacking.isEmpty {
            if endsA { b.append(noFinalNewlineMarker) } else { a.append(noFinalNewlineMarker) }
        }
        let d = diffTextWithStatus(a, b, isCancelled: isCancelled)
        return (a, b, d.ops, d.approximate)
    }

    /// Applies an edit script to `a`, for checking: must give `b`.
    public static func apply(_ ops: [Op], a: [String], b: [String]) -> [String] {
        ops.compactMap { op in
            switch op {
            case .equal(let i, _): return a[i]
            case .delete: return nil
            case .insert(let j): return b[j]
            }
        }
    }
}
