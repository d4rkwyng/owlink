import Foundation
import Testing
@testable import CedricAI

/// The three small models added for iOS, with literal values from the
/// Hugging Face API (size and LFS sha256) and the files hashed locally.
@Suite struct IOSModelTierCatalogTests {
    let catalog = ModelCatalog.bundled()!
    let gib: Int64 = 1_073_741_824

    @Test func qwen25Half() throws {
        let m = try #require(catalog.model(id: "qwen2.5-0.5b-instruct-q4_k_m"))
        #expect(m.sizeBytes == 491_400_032)
        #expect(m.sha256 == "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db")
        #expect(m.revision == "9217f5db79a29953eb74d5343926648285ec7e67")
        #expect(m.url.absoluteString == "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/9217f5db79a29953eb74d5343926648285ec7e67/qwen2.5-0.5b-instruct-q4_k_m.gguf")
        #expect(m.licenseURL.absoluteString == "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/blob/9217f5db79a29953eb74d5343926648285ec7e67/LICENSE")
        #expect(m.license == "Apache-2.0" && !m.isNonCommercial && !m.isDefault)
        #expect(m.kvBytesPerToken == 12_288 && m.family == "qwen2.5")
    }

    @Test func qwen25OneAndAHalf() throws {
        let m = try #require(catalog.model(id: "qwen2.5-1.5b-instruct-q4_k_m"))
        #expect(m.sizeBytes == 1_117_320_736)
        #expect(m.sha256 == "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e")
        #expect(m.revision == "91cad51170dc346986eccefdc2dd33a9da36ead9")
        #expect(m.url.absoluteString == "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/91cad51170dc346986eccefdc2dd33a9da36ead9/qwen2.5-1.5b-instruct-q4_k_m.gguf")
        #expect(m.licenseURL.absoluteString == "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/blob/91cad51170dc346986eccefdc2dd33a9da36ead9/LICENSE")
        #expect(m.license == "Apache-2.0" && !m.isNonCommercial && !m.isDefault)
        #expect(m.kvBytesPerToken == 28_672 && m.family == "qwen2.5")
    }

    @Test func qwen3OnePointSeven() throws {
        let m = try #require(catalog.model(id: "qwen3-1.7b-q4_k_m"))
        #expect(m.sizeBytes == 1_107_409_472)
        #expect(m.sha256 == "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897")
        #expect(m.revision == "d7f544eead698dbd1f15126ef60b45a1e1933222")
        #expect(m.url.absoluteString == "https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/d7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_K_M.gguf")
        #expect(m.licenseURL.absoluteString == "https://huggingface.co/Qwen/Qwen3-1.7B/blob/70d244cc86ccca08cf5af4e1e306ecf908b1ad5e/LICENSE")
        #expect(m.license == "Apache-2.0" && !m.isNonCommercial && !m.isDefault)
        #expect(m.kvBytesPerToken == 114_688)
        #expect(m.promptModelName == "qwen3-qwen3-1.7b-q4_k_m")
    }

    @Test func theOldCatalogEntriesAreUntouched() throws {
        #expect(catalog.models.prefix(5).map(\.id) == ["qwen3-4b-instruct-2507-q4_k_m", "qwen2.5-coder-3b-instruct-q4_k_m",
                                                        "qwen2.5-coder-1.5b-instruct-q4_k_m", "qwen2.5-coder-7b-instruct-q4_k_m", "qwen3-4b-q4_k_m"])
        #expect(catalog.defaultModel?.id == "qwen3-4b-instruct-2507-q4_k_m")
    }

    @Test func budgetOffersGreysOrHidesTheThree() {
        func state(_ available: Int64) -> [String: String] {
            let b = DeviceMemoryBudget(availableBytes: available)
            var out: [String: String] = [:]
            for id in ["qwen2.5-0.5b-instruct-q4_k_m", "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m"] {
                switch b.fit(for: catalog.model(id: id)!) {
                case .fits(let n): out[id] = "fits \(n ?? 0)"
                case .needsMore: out[id] = "grey"
                case .hidden: out[id] = "hidden"
                }
            }
            return out
        }
        // 0.5B: need 1_078_602_592 at 4K -> hidden below 719_068_395 (1.5x), runs from 1_438_136_792.
        #expect(state(719_068_394)["qwen2.5-0.5b-instruct-q4_k_m"] == "hidden")
        #expect(state(719_068_395)["qwen2.5-0.5b-instruct-q4_k_m"] == "grey")
        #expect(state(1_438_136_792)["qwen2.5-0.5b-instruct-q4_k_m"] == "fits 4096")
        // 2 GiB phone: 0.5B runs at 8K, 1.5B and 1.7B grey.
        #expect(state(2 * gib) == ["qwen2.5-0.5b-instruct-q4_k_m": "fits 8192", "qwen2.5-1.5b-instruct-q4_k_m": "grey", "qwen3-1.7b-q4_k_m": "grey"])
        // 3 GiB: 1.7B only at 4K (its KV is 4x the Qwen2.5's).
        #expect(state(3 * gib) == ["qwen2.5-0.5b-instruct-q4_k_m": "fits 8192", "qwen2.5-1.5b-instruct-q4_k_m": "fits 8192", "qwen3-1.7b-q4_k_m": "fits 4096"])
        // 1 GiB: 1.5B and 1.7B are hopeless (need 1.77e9 and 2.11e9 vs 1.5 x 1.07e9).
        #expect(state(gib) == ["qwen2.5-0.5b-instruct-q4_k_m": "grey", "qwen2.5-1.5b-instruct-q4_k_m": "hidden", "qwen3-1.7b-q4_k_m": "hidden"])
    }
}

/// Counts loads and records the window limit the gate set.
final class GateSpyRuntime: BuiltInRuntime, @unchecked Sendable {
    private let lock = NSLock()
    private var _loads = 0
    private var _limit: Int?
    var loads: Int { lock.withLock { _loads } }
    var limit: Int? { lock.withLock { _limit } }
    func load(modelAt url: URL) async throws -> any LoadedModel {
        lock.withLock { _loads += 1; _limit = BuiltInLoad.contextTokensLimit }
        throw BuiltInError.cancelled   // stop here: no model is needed to see what the gate did
    }
}

@Suite struct MemoryGateTests {
    let url = URL(fileURLWithPath: "/tmp/qwen2.5-coder-1.5b-instruct-q4_k_m.gguf")

    func run(available: Int64) async -> (spy: GateSpyRuntime, error: BuiltInError?) {
        let spy = GateSpyRuntime()
        let gate = MemoryGatedRuntime(spy, measure: { DeviceMemoryBudget(availableBytes: available) })
        do { _ = try await gate.load(modelAt: url); return (spy, nil) }
        catch { return (spy, error as? BuiltInError) }
    }

    @Test func fitsAtEightKLoadsWithEightK() async {
        let r = await run(available: 2_518_763_608)
        #expect(r.spy.loads == 1 && r.spy.limit == 8192)
    }

    @Test func fitsOnlyAtFourKLoadsWithFourK() async {
        let r = await run(available: 2_518_763_607)
        #expect(r.spy.loads == 1 && r.spy.limit == 4096)
        let r2 = await run(available: 2_362_176_256)
        #expect(r2.spy.loads == 1 && r2.spy.limit == 4096)
    }

    @Test func doesNotFitRefusesWithAMessageAndNeverLoads() async {
        let r = await run(available: 2_362_176_255)
        #expect(r.spy.loads == 0)
        #expect(r.error == .loadFailed("Not enough memory for Qwen2.5 Coder 1.5B: it needs about 1.7 GB and Owlink can use about 1.6 GB right now. Close other apps or pick a smaller model."))
        let r2 = await run(available: 0)
        #expect(r2.spy.loads == 0)
        #expect(r2.error == .loadFailed("Not enough memory for Qwen2.5 Coder 1.5B: it needs about 1.7 GB and Owlink can use about 0.0 GB right now. Close other apps or pick a smaller model."))
    }

    @Test func aFileOutsideTheCatalogIsLeftToTheInnerRuntime() async {
        let spy = GateSpyRuntime()
        let gate = MemoryGatedRuntime(spy, measure: { DeviceMemoryBudget(availableBytes: 0) })
        _ = try? await gate.load(modelAt: URL(fileURLWithPath: "/tmp/other.gguf"))
        #expect(spy.loads == 1 && spy.limit == nil)
    }

    @Test func windowFollowsTheBudgetOnIOSAndStaysHalfOfRAMOnTheMac() throws {
        let m = try #require(ModelCatalog.bundled()?.model(id: "qwen2.5-coder-1.5b-instruct-q4_k_m"))
        #expect(m.contextTokens(budget: DeviceMemoryBudget(availableBytes: 2_518_763_608)) == 8192)
        #expect(m.contextTokens(budget: DeviceMemoryBudget(availableBytes: 2_518_763_607)) == 4096)
        #expect(m.contextTokens(budget: DeviceMemoryBudget(availableBytes: 0)) == 4096)
        #if !os(iOS)
        // Mac: unchanged, from half of physical memory (16 GB: the 16K step; 2 GB: the floor).
        #expect(m.contextTokens(physicalMemory: 16 << 30) == 16_384)
        #expect(m.contextTokens(physicalMemory: 2 << 30) == 4_096)
        #endif
    }
}
