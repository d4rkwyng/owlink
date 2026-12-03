#if DEBUG
import Foundation
import CedricAI
import CedricCore

/// The gate's screenshots only (`-OwlinkGateFakeAI` with a TestLaunch
/// launch, a debug build): Ask Cedric as it looks with Apple Intelligence
/// ready, whatever the simulator has. Without it the panel shows "No AI
/// engine is ready" on a simulator without Apple Intelligence, and the
/// gate's pixel diff changes with the simulator, not the app. The engine
/// is the scripted `FakeChatEngine` under the title the real one has; no
/// model runs and nothing is asked of one.
enum GateAI {
    static let argument = "-OwlinkGateFakeAI"

    static func isAsked(arguments: [String] = ProcessInfo.processInfo.arguments, enabled: Bool = TestLaunch.enabled) -> Bool {
        enabled && arguments.contains("-OwlinkOpen") && arguments.contains(argument)
    }

    struct Engine: OwlChatEngine {
        private let fake = FakeChatEngine(delay: 0)
        var title: String { "Apple Intelligence" }
        var scoreKey: String { fake.scoreKey }
        var contextBudget: Int { fake.contextBudget }
        func turn(_ messages: [OwlChatMessage], tools: [OwlToolSpec], toolbox: OwlToolbox?, maxTokens: Int,
                  onText: @escaping @Sendable (String) -> Void) async throws -> OwlTurn {
            try await fake.turn(messages, tools: tools, toolbox: toolbox, maxTokens: maxTokens, onText: onText)
        }
    }

    @MainActor static func pinIfAsked(_ model: AskCedricModel) {
        guard isAsked() else { return }
        var settings = AIStore.load()
        settings.enabled = true
        settings.backend = .apple
        model.settingsProvider = { settings }
        model.makeEngine = { _ in Engine() }
    }
}
#endif
