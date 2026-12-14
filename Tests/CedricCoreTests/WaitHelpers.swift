import Foundation
import Testing

/// Completion waits for the semaphore-based tests (flake-22/23). Both wait up to `timeout` (10 s by default,
/// because a loaded CI runner stalled 2 s and 3 s waits) and record an issue with the observed values when
/// the wait runs out. Use them only for waits that guard completion; a wait that proves something did NOT
/// happen keeps its own short fixed window.
enum Waits {
    /// Waits for `sem`; on timeout records "<what> timed out after N s: <observed>" and returns false.
    @discardableResult
    static func signal(_ sem: DispatchSemaphore, _ what: String, timeout: TimeInterval = 10,
                       observed: () -> String = { "" },
                       fileID: String = #fileID, line: Int = #line) -> Bool {
        if sem.wait(timeout: .now() + timeout) == .success { return true }
        Issue.record("\(what) timed out after \(Int(timeout)) s: \(observed()) [\(fileID):\(line)]")
        return false
    }

    /// Polls `cond` every 20 ms (blocking the thread) until it holds or `timeout` passes; on timeout records an issue.
    @discardableResult
    static func poll(_ what: String, timeout: TimeInterval = 10, observed: () -> String = { "" },
                     fileID: String = #fileID, line: Int = #line, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { Thread.sleep(forTimeInterval: 0.02) }
        if cond() { return true }
        Issue.record("\(what) timed out after \(Int(timeout)) s: \(observed()) [\(fileID):\(line)]")
        return false
    }
}
