import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Cedric suggestion-quality eval harness (scratch worktree only; never in
/// normal runs). Skipped unless CEDRIC_EVAL=1.
///
///   CEDRIC_EVAL=1
///   CEDRIC_EVAL_DIR=<scratch dir, outside the repo>   (docs/, out/)
///   CEDRIC_EVAL_ENGINE=builtIn:<catalog id> | apple
///   CEDRIC_EVAL_DOCS=pilot | all | a.md,b.swift             (default pilot; pilot = docs/pilot.txt)
///   CEDRIC_EVAL_RUN=1                                       (run label; out/<engine>/run<label>/)
///
/// Mirrors OwlChatPanel.ask: tool gate (OwlToolGate, bundled scores),
/// BuiltInLoad.userAsked, documentContext on the whole document, chunked
/// review when planned, OwlChatRunner otherwise. Writes one JSON per doc.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CEDRIC_EVAL"] == "1"), .serialized)
struct CedricEvalLiveTests {
    static let env = ProcessInfo.processInfo.environment

    static func languageFor(_ file: String) -> String {
        switch (file as NSString).pathExtension.lowercased() {
        case "md", "markdown": return "markdown"
        case "swift": return "swift"
        case "py": return "python"
        case "js": return "javascript"
        case "json": return "json"
        case "html": return "html"
        default: return "plain"
        }
    }

    static func proposalDict(_ p: OwlEditProposal) -> [String: Any] {
        ["firstLine": p.firstLine, "lastLine": p.lastLine, "original": p.original,
         "replacement": p.replacement, "reason": p.reason]
    }

    static func outcomeDict(_ o: OwlChatOutcome) -> [String: Any] {
        ["answer": o.answer, "modelAnswer": o.modelAnswer, "toolCalls": o.toolCalls, "rounds": o.rounds,
         "proposals": o.proposals.map(proposalDict),
         "sections": o.sections.map { ["first": $0.first, "last": $0.last, "text": $0.text] }]
    }

    /// One Ask Cedric request, the way the panel runs it.
    static func ask(_ question: String, action: OwlQuickAction?, snap: OwlDocumentSnapshot, prose: Bool,
                    engine: any OwlChatEngine, tools: Bool) async -> [String: Any] {
        let start = Date()
        var rec: [String: Any] = ["question": question, "action": action?.rawValue ?? "typed", "toolsOn": tools]
        guard let ctx = OwlChatRequest.documentContext(snap, scope: .wholeDocument, engineBudget: engine.contextBudget,
                                                       history: [], question: question, action: action, tools: tools,
                                                       server: engine.usesServer, prose: prose) else {
            rec["error"] = "no context"; return rec
        }
        var req = OwlChatRequest(question: question, action: action, context: ctx, snapshot: snap,
                                 history: [], useTools: tools, prose: prose)
        rec["offeredTools"] = req.tools.map(\.rawValue)
        rec["contextTruncated"] = ctx.truncated
        rec["contextLines"] = [ctx.firstLine, ctx.lastLine]
        do {
            if let plan = OwlChunkedReviewRunner.plan(req, engine: engine) {
                rec["chunkedParts"] = plan.parts.count
                let result = await OwlChunkedReviewRunner.run(req, plan: plan, engine: engine, model: engine.scoreKey,
                                                              describeError: { String(describing: $0) }, stage: { _ in },
                                                              progress: { _, _ in })
                let shown = result.published(cancelled: false)
                rec["outcome"] = outcomeDict(shown.outcome)
                rec["reduceCalls"] = shown.reduceCalls
                if let e = shown.error { rec["error"] = e }
                if shown.stopped { rec["stopped"] = true }
            } else {
                if OwlChunkedReviewRunner.eligible(req) { req = OwlChunkedReviewRunner.wholeRequest(req) }
                let outcome = try await OwlChatRunner.run(req, engine: engine, model: engine.scoreKey) { _ in }
                rec["outcome"] = outcomeDict(outcome)
            }
        } catch {
            rec["error"] = String(describing: error)
        }
        rec["seconds"] = Date().timeIntervalSince(start)
        return rec
    }

    @Test func evalRun() async throws {
        let dir = try #require(Self.env["CEDRIC_EVAL_DIR"], "CEDRIC_EVAL_DIR")
        let spec = try #require(Self.env["CEDRIC_EVAL_ENGINE"], "CEDRIC_EVAL_ENGINE")
        let runLabel = Self.env["CEDRIC_EVAL_RUN"] ?? "1"
        let docsSpec = Self.env["CEDRIC_EVAL_DOCS"] ?? "pilot"
        let docsDir = dir + "/docs"
        let all = try FileManager.default.contentsOfDirectory(atPath: docsDir)
            .filter { $0.range(of: #"^\d\d-.*\.(md|txt|swift|py|js)$"#, options: .regularExpression) != nil }.sorted()
        let names: [String]
        switch docsSpec {
        case "all": names = all
        case "pilot":
            names = try String(contentsOfFile: dir + "/pilot.txt", encoding: .utf8)
                .split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        default: names = docsSpec.split(separator: ",").map(String.init)
        }

        // Engine, as the settings would build it.
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        let backend = try #require(LocalAISettings.Backend(rawValue: parts[0]))
        var s = LocalAISettings(enabled: true)
        s.selectBackend(backend)
        if parts.count > 1 { s.model = parts[1] }
        let engine = try #require(await OwlChatEngines.make(settings: s), "no engine for \(spec)")
        let tag = engine.scoreKey.replacingOccurrences(of: ":", with: "_")
        let outDir = "\(dir)/out/\(tag)/run\(runLabel)"
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let gate = OwlToolGate.bundled()
        let tools = gate.allowsTools(engine.scoreKey)
        print("cedric-eval: engine=\(engine.title) scoreKey=\(engine.scoreKey) contextBudget=\(engine.contextBudget) tools=\(tools) docs=\(names.count) run=\(runLabel)")
        let os = ProcessInfo.processInfo.operatingSystemVersionString

        try await BuiltInLoad.$intent.withValue(.userAsked) {
            let total = Date()
            for name in names {
                let t0 = Date()
                let text = try String(contentsOfFile: "\(docsDir)/\(name)", encoding: .utf8)
                let lang = Self.languageFor(name)
                let prose = lang == "plain" || lang == "markdown"
                let probe = OwlFileProbe(exists: { FileManager.default.fileExists(atPath: docsDir + "/" + $0) })
                let facts = OwlDocumentFacts(fileExists: probe)
                let snap = OwlDocumentSnapshot(text: text, generation: 1, fileName: name, language: lang, facts: facts)
                var rec: [String: Any] = ["doc": name, "engine": engine.scoreKey, "run": runLabel, "language": lang,
                                          "prose": prose, "toolsOn": tools, "os": os, "chars": (text as NSString).length]
                var features: [[String: Any]] = []

                // (a) offline checks (deterministic, no engine)
                let report = OwlChecks.run(snap)
                features.append(["feature": "offline",
                                 "findings": report.findings.map { ["line": $0.line, "rule": $0.rule, "message": $0.message] }])

                // (b) AI grammar, prose only, masked as Grammar.swift does
                if prose {
                    let t = Date()
                    let masked = ProseMask.masked(text as NSString, language: Language(rawValue: lang) ?? .plain)
                    var f: [String: Any] = ["feature": "aiGrammar"]
                    do {
                        let r = try await AIGrammar.check(masked, engine: engine)
                        f["issues"] = r.flatMap { g in g.details.map { d -> [String: Any] in
                            let ns = masked as NSString
                            let word = ns.substring(with: NSRange(location: g.sentence.location + d.range.location, length: d.range.length))
                            return ["find": word, "replacement": d.corrections.first ?? "", "why": d.description,
                                    "line": snap.lineNumber(at: g.sentence.location + d.range.location)]
                        } }
                    } catch { f["error"] = String(describing: error) }
                    f["seconds"] = Date().timeIntervalSince(t)
                    features.append(f)
                }

                // (c) findProblems
                var c = await Self.ask("Find problems", action: .findProblems, snap: snap, prose: prose, engine: engine, tools: tools)
                c["feature"] = "findProblems"; features.append(c)

                // (d) rewrite (prose) / addComments (code)
                let editAction: OwlQuickAction = prose ? .rewrite : .addComments
                var d = await Self.ask(editAction.title(prose: prose), action: editAction, snap: snap, prose: prose, engine: engine, tools: tools)
                d["feature"] = editAction.rawValue; features.append(d)

                // (e) typed question
                var e = await Self.ask("What is wrong with this document?", action: nil, snap: snap, prose: prose, engine: engine, tools: tools)
                e["feature"] = "typed"; features.append(e)

                // (f) background hint provider, code docs only
                if !prose {
                    let t = Date()
                    let ctx = OwlContext(fileName: name, language: lang, text: text, textStart: 0,
                                         visibleRange: NSRange(location: 0, length: (text as NSString).length),
                                         selection: nil, documentID: UUID(), editGeneration: 1)
                    var f: [String: Any] = ["feature": "hints"]
                    func dump(_ h: OwlHint) -> [String: Any] {
                        ["kind": h.kind.rawValue, "title": h.title, "detail": h.detail ?? "", "replacement": h.replacement ?? "",
                         "line": h.range.map { snap.lineNumber(at: $0.location) } ?? 0,
                         "anchored": h.range.map { (text as NSString).substring(with: $0) } ?? ""]
                    }
                    do {
                        if let b = engine as? BuiltInChatEngine {
                            let r = try await BuiltInHintProvider(model: b.model, path: b.path, host: b.host).requestHints(for: ctx)
                            f["hints"] = r.hints.map(dump); f["raw"] = r.result.text
                        } else if engine is AppleChatEngine {
                            #if canImport(FoundationModels) && arch(arm64)
                            let r = try await AppleFoundationModelsProvider().requestHints(for: ctx)
                            f["hints"] = r.hints.map(dump); f["raw"] = r.raw
                            #else
                            f["skipped"] = "Apple hint provider needs the FoundationModels SDK"
                            #endif
                        } else { f["skipped"] = "no hint provider for this engine" }
                    } catch { f["error"] = String(describing: error) }
                    f["seconds"] = Date().timeIntervalSince(t)
                    features.append(f)
                }

                rec["features"] = features
                rec["docSeconds"] = Date().timeIntervalSince(t0)
                let data = try JSONSerialization.data(withJSONObject: rec, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: URL(fileURLWithPath: "\(outDir)/\(name).json"))
                print(String(format: "cedric-eval: %@ done in %.1f s", name, Date().timeIntervalSince(t0)))
            }
            print(String(format: "cedric-eval: total %.1f s", Date().timeIntervalSince(total)))
        }
    }
}
