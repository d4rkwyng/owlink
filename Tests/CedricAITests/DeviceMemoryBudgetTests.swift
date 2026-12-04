import Foundation
import Testing
@testable import CedricAI

/// The iOS memory budget: injected available bytes, literal expected values.
/// Catalog sizes used (bytes): Qwen2.5 Coder 1.5B 1_117_320_768 with 28_672
/// KV bytes per token; Qwen3 4B 2_497_281_120 with 147_456; Coder 7B
/// 4_683_073_536 with 57_344; overhead 536_870_912.
@Suite struct DeviceMemoryBudgetTests {
    let catalog = ModelCatalog.bundled(includingIOSOnly: true)!
    func model(_ id: String) -> BuiltInModel { catalog.model(id: id)! }
    var coder15: BuiltInModel { model("qwen2.5-coder-1.5b-instruct-q4_k_m") }
    var coder7: BuiltInModel { model("qwen2.5-coder-7b-instruct-q4_k_m") }
    let gib: Int64 = 1_073_741_824

    @Test func needIsWeightsPlusKVPlusOverhead() {
        #expect(DeviceMemoryBudget.bytesNeeded(for: coder15, contextTokens: 4096) == 1_771_632_192)
        #expect(DeviceMemoryBudget.bytesNeeded(for: coder15, contextTokens: 8192) == 1_889_072_704)
        #expect(DeviceMemoryBudget.bytesNeeded(for: coder7, contextTokens: 4096) == 5_454_825_472)
    }

    @Test func usableIsThreeQuartersAndNegativeIsZero() {
        #expect(DeviceMemoryBudget(availableBytes: 4_000_000_000).usableBytes == 3_000_000_000)
        #expect(DeviceMemoryBudget(availableBytes: -5).availableBytes == 0)
        #expect(DeviceMemoryBudget(availableBytes: 0).fit(for: coder15) == .hidden)
    }

    @Test func fourKBoundary() {
        #expect(DeviceMemoryBudget(availableBytes: 2_362_176_256).fit(for: coder15) == .fits(contextTokens: 4096))
        #expect(DeviceMemoryBudget(availableBytes: 2_362_176_255).fit(for: coder15) == .needsMore(needBytes: 1_771_632_192))
    }

    @Test func eightKBoundary() {
        #expect(DeviceMemoryBudget(availableBytes: 2_518_763_608).fit(for: coder15) == .fits(contextTokens: 8192))
        #expect(DeviceMemoryBudget(availableBytes: 2_518_763_607).fit(for: coder15) == .fits(contextTokens: 4096))
    }

    @Test func hiddenBoundaryIsOnePointFiveTimesAvailable() {
        #expect(DeviceMemoryBudget(availableBytes: 3_636_550_314).fit(for: coder7) == .hidden)
        #expect(DeviceMemoryBudget(availableBytes: 3_636_550_315).fit(for: coder7) == .needsMore(needBytes: 5_454_825_472))
    }

    @Test func greyedReasonText() {
        let b = DeviceMemoryBudget(availableBytes: 3_636_550_315)
        #expect(b.reason(needBytes: 5_454_825_472) == "Needs about 5.1 GB; this device allows about 2.5 GB for Owlink.")
        #expect(DeviceMemoryBudget(availableBytes: 3 * gib).footerLine == "Owlink can use about 2.2 GB for a model on this device.")
    }

    @Test func fallbackIsFortyFivePercentOfPhysical() {
        #expect(DeviceMemoryBudget.fallback(physicalMemory: 4 << 30).availableBytes == 1_932_735_283)
        #expect(DeviceMemoryBudget.fallback(physicalMemory: 8 << 30).availableBytes == 3_865_470_566)
    }

    @Test func eightGBPhoneRunsFourBAndGreysTheSevenB() {
        let b = DeviceMemoryBudget(availableBytes: 6 * gib)
        let offers = catalog.offers(on: .iPhone, budget: b)
        #expect(offers.map(\.id) == ["qwen3-4b-instruct-2507-q4_k_m", "qwen2.5-coder-1.5b-instruct-q4_k_m", "qwen3-4b-q4_k_m",
                                     "qwen2.5-0.5b-instruct-q4_k_m", "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m",
                                     "qwen2.5-coder-7b-instruct-q4_k_m"])
        #expect(offers.map(\.isGreyed) == [false, false, false, false, false, false, true])
        #expect(offers.map(\.windowLabel) == ["8K window", "8K window", "8K window", "8K window", "8K window", "8K window", nil])
        #expect(offers[6].reason == "Needs about 5.1 GB; this device allows about 4.5 GB for Owlink.")
        #expect(catalog.recommended(on: .iPhone, budget: b)?.id == "qwen3-4b-instruct-2507-q4_k_m")
    }

    @Test func smallPhoneRunsOnlyTheHalfBillionAndGreysTheSmallOnes() {
        let b = DeviceMemoryBudget(availableBytes: 2 * gib)
        let offers = catalog.offers(on: .iPhone, budget: b)
        #expect(offers.map(\.id) == ["qwen2.5-0.5b-instruct-q4_k_m", "qwen2.5-coder-1.5b-instruct-q4_k_m",
                                     "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m"])
        #expect(offers.map(\.isGreyed) == [false, true, true, true])
        #expect(offers[1].reason == "Needs about 1.7 GB; this device allows about 1.5 GB for Owlink.")
        #expect(offers[3].reason == "Needs about 2.0 GB; this device allows about 1.5 GB for Owlink.")
        #expect(catalog.recommended(on: .iPhone, budget: b)?.id == "qwen2.5-0.5b-instruct-q4_k_m")
    }

    @Test func midPhoneRecommendsTheLargestModelThatRuns() {
        let b = DeviceMemoryBudget(availableBytes: 3 * gib)
        let offers = catalog.offers(on: .iPhone, budget: b)
        #expect(offers.map(\.id) == ["qwen2.5-coder-1.5b-instruct-q4_k_m", "qwen2.5-0.5b-instruct-q4_k_m",
                                     "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m",
                                     "qwen3-4b-instruct-2507-q4_k_m", "qwen3-4b-q4_k_m"])
        #expect(offers.map(\.isGreyed) == [false, false, false, false, true, true])
        #expect(offers.map(\.windowLabel) == ["8K window", "8K window", "8K window", "4K window", nil, nil])
        #expect(catalog.recommended(on: .iPhone, budget: b)?.id == "qwen3-1.7b-q4_k_m")
    }

    @Test func macListsEverythingNeverGreyed() {
        let offers = catalog.offers(on: .mac, budget: DeviceMemoryBudget(availableBytes: 0))
        #expect(offers.map(\.id) == ["qwen3-4b-instruct-2507-q4_k_m", "qwen2.5-coder-3b-instruct-q4_k_m", "qwen2.5-coder-1.5b-instruct-q4_k_m",
                                     "qwen2.5-coder-7b-instruct-q4_k_m", "qwen3-4b-q4_k_m"])
        #expect(offers.allSatisfy { !$0.isGreyed && $0.windowLabel == nil && $0.reason == nil })
    }
}
