import Foundation
import Testing
@testable import CedricAI

/// The three small models added for iOS, with literal values from the
/// Hugging Face API (size and LFS sha256) and the files hashed locally.
@Suite struct IOSModelTierCatalogTests {
    let catalog = ModelCatalog.bundled(includingIOSOnly: true)!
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

    private final class Loaded: LoadedModel, @unchecked Sendable {
        func generate(_ request: GenerationRequest) async throws -> GenerationResult { throw BuiltInError.cancelled }
        func unload() {}
    }
    private struct LoadingRuntime: BuiltInRuntime {
        func load(modelAt url: URL) async throws -> any LoadedModel { Loaded() }
    }

    /// astra-63: a model loaded with 4K was asked questions sized for its usual window, and refused them.
    @Test func questionsAreSizedForTheWindowTheModelWasLoadedWith() async throws {
        let m = try #require(ModelCatalog.bundled()?.model(id: "qwen2.5-coder-1.5b-instruct-q4_k_m"))
        // A path of its own: the windows are kept by file.
        let url = URL(fileURLWithPath: "/tmp/\(UUID().uuidString)/\(m.fileName)")
        let engine = BuiltInChatEngine(model: m, path: url)
        let usual = engine.contextBudget
        let small = ContextWindow.budgetUnits(contextTokens: 4096)
        try #require(usual > small, "this machine's usual window is more than 4K")
        do {
            let loaded = try await MemoryGatedRuntime(LoadingRuntime(), measure: { DeviceMemoryBudget(availableBytes: 2_518_763_607) })
                .load(modelAt: url)
            #expect(engine.contextBudget == small)
            withExtendedLifetime(loaded) {}
        }
        #expect(engine.contextBudget == usual, "out of memory: the usual one again")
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
        // Given physical memory, the share-of-RAM rule applies on every platform (16 GB: the 16K step; 2 GB: the floor).
        #expect(m.contextTokens(physicalMemory: 16 << 30) == 16_384)
        #expect(m.contextTokens(physicalMemory: 2 << 30) == 4_096)
    }
}

@Suite struct IOSOnlyAndUnknownMemoryTests {
    let full = ModelCatalog.bundled(includingIOSOnly: true)!
    static let allEight = ["qwen3-4b-instruct-2507-q4_k_m", "qwen2.5-coder-3b-instruct-q4_k_m", "qwen2.5-coder-1.5b-instruct-q4_k_m",
                           "qwen2.5-coder-7b-instruct-q4_k_m", "qwen3-4b-q4_k_m",
                           "qwen2.5-0.5b-instruct-q4_k_m", "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m"]
    static let mac = Array(allEight.prefix(5))

    @Test func theMacCatalogAndOfferHaveFiveModelsNoneIOSOnly() {
        #expect(ModelCatalog.bundled(includingIOSOnly: false)!.models.map(\.id) == Self.mac)
        #expect(full.offered(on: .mac).map(\.id) == Self.mac)
        #expect(full.offers(on: .mac, budget: DeviceMemoryBudget(availableBytes: 0)).map(\.id) == Self.mac)
    }

    @Test func theFileHasEightAndExactlyTheThreeNewOnesAreIOSOnly() {
        #expect(full.models.map(\.id) == Self.allEight)
        #expect(full.models.filter { $0.iOSOnly == true }.map(\.id) == Array(Self.allEight.suffix(3)))
        #expect(full.defaultModel?.id == "qwen3-4b-instruct-2507-q4_k_m")
    }

    @Test func bundledFollowsThePlatform() {
        #if os(iOS)
        #expect(ModelCatalog.bundled()!.models.map(\.id) == Self.allEight)
        #else
        #expect(ModelCatalog.bundled()!.models.map(\.id) == Self.mac)
        #endif
    }

    @Test func kvGuessIsFortyKOnMacAndSeventyKOnIOS() throws {
        #expect(ContextWindow.kvGuessBytesPerBillion(ios: false) == 40_960)
        #expect(ContextWindow.kvGuessBytesPerBillion(ios: true) == 70_000)
        var m = try #require(full.model(id: "qwen3-1.7b-q4_k_m"))
        m.kvBytesPerToken = nil; m.parametersB = 2.0
        #if os(iOS)
        #expect(m.kvCacheBytesPerToken == 140_000)
        #else
        #expect(m.kvCacheBytesPerToken == 81_920)
        #endif
    }

    @Test func aZeroReadingOnADeviceIsUnknownAndOnTheSimulatorIs45PercentOfPhysical() {
        let device = DeviceMemoryBudget.budget(reading: 0, physicalMemory: 8 << 30, isSimulator: false)
        #expect(device == .unknown && device.isUnknown && device.footerLine == "Owlink can't tell how much memory this device allows, so only the smallest model is offered.")
        let sim = DeviceMemoryBudget.budget(reading: 0, physicalMemory: 4 << 30, isSimulator: true)
        #expect(sim.availableBytes == 1_932_735_283 && !sim.isUnknown)
        // Capped at 6 GB, so a Mac's 8 GB or 64 GB is treated as a 6 GB phone.
        #expect(DeviceMemoryBudget.budget(reading: 0, physicalMemory: 8 << 30, isSimulator: true).availableBytes == 2_899_102_924)
        #expect(DeviceMemoryBudget.budget(reading: 0, physicalMemory: 64 << 30, isSimulator: true).availableBytes == 2_899_102_924)
        // A real reading always wins.
        #expect(DeviceMemoryBudget.budget(reading: 5_000_000_000, physicalMemory: 8 << 30, isSimulator: false).availableBytes == 5_000_000_000)
        #expect(DeviceMemoryBudget.budget(reading: 5_000_000_000, physicalMemory: 8 << 30, isSimulator: true).availableBytes == 5_000_000_000)
    }

    @Test func unknownOffersOnlyTheSmallestAndGreysOrHidesTheRest() {
        let offers = full.offers(on: .iPhone, budget: .unknown)
        #expect(offers.map(\.id) == ["qwen2.5-0.5b-instruct-q4_k_m", "qwen2.5-coder-1.5b-instruct-q4_k_m",
                                     "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m"])
        #expect(offers.map(\.isGreyed) == [false, true, true, true])
        #expect(offers[0].windowLabel == "4K window")
        #expect(offers[1].reason == "Needs about 1.7 GB; this device did not report its memory limit, so only the smallest model is offered.")
        #expect(full.recommended(on: .iPhone, budget: .unknown)?.id == "qwen2.5-0.5b-instruct-q4_k_m")
    }

    @Test func unknownLoadDecisionAllowsTheSmallestAndRefusesLargerWithAMessage() throws {
        let small = try #require(full.model(id: "qwen2.5-0.5b-instruct-q4_k_m"))
        let big = try #require(full.model(id: "qwen2.5-coder-1.5b-instruct-q4_k_m"))
        #expect(DeviceMemoryBudget.loadDecision(for: small, current: .unknown) == .load(contextTokens: 4096))
        #expect(DeviceMemoryBudget.loadDecision(for: big, current: .unknown)
                == .refuse("This device did not report how much memory Owlink may use, so only the smallest model can load. Qwen2.5 Coder 1.5B needs about 1.7 GB. Pick Qwen2.5 0.5B."))
    }

    @Test func theGateWithAnUnknownReadingLoadsTheSmallestAndNeverLoadsALargerOne() async {
        func run(_ file: String) async -> (GateSpyRuntime, BuiltInError?) {
            let spy = GateSpyRuntime()
            let gate = MemoryGatedRuntime(spy, measure: { .unknown })
            do { _ = try await gate.load(modelAt: URL(fileURLWithPath: "/tmp/" + file)); return (spy, nil) }
            catch { return (spy, error as? BuiltInError) }
        }
        let small = await run("qwen2.5-0.5b-instruct-q4_k_m.gguf")
        #expect(small.0.loads == 1 && small.0.limit == 4096)
        let big = await run("Qwen3-4B-Q4_K_M.gguf")
        #expect(big.0.loads == 0)
        #expect(big.1 == .loadFailed("This device did not report how much memory Owlink may use, so only the smallest model can load. Qwen3 4B needs about 3.4 GB. Pick Qwen2.5 0.5B."))
    }
}

@Suite struct FooterAndDownloadTests {
    let full = ModelCatalog.bundled(includingIOSOnly: true)!
    let gib: Int64 = 1_073_741_824

    @Test func theFooterQuotesTheUsableFigureTheRowsQuote() {
        // 2 GiB reading: 1.5 GiB usable, the same "1.5" the greyed rows say.
        let b = DeviceMemoryBudget(availableBytes: 2 * gib)
        #expect(b.footerLine == "Owlink can use about 1.5 GB for a model on this device.")
        let greyed = full.offers(on: .iPhone, budget: b).first { $0.isGreyed }
        #expect(greyed?.reason?.contains("this device allows about 1.5 GB for Owlink.") == true)
        #expect(DeviceMemoryBudget(availableBytes: 6 * gib).footerLine == "Owlink can use about 4.5 GB for a model on this device.")
    }

    @Test func theRecommendedRowsDownloadIsEnabledOnADeviceAndDisabledOnTheSimulator() throws {
        let b = DeviceMemoryBudget(availableBytes: 2 * gib)
        let id = try #require(full.recommended(on: .iPhone, budget: b)?.id)
        #expect(id == "qwen2.5-0.5b-instruct-q4_k_m")
        let offer = try #require(full.offers(on: .iPhone, budget: b).first { $0.id == id })
        #expect(offer.downloadButton(runtimeAvailable: true) == .enabled)    // a device: BuiltInPlatform.runtime is set
        #expect(offer.downloadButton(runtimeAvailable: false) == .disabled)  // the Simulator: no runtime, as in the screenshot
    }

    @Test func aGreyedRowHasNoDownloadWhateverTheRuntime() {
        let b = DeviceMemoryBudget(availableBytes: 2 * gib)
        let greyed = full.offers(on: .iPhone, budget: b).filter(\.isGreyed)
        #expect(greyed.map(\.id) == ["qwen2.5-coder-1.5b-instruct-q4_k_m", "qwen2.5-1.5b-instruct-q4_k_m", "qwen3-1.7b-q4_k_m"])
        for o in greyed {
            #expect(o.downloadButton(runtimeAvailable: true) == .none)
            #expect(o.downloadButton(runtimeAvailable: false) == .none)
        }
    }
}
