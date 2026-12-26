import CedricCore
import Foundation

/// How many tokens a text costs, estimated from its characters.
///
/// Ask Cedric's budgets count UTF-16 units at 1.5 per token
/// (`ContextWindow.budgetUnits`). English, code and Markdown cost less than
/// that. A log or CSV full of numbers costs more (the catalog's Qwen models
/// take one token per digit), as do Japanese, Korean, Thai, hashes and
/// Base64: a budget filled with those was over the window, and the whole
/// question failed with "select less".
public enum TextDensity {
    /// Units read per sample, and samples taken at most: a long document is
    /// sampled evenly, never read whole.
    static let sampleUnits = 4_096
    static let maxSamples = 32

    /// The part of a budget that `text` leaves usable, 1 for ordinary text,
    /// never under 0.5. By the densest sample: any part may be the one sent.
    public static func fit(_ text: String) -> Double {
        let ns = text as NSString
        guard ns.length > 0 else { return 1 }
        let samples = min(maxSamples, (ns.length + sampleUnits - 1) / sampleUnits)
        let step = ns.length / samples
        var buffer = [unichar](repeating: 0, count: min(sampleUnits, ns.length))
        var densest = 0.0
        for i in 0..<samples {
            let start = i * step, n = min(buffer.count, ns.length - start)
            ns.getCharacters(&buffer, range: NSRange(location: start, length: n))
            densest = max(densest, tokensPerUnit(buffer[0..<n]))
        }
        return densest <= 2.0 / 3 ? 1 : max(0.5, 2.0 / 3 / densest)
    }

    static func tokensPerUnit(_ units: ArraySlice<unichar>) -> Double {
        guard !units.isEmpty else { return 0 }
        var tokens = 0.0
        // Letters and digits in a row: a long run is a hash, a key or
        // Base64, not words.
        var run = 0, runTokens = 0.0
        func endRun() {
            tokens += run >= 32 ? max(runTokens, Double(run) * 0.75) : runTokens
            run = 0
            runTokens = 0
        }
        for u in units {
            switch u {
            case 0x30...0x39: run += 1; runTokens += 1
            case 0x41...0x5a, 0x61...0x7a: run += 1; runTokens += 0.25
            case 0x20, 0x09: endRun(); tokens += 0.1
            case 0..<0x80: endRun(); tokens += 0.5
            case 0x80..<0x700: endRun(); tokens += 0.5             // Latin with accents, Greek, Cyrillic, Hebrew, Arabic
            case 0x3400...0x9fff: endRun(); tokens += 0.75         // Chinese characters
            case 0x2000..<0x2e80: endRun(); tokens += 1            // punctuation and symbols
            case 0x3000..<0x3400, 0xac00...0xd7a3: endRun(); tokens += 0.9   // kana, Hangul
            default: endRun(); tokens += 1                         // other scripts, emoji halves
            }
        }
        endRun()
        return tokens / Double(units.count)
    }
}

extension ContextWindow {
    /// `budget` for a chat about `text` (`TextDensity.fit`). A server's
    /// budget is a cap well inside most windows, and stays as it is.
    public static func budget(_ budget: Int, for text: String, server: Bool) -> Int {
        server ? budget : Int(Double(max(0, budget)) * TextDensity.fit(text))
    }
}

extension OwlChatEngine {
    /// This engine with its budget made to fit `text`; itself when it does.
    public func fitted(to text: String) -> any OwlChatEngine {
        let b = ContextWindow.budget(contextBudget, for: text, server: usesServer)
        return b == contextBudget ? self : FittedChatEngine(base: self, contextBudget: b)
    }
}

/// `base` with a smaller budget; everything else is `base`'s.
struct FittedChatEngine: OwlChatEngine {
    let base: any OwlChatEngine
    let contextBudget: Int

    var title: String { base.title }
    var scoreKey: String { base.scoreKey }
    var usesServer: Bool { base.usesServer }
    var destination: String { base.destination }
    var serverBaseURL: URL? { base.serverBaseURL }

    func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
              onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
        try await base.turn(messages, tools: tools, toolbox: toolbox, maxTokens: maxTokens, onText: onText)
    }
}
