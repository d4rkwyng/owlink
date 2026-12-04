import Foundation
import Testing
@testable import CedricAI
import CedricCore

/// Which built-in models each device is offered (the iOS port).
@Suite struct ModelOfferTests {
    let catalog = ModelCatalog.bundled(includingIOSOnly: true)!

    @Test func macGetsEveryModel() {
        #expect(catalog.offered(on: .mac).map(\.id) == ["qwen3-4b-instruct-2507-q4_k_m", "qwen2.5-coder-3b-instruct-q4_k_m",
                                                      "qwen2.5-coder-1.5b-instruct-q4_k_m", "qwen2.5-coder-7b-instruct-q4_k_m", "qwen3-4b-q4_k_m"])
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
        #expect(catalog.offered(on: .mac).count == 5)
    }

    @Test func iPadMemoryThreshold() {
        #expect(ModelCatalog.Device.iPad(physicalMemory: 8 * 1_073_741_824) == .iPad(largeMemory: true))
        #expect(ModelCatalog.Device.iPad(physicalMemory: 6 * 1_073_741_824) == .iPad(largeMemory: false))
    }
}
