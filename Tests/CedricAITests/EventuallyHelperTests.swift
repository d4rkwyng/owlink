import Testing

struct EventuallyHelperTests {
    /// A cond that takes 100 ms per call, in a 0.5 s window. The deadline is
    /// wall time, so the window ends the wait after about 5 calls; a helper
    /// that counts polls instead of reading the clock would call it about
    /// 100 times. Load can only lower the count, so the bound is not flaky.
    @Test(.timeLimit(.minutes(1))) func eventuallyTimesOutWithSlowPolls() async {
        let calls = Box(0)
        let result = await eventually(seconds: 0.5, record: false) {
            calls.mutate { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(100))
            return false
        }
        #expect(!result)
        #expect(calls.value <= 7, "cond was called \(calls.value) times in a 0.5 s window of 100 ms calls")
    }

    @Test(.timeLimit(.minutes(1))) func eventuallyReturnsPromptlyWhenFlagIsSet() async {
        let ready = Box(false)
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            ready.mutate { $0 = true }
        }
        let result = await eventually { ready.value }
        #expect(result)
    }
}
