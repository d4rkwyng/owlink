#if os(macOS)
import Foundation
import AppKit
import ProbeKit
// usage: probe-mac <fixtures-dir> <out.json>   (exit 1 if any check fails)
let a = CommandLine.arguments
_ = NSApplication.shared
let r = runAll(fixtures: a[1])
try! r.json.write(toFile: a[2], atomically: true, encoding: .utf8)
print(r.summary)
exit(r.ok ? 0 : 1)
#endif
