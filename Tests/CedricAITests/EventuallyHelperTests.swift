import Testing

struct EventuallyHelperTests {
    @Test(.timeLimit(.minutes(1))) func eventuallyTimesOutWithSlowPolls() async {
        let clock = ContinuousClock()
        let start = clock.now
        let result = await eventually(seconds: 0.5, record: false) {
            try? await Task.sleep(for: .milliseconds(100))
            return false
        }
        let elapsed = start.duration(to: clock.now)
        #expect(!result)
        #expect(elapsed < .seconds(6))
    }

    @Test(.timeLimit(.minutes(1))) func eventuallyReturnsPromptlyWhenFlagIsSet() async {
        let ready = Box(false)
        let clock = ContinuousClock()
        let start = clock.now
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            ready.mutate { $0 = true }
        }
        let result = await eventually(seconds: 10) { ready.value }
        let elapsed = start.duration(to: clock.now)
        #expect(result)
        #expect(elapsed < .seconds(6))
    }
}
