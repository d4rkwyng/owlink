import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// astra-806: Quiet, Not in This File and automatic checks turned off stop an on-device check too.
@Suite struct OnDeviceHintGateTests {
    private final class ClosesWhileLoading: BuiltInRuntime, @unchecked Sendable {
        let fake = FakeRuntime()
        let open = Box(true)
        func load(modelAt url: URL) async throws -> any LoadedModel {
            open.mutate { $0 = false }
            return try await fake.load(modelAt: url)
        }
    }
    private func context() -> OwlContext {
        let text = "let total = 1\nlet other = total + 2\nprint(other, total)\n"
        return OwlContext(fileName: "a.swift", language: "swift", text: text, textStart: 0, visibleRange: NSRange(location: 0, length: 20),
                          selection: nil, documentID: UUID(), editGeneration: 1, isWholeDocument: true)
    }
    private func provider(_ rt: any BuiltInRuntime) -> BuiltInHintProvider {
        BuiltInHintProvider(model: testModel(body: Data("x".utf8)), path: URL(fileURLWithPath: "/tmp/gate.gguf"), host: BuiltInModelHost(runtime: rt))
    }

    @Test func quietWhileTheModelLoadsRunsNothing() async {
        let rt = ClosesWhileLoading(), open = rt.open
        await #expect(throws: LocalAIError.cancelled) {
            _ = try await BuiltInLoad.$intent.withValue(.userAsked) {
                try await SendGate.$current.withValue(.init { open.value }) { try await provider(rt).requestHints(for: context()) }
            }
        }
        #expect(rt.fake.loads.value.count == 1 && rt.fake.requests.value.isEmpty)
    }

    /// GUARD: with no gate, or an open one, it runs.
    @Test func anOpenGateRuns() async throws {
        let rt = FakeRuntime()
        try await BuiltInLoad.$intent.withValue(.userAsked) {
            _ = try await provider(rt).requestHints(for: context())
            _ = try await SendGate.$current.withValue(.init { true }) { try await provider(rt).requestHints(for: context()) }
        }
        #expect(rt.requests.value.count == 2)
    }

#if canImport(FoundationModels) && arch(arm64)
    @Test func appleIntelligenceAsksTheGateFirst() async {
        await #expect(throws: LocalAIError.cancelled) {
            _ = try await SendGate.$current.withValue(.init { false }) { try await AppleFoundationModelsProvider().requestHints(for: context()) }
        }
    }
#endif
}
