import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-783: a Test Connection that finishes after the address changed must not store its report (the model menu
/// would offer the OLD server's models). astra-820: an Ask turn that fails after text arrived shows the error alone.
@Suite struct AIResultCurrencyTests {
    private func server(_ port: Int, model: String? = "m") -> LocalAISettings {
        LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://studio.local:\(port)/v1")!, model: model)
    }

    private static let report = ConnectionReport(models: [LocalModelInfo(id: "old-server-model")], latency: 0.1, suggested: nil, error: nil)

    /// The test closure never looks at cancellation, as a request that was already on the wire.
    private func run(started: LocalAISettings, saved: Box<LocalAISettings>, during: @escaping @Sendable () -> Void) async -> ConnectionReport? {
        await AIResultCurrency.connectionReport(started: started, now: { saved.value }) {
            during()
            return Self.report
        }
    }

    @Test func aReportFinishingAfterTheAddressChangedIsDropped() async {
        let saved = Box(server(1234))
        let r = await run(started: server(1234), saved: saved) { saved.mutate { $0 = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://other.local:1234/v1")!, model: "m") } }
        #expect(r == nil, "the old server's report was kept: \(String(describing: r?.models.map(\.id)))")
    }

    @Test func aReportFinishingAfterThePortChangedIsDropped() async {
        let saved = Box(server(1234))
        let r = await run(started: server(1234), saved: saved) { saved.mutate { $0 = LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: "http://studio.local:4321/v1")!, model: "m") } }
        #expect(r == nil)
    }

    @Test func aReportFinishingAfterTheEngineChangedIsDropped() async {
        let saved = Box(server(1234))
        let r = await run(started: server(1234), saved: saved) { saved.mutate { $0 = LocalAISettings(enabled: true, backend: .builtIn, model: nil) } }
        #expect(r == nil)
    }

    @Test func guardAReportForTheSameServerIsKept() async {
        let saved = Box(server(1234))
        let r = await run(started: server(1234), saved: saved) {}
        #expect(r?.models.map(\.id) == ["old-server-model"])
    }

    @Test func guardAnotherModelOnTheSameServerKeepsTheReport() async {
        let saved = Box(server(1234))
        let r = await run(started: server(1234), saved: saved) { saved.mutate { $0.model = "other" } }
        #expect(r != nil)
    }

    @Test func twoAddressesWithNoHostAreNotTheSameServer() {
        func bad(_ s: String) -> LocalAISettings { LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: s)!, model: "m") }
        #expect(!AIResultCurrency.sameEngine(bad("abc"), bad("def")), "two unparseable addresses counted as one server")
        #expect(AIResultCurrency.sameEngine(bad("abc"), bad("abc")))
    }

    @Test func theSamePathWithATrailingSlashIsTheSameServer() {
        func at(_ u: String) -> LocalAISettings { LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: u)!, model: "m") }
        #expect(AIResultCurrency.sameEngine(at("http://studio.local:8080/v1"), at("http://STUDIO.local:8080/v1/")))
    }

    @Test func anotherPathOrQueryOnTheSameHostIsAnotherModelList() {
        func at(_ u: String) -> LocalAISettings { LocalAISettings(enabled: true, backend: .custom, baseURL: URL(string: u)!, model: "m") }
        #expect(!AIResultCurrency.sameEngine(at("http://studio.local:8080/team-a/v1"), at("http://studio.local:8080/team-b/v1")))
        #expect(!AIResultCurrency.sameEngine(at("http://studio.local:8080/v1?org=a"), at("http://studio.local:8080/v1?org=b")))
    }

    // Only the newest of a series of runs writes its result (the iOS Test Connection line).
    @Test func onlyTheNewestRunIsLatest() {
        var runs = AIResultCurrency.Latest()
        let first = runs.begin()
        #expect(runs.isLatest(first))
        let second = runs.begin()
        #expect(!runs.isLatest(first), "an older run may still write its result")
        #expect(runs.isLatest(second))
    }

    @Test func aTurnCutOffMidStreamKeepsWhatArrivedAndSaysSo() {
        let text = AIResultCurrency.failedTurnText(streamed: "The answer is", error: "The answer was cut off before it finished.",
                                                   keepsPartial: true, guard: nil, forced: nil)
        #expect(text == "The answer is (The answer was cut off before it finished.)")
    }

    // MARK: astra-820

    @Test func aFailedTurnShowsTheErrorAlone() {
        let text = AIResultCurrency.failedTurnText(streamed: "The first half of the answer", error: "The AI server is not on this Mac or the local network.",
                                                   keepsPartial: false, guard: nil, forced: nil)
        #expect(text == "The AI server is not on this Mac or the local network.", "the streamed part was kept: \(text)")
    }

    @Test func aTimedOutTurnShowsTheErrorAlone() {
        let text = AIResultCurrency.failedTurnText(streamed: "Half", error: "The model took too long to answer.", keepsPartial: false, guard: nil, forced: nil)
        #expect(text == "The model took too long to answer.")
    }

    @Test func guardAUserStopKeepsWhatStreamed() {
        let text = AIResultCurrency.failedTurnText(streamed: "Half", error: "Stopped.", keepsPartial: true, guard: nil, forced: nil)
        #expect(text == "Half (Stopped.)")
    }

    @Test func guardNothingStreamedShowsTheError() {
        #expect(AIResultCurrency.failedTurnText(streamed: "", error: "Boom", keepsPartial: false, guard: nil, forced: nil) == "Boom")
    }
}
