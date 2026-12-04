import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Which built-in models each device is offered (the iOS port).
@Suite struct ModelOfferTests {
    let catalog = ModelCatalog.bundled()!

    @Test func macGetsEveryModel() {
        #expect(catalog.offered(on: .mac) == catalog.models)
    }

    @Test func iOSOffersEveryCommercialModelAndNeverTheNonCommercialOne() {
        let ids = catalog.offered(on: .iPhone).map(\.id)
        #expect(ids == ["qwen3-4b-instruct-2507-q4_k_m", "qwen2.5-coder-1.5b-instruct-q4_k_m",
                        "qwen2.5-coder-7b-instruct-q4_k_m", "qwen3-4b-q4_k_m",
                        "qwen2.5-0.5b-instruct-q4_k_m", "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m"])
        #expect(catalog.offered(on: .iPad(largeMemory: false)) == catalog.offered(on: .iPhone))
        #expect(catalog.offered(on: .iPad(largeMemory: true)) == catalog.offered(on: .iPhone))
    }

    @Test func macStillGetsTheNonCommercialModelToo() {
        #expect(catalog.offered(on: .mac).map(\.id).contains("qwen2.5-coder-3b-instruct-q4_k_m"))
        #expect(catalog.offered(on: .mac).count == 8)
    }

    @Test func iPadMemoryThreshold() {
        #expect(ModelCatalog.Device.iPad(physicalMemory: 8 * 1_073_741_824) == .iPad(largeMemory: true))
        #expect(ModelCatalog.Device.iPad(physicalMemory: 6 * 1_073_741_824) == .iPad(largeMemory: false))
    }
}

@Suite struct ModelMemoryGateTests {
    let small = ModelCatalog.bundled()!.models.first { $0.parametersB <= 2.0 }!

    @Test func refusesWhenShort() {
        let need = ModelMemoryGate.bytesNeeded(forModelOfSize: small.sizeBytes)
        #expect(need > small.sizeBytes)
        #expect(ModelMemoryGate.refusal(for: small, available: need) == nil)
        let why = ModelMemoryGate.refusal(for: small, available: need - 1)
        #expect(why?.contains(small.name) == true)
        #expect(why?.contains("smaller model") == true)
    }

    @Test func memoryEstimateScalesWithContextWindow() {
        let fourK = ModelMemoryGate.bytesNeeded(forModelOfSize: small.sizeBytes, contextTokens: 4096)
        let eightK = ModelMemoryGate.bytesNeeded(forModelOfSize: small.sizeBytes, contextTokens: 8192)
        #expect(eightK - small.sizeBytes - 256 * 1_048_576 == 2 * (fourK - small.sizeBytes - 256 * 1_048_576))
        #expect(ModelMemoryGate.bytesNeeded(forModelOfSize: small.sizeBytes, contextTokens: 1024) == fourK)
        #if os(iOS)
        #expect(ModelMemoryGate.defaultContextTokens == 8192)
        #else
        #expect(ModelMemoryGate.defaultContextTokens == 16384)
        #endif
        let runtimeNeed = ModelMemoryGate.bytesNeeded(forModelOfSize: small.sizeBytes, contextTokens: ModelMemoryGate.defaultContextTokens)
        #expect(ModelMemoryGate.bytesNeeded(forModelOfSize: small.sizeBytes) == runtimeNeed)
        #expect(ModelMemoryGate.refusal(for: small, available: runtimeNeed - 1) != nil)
        #expect(ModelMemoryGate.refusal(for: small, available: runtimeNeed) == nil)
    }
}
