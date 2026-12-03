import AppKit
import CedricCore

/// CEDRIC_CHECK=filewatchperf (0.6.5, speed pillar; not in tools-check's default
/// list: it is an A/B measurement, run by hand on a quiet host against a baseline
/// build with this same file). Opens 10 tabs, one of them a 27 MB log, and prints
/// the time to open (all, and the log), the median time of a keystroke in the
/// front tab, and the process's CPU over 30 s idle. Uses no file-watch API, so
/// it builds against trees with and without the watch.
@MainActor
extension DevChecks {
    static func fileWatchPerfCheck(_ app: AppDelegate) {
        var log = ""
        log.reserveCapacity(30_000_000)
        for i in 0..<420_000 { log += "2026-12-02T07:00:00Z INFO worker-\(i % 32) request id=\(i) status=200\n" }
        let bigURL = write("fwperf/big.log", log)
        let smalls = (0..<9).map { write("fwperf/small-\($0).txt", String(repeating: "line of text number \($0)\n", count: 400)) }
        func cpu() -> Double {
            var ru = rusage(); getrusage(RUSAGE_SELF, &ru)
            func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
            return s(ru.ru_utime) + s(ru.ru_stime)
        }
        var tabs: [EditorWindowController] = []
        var openAll = 0.0, openLog = 0.0
        var keys: [Double] = []
        var idleStart = 0.0
        var steps: [(@escaping () -> Void) -> Void] = []
        steps.append(sync {
            let t0 = Date()
            let t1 = Date()
            if let t = app.open(bigURL) { tabs.append(t) }
            openLog = Date().timeIntervalSince(t1) * 1000
            for u in smalls { if let t = app.open(u) { tabs.append(t) } }
            openAll = Date().timeIntervalSince(t0) * 1000
            for t in tabs { sized(t) }
        })
        steps.append(sync { if let t = tabs.last { focus(t) } })
        steps.append(sync {
            for _ in 0..<200 {
                let s = Date()
                type("a")
                keys.append(Date().timeIntervalSince(s) * 1000)
            }
        })
        steps.append(sync { idleStart = cpu() })
        steps.append({ next in DispatchQueue.main.asyncAfter(deadline: .now() + 30) { next() } })
        steps.append(sync {
            let idle = (cpu() - idleStart) / 30 * 100
            let med = keys.sorted()[keys.count / 2]
            print(String(format: "check: fwperf open_all_ms %.1f open_log_ms %.1f key_median_ms %.3f idle_cpu_pct %.3f tabs %d", openAll, openLog, med, idle, tabs.count))
        })
        run(steps)
    }
}
