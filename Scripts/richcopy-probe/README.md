# richcopy-probe

Runtime proof for Copy as Rich Text (scrub-callers-01): the system HTML importer fetched remote resources
that `HTMLScrub` missed (macOS 15.7.7 and iOS 27.2). This package runs `RichCopyHTML` (Sources/CedricCore) and
then the product's importer call against a counting 127.0.0.1 server.

- Controls (raw `<img src>`, inline `style` url(), `@import`, importer given raw markup) must each fetch at least once
  (a control that does not fetch means the run proves nothing; macOS 26.6.2's importer does not fetch at all).
- Every one of the 296 inputs in `Tests/Fixtures/richcopy/` (evil.test rewritten to the server), as HTML and as
  Markdown, plus `file:` rows naming a host, must give 0 requests. Any request outside the controls fails the run.
- Why a script package, not a test target of the app package: the iOS importer only runs inside a simulator app
  and the Mac one needs a GUI-session process (a tart VM, never the host); the app's Package.swift stays untouched.

Mac (build on the host with SwiftPM, run in a VM): `swift build --package-path Scripts/richcopy-probe`, push
`.build/debug/probe-mac` and the two fixture files to the VM, then `./probe-mac <dir-with-fixtures> out.json`.
Exit 0 and `PROBE PASS` on success.

iOS: `xcodebuild test -scheme Probe -destination 'platform=iOS Simulator,id=<udid>' -derivedDataPath <dd>` in this
directory; `PROBE_OUT` names the JSON report, `PROBE_FIXTURES` the fixtures (default: the repo's).
