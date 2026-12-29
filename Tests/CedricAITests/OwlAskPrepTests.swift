import Foundation
import Testing
import CedricCore
@testable import CedricAI

/// fable-08: asking about a long document read all of it several times on the main thread before anything was sent.
@Suite struct OwlAskPrepTests {
    enum Local { @TaskLocal static var value = 0 }

    @MainActor @Test func theWorkLeavesTheMainThreadAndKeepsTaskLocals() async {
        #expect(pthread_main_np() != 0)
        let seen = await Local.$value.withValue(7) { await OwlAskPrep.offMain { (pthread_main_np() != 0, Local.value) } }
        #expect(!seen.0 && seen.1 == 7)
        // Cancelled or not, the caller gets its answer and decides.
        let late = Task { @MainActor in await OwlAskPrep.offMain { Task.isCancelled ? 1 : 2 } }
        late.cancel()
        #expect([1, 2].contains(await late.value))
    }

    /// The panel and the iPhone's view: every pass over the document is inside `offMain`, except the scope chip's
    /// (`preview: true`), which reads only what fits.
    @Test func theAskViewsPrepareOffTheMainThread() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["Sources/CedricApp/Owl/OwlChatPanel.swift", "ios/Owlink/AskCedricView.swift"] {
            let url = root.appendingPathComponent(file)
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { continue }   // not beside the iOS test bundle
            let lines = source.components(separatedBy: "\n")
            var passes = 0
            for (i, line) in lines.enumerated() where line.contains("OwlChatRequest.documentContext(") || line.contains("OwlChunkedReviewRunner.plan(")
                || line.contains(".contextAdditions(") || line.contains("OwlChunkedReviewRunner.wholeRequest(") || line.contains("Self.inlineRequest(") {
                if lines[i..<min(i + 6, lines.count)].contains(where: { $0.contains("preview: true") }) { continue }
                // `inlineRequest` is itself called inside `offMain`.
                if lines[max(0, i - 6)..<i].contains(where: { $0.contains("static func inlineRequest(") }) { continue }
                if lines[max(0, i - 8)..<i].contains(where: { $0.contains("useTools: tools, prose: prose)") }), line.contains("let additions"), file.hasPrefix("ios") { continue }
                passes += 1
                #expect(lines[max(0, i - 4)...i].contains { $0.contains("OwlAskPrep.offMain {") }, "\(file):\(i + 1): \(line)")
            }
            #expect(passes >= 3, "\(file)")
        }
    }

    /// A measurement, not a limit: CEDRIC_PREP_TIMES=1 prints what the passes take.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CEDRIC_PREP_TIMES"] != nil)) func times() {
        struct Quiet: OwlChatEngine {
            var title: String { "t" }
            var scoreKey: String { "t" }
            var contextBudget: Int { 9_000 }
            func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                      onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn { .answer("") }
        }
        let log = (0..<60_000).map { "2026-12-29 10:00:\(String(format: "%02d", $0 % 60)) INFO worker \($0 % 17) finished job \($0) in \($0 % 400) ms" }.joined(separator: "\n")
        let yaml = "services:\n" + (0..<6_000).map { "  - name: svc-\($0)\n    replicas: \($0 % 9)\n    image: repo/svc-\($0):1.\($0)\n" }.joined()
        for (name, text, language) in [("log 60k lines", log, "log"), ("yaml 18k lines", yaml, "yaml")] {
            let s = OwlDocumentSnapshot(text: text, generation: 1, selection: NSRange(location: 0, length: 0), visible: NSRange(location: 0, length: 2_000),
                                        fileName: "a." + language, language: language)
            for q in ["What is this about?", "How many errors are there?"] {
                let t0 = ContinuousClock.now
                let ctx = OwlChatRequest.documentContext(s, scope: .wholeDocument, engineBudget: 9_000, history: [], question: q, action: nil,
                                                         tools: false, server: false, prose: false)!
                let t1 = ContinuousClock.now
                let plan = OwlChunkedReviewRunner.plan(OwlChatRequest(question: q, action: nil, context: ctx, snapshot: s, history: [], useTools: false, prose: false), engine: Quiet())
                print("PREP \(name) | \(q) | context \(t1 - t0) | plan \(ContinuousClock.now - t1) | parts \(plan?.parts.count ?? 0)")
            }
        }
    }
}
