import Foundation
#if os(iOS)
import os
#endif

/// What an iPhone or iPad lets Owlink use for a model, and which catalog
/// models fit. iOS kills an app that passes its per-app limit (jetsam), and
/// that limit depends on the device, the OS version and the entitlement, so
/// nothing here is a table of devices: `availableBytes` is measured
/// (`os_proc_available_memory()`) or injected by a test.
///
/// The rule: a model runs when weights + KV cache + overhead fit in 75% of
/// the available bytes (the other 25% is the editor, Metal driver spikes
/// and iPadOS 26.4's gap between the reported and the real limit). It runs
/// with an 8K window if that fits, else 4K. A model that does not fit at 4K
/// is shown greyed with what it needs; one that needs more than 1.5 times
/// the available bytes at 4K is left out of the list as noise.
public struct DeviceMemoryBudget: Equatable, Sendable {
    /// Bytes the app may still allocate, measured with no model resident.
    public let availableBytes: Int64
    /// True when the device did not report a limit (`os_proc_available_memory()`
    /// returned 0 on a real device). `availableBytes` is then only the
    /// assumption that lets the smallest model, and nothing larger, run.
    public let isUnknown: Bool

    public init(availableBytes: Int64, isUnknown: Bool = false) {
        self.availableBytes = max(0, availableBytes); self.isUnknown = isUnknown
    }

    /// What an unknown limit is treated as: enough for Qwen2.5 0.5B at a
    /// 4K window (needs 1_438_136_792 bytes available), not for anything larger.
    public static let unknown = DeviceMemoryBudget(availableBytes: 1_500_000_000, isUnknown: true)

    /// 75% of `availableBytes`: what weights, KV and overhead may take.
    public var usableBytes: Int64 { availableBytes / 4 * 3 }

    /// llama.cpp's compute buffers besides the KV cache (`ContextWindow`).
    public static let overheadBytes = ContextWindow.builtInOverheadBytes

    /// n_ctx steps tried, largest first; the last is the floor.
    public static let contextSteps: [Int] = [8_192, 4_096]

    /// weights + f16 KV cache for `contextTokens` + overhead.
    public static func bytesNeeded(for model: BuiltInModel, contextTokens: Int) -> Int64 {
        model.sizeBytes + model.kvCacheBytesPerToken * Int64(contextTokens) + overheadBytes
    }

    public enum Fit: Equatable, Sendable {
        /// Runs; `contextTokens` is the window it gets (nil on a Mac).
        case fits(contextTokens: Int?)
        /// Does not fit at 4K: greyed, with the bytes it needs at 4K.
        case needsMore(needBytes: Int64)
        /// Needs more than 1.5 times the available bytes at 4K: not listed.
        case hidden
    }

    public func fit(for model: BuiltInModel) -> Fit {
        for steps in Self.contextSteps where Self.bytesNeeded(for: model, contextTokens: steps) <= usableBytes {
            return .fits(contextTokens: steps)
        }
        let floorNeed = Self.bytesNeeded(for: model, contextTokens: Self.contextSteps.last!)
        // floorNeed > 1.5 x available, in integers.
        return floorNeed * 2 > availableBytes * 3 ? .hidden : .needsMore(needBytes: floorNeed)
    }

    /// "1.8" for 1.8 GiB, rounded up (a need must never read lower than it is).
    static func gbUp(_ bytes: Int64) -> String { String(format: "%.1f", (Double(bytes) / 1_073_741_824 * 10).rounded(.up) / 10) }
    /// Rounded down (an allowance must never read higher than it is).
    static func gbDown(_ bytes: Int64) -> String { String(format: "%.1f", (Double(bytes) / 1_073_741_824 * 10).rounded(.down) / 10) }

    public enum LoadDecision: Equatable, Sendable {
        /// Load with at most this window.
        case load(contextTokens: Int)
        /// Do not load; the message is for the user.
        case refuse(String)
    }

    /// Right before a load, with `current` re-measured: the window that
    /// fits now (8K, else 4K), or a refusal.
    public static func loadDecision(for model: BuiltInModel, current: DeviceMemoryBudget) -> LoadDecision {
        if case .fits(let n?) = current.fit(for: model) { return .load(contextTokens: n) }
        let need = bytesNeeded(for: model, contextTokens: contextSteps.last!)
        if current.isUnknown {
            return .refuse("This device did not report how much memory Owlink may use, so only the smallest model can load. \(model.name) needs about \(gbUp(need)) GB. Pick Qwen2.5 0.5B.")
        }
        return .refuse(String(localized: "Not enough memory for \(model.name): it needs about \(gbUp(need)) GB and Owlink can use about \(gbDown(current.usableBytes)) GB right now. Close other apps or pick a smaller model."))
    }

    /// The greyed row's reason.
    public func reason(needBytes: Int64) -> String {
        if isUnknown {
            return String(localized: "Needs about \(Self.gbUp(needBytes)) GB; this device did not report its memory limit, so only the smallest model is offered.")
        }
        return String(localized: "Needs about \(Self.gbUp(needBytes)) GB; this device allows about \(Self.gbDown(usableBytes)) GB for Owlink.")
    }

    /// The Settings footer's sentence: the same usable figure the greyed rows
    /// quote ("this device allows about 1.5 GB"), not the raw reading.
    public var footerLine: String {
        if isUnknown { return String(localized: "Owlink can't tell how much memory this device allows, so only the smallest model is offered.") }
        return String(localized: "Owlink can use about \(Self.gbDown(usableBytes)) GB for a model on this device.")
    }

    /// A conservative share of physical memory, for the Simulator only (it
    /// reports 0). 4 GB gives 1.8 GB, 6 GB 2.7 GB, 8 GB 3.6 GB.
    static func fallback(physicalMemory: UInt64) -> DeviceMemoryBudget {
        DeviceMemoryBudget(availableBytes: Int64(Double(physicalMemory) * 0.45))
    }

    /// True when compiled for the iOS Simulator.
    public static var runningInSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// The budget for one `os_proc_available_memory()` reading. A reading
    /// above 0 is the budget. A 0 on a device means unknown: the smallest
    /// model only. A 0 on the Simulator (it always reports 0) uses 45% of
    /// physical memory, treating the Simulator as a phone of at most 6 GB.
    public static func budget(reading: Int64, physicalMemory: UInt64, isSimulator: Bool) -> DeviceMemoryBudget {
        if reading > 0 { return DeviceMemoryBudget(availableBytes: reading) }
        if isSimulator { return fallback(physicalMemory: min(physicalMemory, 6 << 30)) }
        return .unknown
    }

    /// Measured now, so a resident model is already subtracted.
    public static func measuredNow(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> DeviceMemoryBudget {
        #if os(iOS)
        #if DEBUG
        // Screenshots and tests on the Simulator: -OwlinkAvailableMemoryMB 2048.
        let override = UserDefaults.standard.integer(forKey: "OwlinkAvailableMemoryMB")
        if override > 0 { return DeviceMemoryBudget(availableBytes: Int64(override) * 1_048_576) }
        #endif
        return budget(reading: Int64(os_proc_available_memory()), physicalMemory: physicalMemory, isSimulator: runningInSimulator)
        #else
        return .unknown   // a Mac does not use this budget
        #endif
    }

    /// Sampled once, the first time it is read: call it at launch, before
    /// any model is resident, and it stays the cold figure the picker uses.
    public static let coldLaunch = measuredNow()
}

/// One row of the iOS model list.
public struct ModelOffer: Equatable, Identifiable, Sendable {
    public let model: BuiltInModel
    public let fit: DeviceMemoryBudget.Fit
    public let reason: String?
    public var id: String { model.id }
    public var isGreyed: Bool { if case .needsMore = fit { return true }; return false }

    public enum DownloadButton: Equatable, Sendable {
        /// No button: the model can never load here.
        case none
        /// Shown but disabled: the model fits, but this build has no model runtime (the Simulator).
        case disabled
        case enabled
    }

    /// The row's Download button. `runtimeAvailable` is `BuiltInPlatform.runtime != nil`.
    public func downloadButton(runtimeAvailable: Bool) -> DownloadButton {
        if isGreyed { return .none }
        return runtimeAvailable ? .enabled : .disabled
    }
    /// "8K window" / "4K window" for a model that runs.
    public var windowLabel: String? {
        if case .fits(let n?) = fit { return "\(n / 1024)K window" }
        return nil
    }
}

extension ModelCatalog {
    /// What the iOS model list shows: every commercially licensed model
    /// that is not hopeless on this device, the ones that run first, then
    /// the greyed ones. A Mac gets everything, none greyed.
    ///
    /// `installed` (ids of models already on disk) are always listed, so a
    /// model that is no longer offered (a non-commercial one, or one past
    /// the memory cut-off) keeps its row and its Delete control, greyed.
    public func offers(on device: Device, budget: DeviceMemoryBudget, installed: Set<String> = []) -> [ModelOffer] {
        if device == .mac { return models.filter { $0.iOSOnly != true }.map { ModelOffer(model: $0, fit: .fits(contextTokens: nil), reason: nil) } }
        var runs: [ModelOffer] = [], greyed: [ModelOffer] = []
        var kept: [ModelOffer] = []
        for m in models {
            let floorNeed = DeviceMemoryBudget.bytesNeeded(for: m, contextTokens: DeviceMemoryBudget.contextSteps.last!)
            if m.isNonCommercial {
                if installed.contains(m.id) {
                    kept.append(ModelOffer(model: m, fit: .needsMore(needBytes: floorNeed),
                                           reason: "Not offered on iPhone and iPad (non-commercial license). It stays installed until you delete it."))
                }
                continue
            }
            switch budget.fit(for: m) {
            case .fits(let n): runs.append(ModelOffer(model: m, fit: .fits(contextTokens: n), reason: nil))
            case .needsMore(let need): greyed.append(ModelOffer(model: m, fit: .needsMore(needBytes: need), reason: budget.reason(needBytes: need)))
            case .hidden:
                if installed.contains(m.id) {
                    kept.append(ModelOffer(model: m, fit: .needsMore(needBytes: floorNeed), reason: budget.reason(needBytes: floorNeed)))
                }
            }
        }
        return runs + greyed + kept
    }

    /// The model to suggest first on iOS: the catalog default if it runs,
    /// else the largest model that runs.
    public func recommended(on device: Device, budget: DeviceMemoryBudget) -> BuiltInModel? {
        let runs = offers(on: device, budget: budget).filter { !$0.isGreyed }.map(\.model)
        if let d = defaultModel, runs.contains(d) { return d }
        return runs.enumerated().max { ($0.element.parametersB, -$0.offset) < ($1.element.parametersB, -$1.offset) }?.element
    }
}

extension BuiltInLoad {
    /// The most n_ctx the load in progress may use, set by `MemoryGatedRuntime`.
    @TaskLocal public static var contextTokensLimit: Int?
}

/// The windows of the models `MemoryGatedRuntime` loaded, by file, while they are in memory. A model that got 4K
/// because memory was short was asked questions sized for 8K, and refused every one (astra-63).
enum BuiltInWindows {
    private struct Entry {
        weak var model: (any LoadedModel)?
        let tokens: Int
    }
    private static let entries = Locked<[String: Entry]>([:])

    static func loaded(_ model: any LoadedModel, at url: URL, tokens: Int) {
        entries.mutate { all in
            all = all.filter { $0.value.model != nil }
            all[url.path] = Entry(model: model, tokens: tokens)
        }
    }

    /// The window to size a question for: the one the model at `url` was loaded with, or, with nothing in memory,
    /// the one it would get now (`measure`, nil on a Mac), never more than its usual one.
    static func tokens(for model: BuiltInModel, at url: URL, measure: (() -> DeviceMemoryBudget)?) -> Int {
        let usual = model.contextTokens()
        let (mine, any) = entries.mutate { all in
            (all[url.path].flatMap { $0.model == nil ? nil : $0.tokens }, all.contains { $0.value.model != nil })
        }
        if let mine { return min(mine, usual) }
        // Another model in memory gives way first: a reading now would count it as taken.
        guard !any, let measure else { return usual }
        return min(usual, model.contextTokens(budget: measure()))
    }

    #if os(iOS)
    static let measure: (@Sendable () -> DeviceMemoryBudget)? = { DeviceMemoryBudget.measuredNow() }
    #else
    static let measure: (@Sendable () -> DeviceMemoryBudget)? = nil
    #endif
}

extension BuiltInModel {
    /// The window this model gets given `budget` (iOS): 8K, else 4K. When
    /// it fits at neither the floor is returned and the load is refused.
    public func contextTokens(budget: DeviceMemoryBudget) -> Int {
        if case .fits(let n?) = budget.fit(for: self) { return n }
        return DeviceMemoryBudget.contextSteps.last!
    }
}

/// iOS: re-reads the memory the app may still use right before every load
/// and checks it with the same `DeviceMemoryBudget` the model list uses. A
/// model that no longer fits is refused with a message (no crash); one that
/// fits only at 4K loads with a 4K window (`BuiltInLoad.contextTokensLimit`).
public struct MemoryGatedRuntime: BuiltInRuntime {
    private let inner: any BuiltInRuntime
    private let catalog: ModelCatalog?
    private let measure: @Sendable () -> DeviceMemoryBudget

    public init(_ inner: any BuiltInRuntime, catalog: ModelCatalog? = nil,
                measure: @escaping @Sendable () -> DeviceMemoryBudget = { DeviceMemoryBudget.measuredNow() }) {
        self.inner = inner; self.catalog = catalog; self.measure = measure
    }

    public func load(modelAt url: URL) async throws -> any LoadedModel {
        // A file that is not a catalog model is the inner runtime's to refuse.
        guard let model = (catalog ?? ModelCatalog.bundled(includingIOSOnly: true))?.models.first(where: { $0.fileName == url.lastPathComponent }) else {
            return try await inner.load(modelAt: url)
        }
        switch DeviceMemoryBudget.loadDecision(for: model, current: measure()) {
        case .refuse(let message): throw BuiltInError.loadFailed(message)
        case .load(let n):
            let loaded = try await BuiltInLoad.$contextTokensLimit.withValue(n) { try await inner.load(modelAt: url) }
            BuiltInWindows.loaded(loaded, at: url, tokens: n)
            return loaded
        }
    }
}
