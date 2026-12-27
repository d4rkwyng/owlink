import Foundation

/// UTF-16 without a byte-order mark in other scripts than Latin (astra-376).
/// `TextCodec.guessUTF16` knows it by its many zero bytes, which Japanese,
/// Russian or Arabic text has only at its spaces and line ends.
extension TextCodec {
    /// The script a UTF-16 unit is written in, for `guessUTF16Script`.
    private enum Script: Int, CaseIterable { case latin, greek, cyrillic, hebrew, arabic, thai, eastAsian }

    /// The byte order in which `sample` reads as text: every unit a printable
    /// character of ASCII, a common script or punctuation, a space or line end
    /// among them, and nearly all letters outside ASCII from one script. Nil
    /// if there is none, or no zero byte: such a file is not taken for a
    /// binary one, and may be UTF-8.
    static func guessUTF16Script(_ sample: Data) -> TextEncoding? {
        guard sample.count >= 8, sample.count % 2 == 0, sample.contains(0) else { return nil }
        let bytes = [UInt8](sample)
        let little = readsAsScript(bytes, bigEndian: false), big = readsAsScript(bytes, bigEndian: true)
        guard little != big else { return nil }
        return little ? .utf16LENoBOM : .utf16BENoBOM
    }

    private static func readsAsScript(_ bytes: [UInt8], bigEndian: Bool) -> Bool {
        var counts = [Int](repeating: 0, count: Script.allCases.count)
        var breaks = 0, pendingHigh = false
        for i in stride(from: 0, to: bytes.count, by: 2) {
            let a = UInt16(bytes[i]), b = UInt16(bytes[i + 1])
            let u = bigEndian ? a << 8 | b : b << 8 | a
            if pendingHigh {
                guard UTF16.isTrailSurrogate(u) else { return false }
                pendingHigh = false
                continue
            }
            switch u {
            case 0x09, 0x0A, 0x0D, 0x20: breaks += 1
            case 0x21...0x7E: break
            // No-break space, « » and the like; dashes, quotes, bullets, …
            case 0xA0...0xBF, 0x2010...0x2027, 0x2030...0x205E, 0x20A0...0x20BF: break
            case 0xC0...0x24F: counts[Script.latin.rawValue] += 1
            case 0x370...0x3FF: counts[Script.greek.rawValue] += 1
            case 0x400...0x52F: counts[Script.cyrillic.rawValue] += 1
            case 0x591...0x5F4: counts[Script.hebrew.rawValue] += 1
            case 0x600...0x6FF: counts[Script.arabic.rawValue] += 1
            case 0xE01...0xE5B: counts[Script.thai.rawValue] += 1
            // Kana and CJK punctuation, Han, Hangul, full-width forms.
            case 0x3000...0x30FF, 0x4E00...0x9FFF, 0xAC00...0xD7A3, 0xFF01...0xFFEE: counts[Script.eastAsian.rawValue] += 1
            // Emoji and rare Han: a pair. The sample may end inside one.
            case 0xD800...0xDBFF: pendingHigh = true
            default: return false
            }
        }
        let letters = counts.reduce(0, +)
        return breaks > 0 && letters > 0 && (counts.max() ?? 0) * 10 >= letters * 9
    }
}
