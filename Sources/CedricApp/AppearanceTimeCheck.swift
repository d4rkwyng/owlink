import AppKit
import CedricCore

/// CEDRIC_CHECK=appearancetime (0.6.5, speed pillar; not in the default
/// tools-check set): how long a Light/Dark flip takes with ten tabs
/// including a large log in the background, and how long selecting that
/// log takes afterwards. Median of CEDRIC_REPS (default 7) rounds, printed
/// as `check: time` lines. Uses only API that main has, so the same file
/// measures a baseline build. CEDRIC_APPEARANCE_LOG: a log file to use.
@MainActor
extension DevChecks {
    static func appearanceTimeCheck(_ app: AppDelegate) {
        let reps = Int(DevEnvironment.values["CEDRIC_REPS"] ?? "") ?? 7
        Settings.shared.themeOverride = .light
        let logURL: URL
        if let path = DevEnvironment.values["CEDRIC_APPEARANCE_LOG"] {
            logURL = URL(fileURLWithPath: path)
        } else {
            var log = ""
            log.reserveCapacity(30_000_000)
            for i in 0..<420_000 { log += "2026-12-02T07:00:00Z INFO worker-\(i % 32) request id=\(i) status=200\n" }
            logURL = write("big.log", log)
        }
        let body = (0..<400).map { "let value\($0) = \"text\" // note \($0)" }.joined(separator: "\n") + "\n"
        let front = app.open(write("front.swift", body))!
        let big = app.open(logURL)!
        let rest = (0..<8).map { app.open(write("tab\($0).swift", body))! }
        let all = [front, big] + rest
        for t in all { sized(t) }
        var flips: [Double] = [], switches: [Double] = [], backs: [Double] = []
        func select(_ t: EditorWindowController) {
            if let w = t.window, let g = w.tabGroup { g.selectedWindow = w }
            focus(t)
        }
        func settle() { for t in all { t.window?.displayIfNeeded() } }
        func median(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
        var round = 0
        var dark = true
        func oneRound(_ next: @escaping () -> Void) {
            select(front); settle()
            let t0 = DevHooks.now()
            Settings.shared.themeOverride = dark ? .dark : .light
            NotificationCenter.default.post(name: .cedricAppearanceChanged, object: nil)
            settle()
            let t1 = DevHooks.now()
            select(big); big.window?.displayIfNeeded()
            let t2 = DevHooks.now()
            select(front); front.window?.displayIfNeeded()
            let t3 = DevHooks.now()
            dark.toggle()
            if round > 0 { flips.append(t1 - t0); switches.append(t2 - t1); backs.append(t3 - t2) }  // round 0 warms up
            round += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if round <= reps { oneRound(next) } else { next() }
            }
        }
        run([{ next in
            select(front); settle()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { oneRound(next) }
        }, sync {
            let ms = { (a: [Double]) in String(format: "%.1f", median(a) * 1000) }
            print("check: time flip(10 tabs) median \(ms(flips)) ms, select log median \(ms(switches)) ms, select back median \(ms(backs)) ms, flip+select \(ms(zip(flips, switches).map(+))) ms, n=\(flips.count)")
            print("check: time flips \(flips.map { String(format: "%.0f", $0 * 1000) }) selects \(switches.map { String(format: "%.0f", $0 * 1000) })")
            expect(true, "timed")
        }])
    }
}
