import Foundation

/// Keeps a mixed file's line breaks (`LineBreaks`) right through the edits the system makes in a text view itself:
/// typing, Backspace, an input method's composition, and its own Undo and Redo. Those are known only from what the
/// text storage says changed. A break such an edit takes out is remembered, and the Undo or Redo that puts its "\n"
/// back gives it the ending it had.
///
/// Undo and Redo each have their own list, newest last, because they take edits back in that order. Every edit that
/// takes out a break is listed, the most common kind too: two breaks deleted at one place are told apart by that.
public struct SystemLineBreaks: Sendable {
    /// One edit that took out breaks: its range in the text before it, each "\n" in it, and the odd breaks among
    /// them (`LineBreaks.replace`), by offsets in that range.
    private struct Taken: Sendable {
        var range: NSRange
        var newlines: [Int]
        var breaks: [Int]
    }

    /// What makes the edit.
    public enum Origin: Sendable { case edit, undo, redo }

    private var forUndo: [Taken] = []
    private var forRedo: [Taken] = []

    public init() {}

    /// The undo history is gone: so is what it would put back.
    public mutating func removeAll() {
        forUndo = []
        forRedo = []
    }

    /// An edit that isn't the system's was made: nothing is left to redo.
    public mutating func commandApplied() { forRedo = [] }

    /// `old` (in the text before) became `newLength` units of `text`, as the storage reported it.
    /// `oldNewlines`: each "\n" that was in `old`, by its offset in it. `asked`: the edit as the system announced it,
    /// if it did: a storage can report more than what changed.
    public mutating func note(_ old: NSRange, newLength: Int, oldNewlines: [Int], asked: (range: NSRange, newLength: Int)?,
                              in text: NSString, origin: Origin, breaks: inout LineBreaks) {
        var old = old, newLength = newLength, oldNewlines = oldNewlines
        func cut(from start: Int, to end: Int) {
            // `end`: units left alone at the end of the range.
            let length = old.length - start - end
            oldNewlines = oldNewlines.filter { $0 >= start && $0 < start + length }.map { $0 - start }
            old = NSRange(location: old.location + start, length: length)
            newLength -= start + end
        }
        if let asked, asked.range.location >= old.location, NSMaxRange(asked.range) <= NSMaxRange(old),
           asked.newLength - asked.range.length == newLength - old.length {
            cut(from: asked.range.location - old.location, to: NSMaxRange(old) - NSMaxRange(asked.range))
        } else if !putsBackNewest(old, newLength: newLength, origin: origin) {
            // The breaks at the same place from either end were not touched.
            let now = Self.newlines(in: NSRange(location: old.location, length: newLength), of: text)
            var first = 0
            while first < min(oldNewlines.count, now.count), oldNewlines[first] == now[first] { first += 1 }
            var last = 0
            while last < min(oldNewlines.count, now.count) - first,
                  old.length - oldNewlines[oldNewlines.count - 1 - last] == newLength - now[now.count - 1 - last] { last += 1 }
            cut(from: first > 0 ? oldNewlines[first - 1] + 1 : 0,
                to: last > 0 ? old.length - oldNewlines[oldNewlines.count - last] : 0)
        }

        let inserted = NSRange(location: old.location, length: newLength)
        let returning = origin == .edit ? [] : takeBack(into: inserted, of: text, from: origin)
        // As many breaks as before and none coming back (the system's Replace All): each is still the one it was.
        var kept: [LineEnding]?
        if returning.isEmpty, asked == nil, !oldNewlines.isEmpty,
           Self.newlines(in: inserted, of: text).count == oldNewlines.count {
            kept = oldNewlines.map { breaks.ending(at: old.location + $0) }
        }
        let removed = breaks.replace(old, newLength: newLength)
        if let kept { breaks.place(kept, newlinesIn: inserted, of: text) }
        for t in returning {
            _ = breaks.restore(t.breaks, at: t.range.location, within: t.range, in: text)
        }
        if origin == .edit { forRedo = [] }
        guard kept == nil, !oldNewlines.isEmpty else { return }
        let taken = Taken(range: old, newlines: oldNewlines, breaks: removed)
        if origin == .undo { forRedo.append(taken) } else { forUndo.append(taken) }
    }

    /// An Undo or Redo that puts back the newest listed edit's text at one end of what changed: the report is then of
    /// just that, and a break at the same place before and after can still be another one (Return typed over a break).
    private func putsBackNewest(_ old: NSRange, newLength: Int, origin: Origin) -> Bool {
        guard origin != .edit, let t = (origin == .undo ? forUndo : forRedo).last else { return false }
        let end = old.location + newLength
        return t.range.location >= old.location && NSMaxRange(t.range) <= end
            && (t.range.location == old.location || NSMaxRange(t.range) == end)
    }

    /// The edits whose text is in `inserted` again, newest first, each "\n" of it given to one of them.
    private mutating func takeBack(into inserted: NSRange, of text: NSString, from origin: Origin) -> [Taken] {
        let now = Self.newlines(in: inserted, of: text).map { inserted.location + $0 }
        guard !now.isEmpty else { return [] }
        var list = origin == .undo ? forUndo : forRedo
        var given = Set<Int>()
        var out: [Taken] = []
        var i = list.count - 1
        while i >= 0, given.count < now.count {
            let t = list[i]
            if t.range.location >= inserted.location, NSMaxRange(t.range) <= NSMaxRange(inserted) {
                let its = t.newlines.map { t.range.location + $0 }
                if its == now.filter({ NSLocationInRange($0, t.range) }), given.isDisjoint(with: its) {
                    given.formUnion(its)
                    out.append(t)
                    list.remove(at: i)
                }
            }
            i -= 1
        }
        if origin == .undo { forUndo = list } else { forRedo = list }
        return out
    }

    private static func newlines(in range: NSRange, of text: NSString) -> [Int] {
        var out: [Int] = []
        var at = range.location
        let end = NSMaxRange(range)
        while at < end {
            let found = text.range(of: "\n", options: .literal, range: NSRange(location: at, length: end - at))
            guard found.location != NSNotFound else { break }
            out.append(found.location - range.location)
            at = found.location + 1
        }
        return out
    }
}
