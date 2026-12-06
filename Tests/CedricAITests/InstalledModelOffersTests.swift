import Foundation
import Testing
@testable import CedricAI

/// AA-06: a model that is already on disk keeps its row (greyed, with
/// Delete) on iPhone and iPad even when it is no longer offered.
@Suite struct InstalledModelOffersTests {
    let catalog = ModelCatalog.bundled(includingIOSOnly: true)!
    let gib: Int64 = 1_073_741_824
    let nonCommercial = "qwen2.5-coder-3b-instruct-q4_k_m"

    @Test func anInstalledNonCommercialModelStaysListedGreyedAndDeletable() throws {
        let b = DeviceMemoryBudget(availableBytes: 8 * gib)
        #expect(!catalog.offers(on: .iPad(largeMemory: true), budget: b).contains { $0.id == nonCommercial }, "not offered when not installed")
        let offers = catalog.offers(on: .iPad(largeMemory: true), budget: b, installed: [nonCommercial])
        let row = try #require(offers.first { $0.id == nonCommercial }, "the installed model has a row")
        #expect(row.isGreyed, "greyed: it can't be picked")
        #expect(row.downloadButton(runtimeAvailable: true) == .none, "no Download button")
        #expect(row.reason?.contains("non-commercial") == true)
        #expect(offers.last?.id == nonCommercial, "after the models that run")
    }

    @Test func anInstalledModelPastTheMemoryCutOffStaysListed() throws {
        let b = DeviceMemoryBudget(availableBytes: 2 * gib)
        let big = "qwen2.5-coder-7b-instruct-q4_k_m"
        #expect(!catalog.offers(on: .iPhone, budget: b).contains { $0.id == big })
        let row = try #require(catalog.offers(on: .iPhone, budget: b, installed: [big]).first { $0.id == big })
        #expect(row.isGreyed)
    }

    @Test func installedModelsDoNotChangeTheRestOfTheList() {
        let b = DeviceMemoryBudget(availableBytes: 6 * gib)
        let plain = catalog.offers(on: .iPhone, budget: b)
        let withInstalled = catalog.offers(on: .iPhone, budget: b, installed: [plain[0].id])
        #expect(withInstalled == plain)
    }
}
