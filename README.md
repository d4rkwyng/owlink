<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Owlink icon">
</p>

<h1 align="center">Owlink</h1>

<p align="center">
  A fast, simple, native text editor for the Mac.<br>
  With Cedric the owl as an optional helper that works offline by default.
</p>

Owlink is for quick work on files, in the spirit of Notepad++: open, edit,
close, and everything is still there next time. The editor is built with
AppKit and TextKit 2. The few parts that aren't Apple's or Owlink's own
(updates, the optional AI engine, diagrams and math in the preview) are
listed under [License](#license).

## Install

Download **`Owlink-<version>.dmg`** from
[Releases](https://github.com/d4rkwyng/owlink/releases), open it, and drag
Owlink onto Applications.

Or with [Homebrew](https://brew.sh):

```sh
brew trust --tap d4rkwyng/tap      # once: newer Homebrew asks you to trust a third-party tap
brew install --cask d4rkwyng/tap/owlink
```

Both ways, Owlink updates itself (Owlink › Check for Updates…). Opened
from anywhere else, it offers to move itself to Applications.

Needs macOS 14 or later, on Apple silicon or Intel.

## Features

- **Tabs that come back.** Quit without being asked to save; every tab,
  saved or not, is there on the next launch. ⇧⌘T reopens closed tabs.
- **Fast with big files.** A 10 MB JSON file opens and is colored in under
  0.1 s.
- **Syntax coloring** for Swift, Python, JavaScript, HTML, shell,
  PowerShell, C and more.
- **Live preview** for Markdown and HTML, side by side or in its own window.
- **CSV and TSV as a spreadsheet**: a sortable grid next to the text. Genetic
  variant files (`.vcf`) too.
- **Calendar and contact files**: `.ics` events by month and `.vcf` contacts as
  cards, next to the text.
- **Emails**: an `.eml` file shown as an email, next to the text, with nothing
  loaded from the internet.
- **PDFs, images, Office files, 3D models (STL, 3MF), audio and video** open in tabs too.
- **Zip files** list what's in them, and you choose what to extract.
- **Find and replace** with regular expressions, in a file or across a
  folder: Replace in Files previews every change and can undo it.
- **A folder sidebar** (⇧⌘O): the folder as a tree beside the text.
- **Multiple carets**: ⌥-drag a column, ⌘-click, ⌘D for the next match.
- **Git, lightly**: changed lines in the gutter, and Compare with Last
  Commit.
- **The `cedric` command** opens files from Terminal (`cedric notes.md:42`)
  and can be git's editor (`cedric -w`).
- **Cedric the owl** (off by default): one hint at a time, an offline
  check of scripts for risky commands, and Ask Cedric on a local model.
  Private and opt-in. Online AI is possible with your own key, but it's off
  by default and not recommended.

Everything else is in the [manual](docs/MANUAL.md).

## Documentation

- [Manual](docs/MANUAL.md): every feature, in detail.
- [Changelog](CHANGELOG.md): what each version added and fixed.
- Keyboard shortcuts: Help › Keyboard Shortcuts in the app lists them all.
- [Architecture](docs/architecture.md): how it is put together.

## Building from source

Needs Xcode 26 or its Command Line Tools (Swift 6.3, macOS 26 SDK).

```sh
Scripts/bundle-app.sh        # builds dist/Owlink.app
Scripts/test.sh              # unit tests
open dist/Owlink.app
```

More in the manual: [Building from source](docs/MANUAL.md#building-from-source).

### The owl checks

`Scripts/owl-check.sh` drives the owl end to end in a check build. It builds
the app itself, or takes `BIN=/path/to/CedricApp` for a prebuilt one (a VM
run that must not build). A bare binary has no `Owlink.app` Resources, so the
script stages `Resources/AI/models.json` beside it and points `CEDRIC_OWL_DIR`
at `Resources/Owl`; if either is missing it exits 2 ("FATAL owl art or
AI/models.json not found"), and the app itself exits 2 if it finds neither.
Without them about two dozen checks fail for that reason alone.
With a supplied `BIN` the script prints one `owl-check: BIN=<path> sha256=<hex> mtime=<UTC>` line and, if that binary is older than the HEAD commit, a loud `WARNING ... it may be stale` on stdout and stderr (warning only; the exit code is unchanged; `Scripts/verify-owl-bin-info-check.sh` tests it).

`Scripts/owl-check-bundle.sh` checks the other half: that a `bundle-app.sh`
build carries the owl art (every pose and strip) and `AI/models.json` in
`Contents/Resources`, by launching its executable with
`CEDRIC_OWL_CHECK_RESOURCES=1` (compiled into check builds only). CI runs it
in the `release-config` job of `tests.yml`, which also checks that the true
release app does not contain that switch (`owl-check-bundle.sh --absent`).

It does not cover the AI and chat sections of owl-check (a release build has
no fake AI), or the true `--release` binary itself: it checks the shared
lookup code through a release build with the check switches, not the shipped binary.

## Privacy

Owlink has no accounts or analytics, and Cedric works offline by default.
Online AI is optional, off by default and not recommended: if you set up a
service with your own key, what you ask Cedric and the text it is about go
to that service. On first launch it asks whether to check for updates automatically; if you say
yes, it checks about once a day (from `owlink.app`; only signed updates are
accepted, and it asks before installing one). Change that any time in
Settings › General › Automatically check for updates. Otherwise it uses the
network only when you ask it to: downloading a model, letting a preview
load remote content, using a model server on your network or an online AI
service you set up, or opening a
link such as Open on GitHub.

## How Owlink is built

Owlink is built with a combination of models (mostly Claude),
under d4rkwyng's direction, with review and tests before release.

## License

BSD-2-Clause. See [LICENSE](LICENSE). Third-party credits (llama.cpp,
Sparkle, Mermaid, KaTeX, the Dracula theme, the downloadable models) are in the
[manual](docs/MANUAL.md#licenses).
