import Testing
@testable import CedricAI

@Suite struct ModelDownloadStateTests {
    /// astra-724: VoiceOver hears that a download ended, once, and not when an installed model is only shown.
    @Test func aDownloadEndsOnce() {
        let running = ModelDownloadState.downloading(received: 1, total: 2)
        #expect(ModelDownloadState.installed.ends(.verifying) && ModelDownloadState.installed.ends(running))
        #expect(!ModelDownloadState.installed.ends(.installed) && !ModelDownloadState.installed.ends(.notDownloaded))
        #expect(!ModelDownloadState.verifying.ends(running) && !ModelDownloadState.paused(received: 1, total: 2).ends(running))
        #expect(!ModelDownloadState.notDownloaded.ends(running))
    }
}
