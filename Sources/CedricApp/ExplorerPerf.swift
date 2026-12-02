import AppKit
import CedricCore
import Darwin

/// CEDRIC_CHECK=explorerperf (speed pillar, 0.6.4): the folder sidebar on
/// a big folder, CEDRIC_EXPLORER_FOLDER (a ~50,000-file fixture made
/// outside the repository). Prints `explorerperf: metric name=value`:
///
///   open_ms        File › Open Folder to the root's rows in the outline
///   expand_ms      every top-level folder expanded and listed
///   rss_*_mb       the process's memory footprint (phys_footprint)
///   filter_*_ms    keystroke to rows shown, per typed key (0.6.4 only)
///
/// The timing and memory part uses only API that main has too, so the
/// same file measures both sides; the filter part is between the
/// FILTER-BEGIN / FILTER-END markers.
@MainActor
extension DevChecks {
    static func explorerPerfCheck(_ name: String, _ app: AppDelegate) -> Bool {
        guard name == "explorerperf" else { return false }
        guard let path = DevEnvironment.values["CEDRIC_EXPLORER_FOLDER"] else {
            print("explorerperf: set CEDRIC_EXPLORER_FOLDER"); exit(2)
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func metric(_ n: String, _ v: Double) { print(String(format: "explorerperf: metric %@=%.1f", n, v)); fflush(stdout) }
        var t0 = 0.0
        var s: FolderSidebar { FolderSidebar.shared! }
        var tops: [FolderNode] = []
        var steps: [Step] = [
            sync {
                if app.tabs.isEmpty { app.newTab(nil) }
                metric("rss_idle_mb", footprintMB())
                t0 = now()
                app.openFolder(folder)
            },
            { next in
                @MainActor func poll() {
                    if let f = FolderSidebar.shared, f.root.isLoaded, f.outline.numberOfRows > 0 {
                        f.outline.displayIfNeeded()
                        metric("open_ms", (now() - t0) * 1000)
                        next(); return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) { MainActor.assumeIsolated { poll() } }
                }
                poll()
            },
            sync {
                tops = (s.root.children ?? []).filter(\.isDirectory)
                t0 = now()
                for n in tops { s.outline.expandItem(n) }
            },
            { next in
                @MainActor func poll() {
                    if tops.allSatisfy({ $0.isLoaded && !$0.isLoading }) {
                        s.outline.displayIfNeeded()
                        metric("expand_ms", (now() - t0) * 1000)
                        metric("rows", Double(s.outline.numberOfRows))
                        metric("rss_open_mb", footprintMB())
                        next(); return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) { MainActor.assumeIsolated { poll() } }
                }
                poll()
            },
        ]
        // FILTER-BEGIN
        var times: [String: [Double]] = [:]
        func typeQuery(_ label: String, _ q: String) -> [Step] {
            var out: [Step] = [sync { s.clearFilter(); s.focusFilter() }]
            for i in q.indices {
                let typed = String(q[...i])
                out.append { next in
                    var done = false
                    s.onFiltered = { done = true }
                    s.filterField.stringValue = typed
                    s.filterChanged(nil)
                    @MainActor func poll() {
                        if done {
                            s.outline.displayIfNeeded()
                            times[label, default: []].append(s.lastFilterMs)
                            times[label + "_main", default: []].append(s.lastFilterMainMs)
                            times[label + "_work", default: []].append(s.lastFilterWorkMs)
                            next(); return
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) { MainActor.assumeIsolated { poll() } }
                    }
                    poll()
                }
            }
            return out
        }
        steps += typeQuery("first", "x")  // the first keystroke reads the folder
        steps += typeQuery("narrow", "file_42")
        steps += typeQuery("broad", "s")
        steps += typeQuery("none", "zqzqzq")
        steps += typeQuery("again", "file_42")
        steps.append(sync {
            for (k, v) in times.sorted(by: { $0.key < $1.key }) {
                let sorted = v.sorted()
                metric("filter_\(k)_median_ms", sorted[sorted.count / 2])
                metric("filter_\(k)_max_ms", sorted.last ?? 0)
            }
            metric("rss_filter_mb", footprintMB())
            s.clearFilter()
        })
        // FILTER-END
        steps.append(sync { expect(true, "explorerperf ran") })
        run(steps, gap: 0.3)
        return true
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}
