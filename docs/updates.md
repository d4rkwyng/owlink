# Updates (Sparkle 2): what is built, what is decided, what waits for release

Status: **on in release builds; nothing published yet.** Every build carries
Owlink's feed URL (`https://owlink.app/appcast.xml`) and EdDSA public key,
with automatic checks on. A release build (`Scripts/bundle-app.sh
--release`) loads Sparkle after the first frame, checks about once a day
and always asks before installing; Owlink › Check for Updates… checks now,
and Settings › General › Automatically check for updates turns the daily
check off. A check build (the default of bundle-app.sh) has no
Sparkle.framework and never loads it, sends nothing, and shows Check for
Updates… and the Settings checkbox disabled. Until the first signed feed is
uploaded at release time, a release build's check finds no feed there and
offers nothing.

## What is in the code

- **Sparkle 2.10.1**, pinned in Package.swift by the SHA-256 of its
  `Sparkle-for-Swift-Package-Manager.zip`
  (`4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a`, the
  same checksum as that release's own Package.swift). MIT; see
  [THIRD_PARTY.md](THIRD_PARTY.md).
- **Release builds only** (`Scripts/bundle-app.sh --release`) embed
  `Contents/Frameworks/Sparkle.framework` with what Sparkle ships inside it
  (Autoupdate, Updater.app, the Installer and Downloader XPC services; the
  XPC services are used only by sandboxed apps, and Owlink isn't
  sandboxed) and its licence as `Contents/Resources/Sparkle-LICENSE.txt`.
  Check builds have no Sparkle and never update.
- **Nothing is linked.** The app loads Sparkle with `dlopen` after the first
  frame, and only in a release build whose Info.plist holds an `https://`
  feed, a 32-byte EdDSA public key and `SURequireSignedFeed` = true
  (`Sources/CedricCore/UpdateConfig.swift`, `Sources/CedricApp/Updater.swift`).
  A check build (`CEDRIC_CHECKS`) is always off (`.disabled(.checkBuild)`),
  whatever its plist says, so the tests never load Sparkle or go to the
  network. Nothing of Sparkle's is on the launch path.
- **Info.plist** (written by bundle-app.sh): `SUFeedURL` and `SUPublicEDKey`
  are the committed values in `Scripts/sparkle-defaults.sh`
  (`https://owlink.app/appcast.xml` and `hrWeLLjfQFt7O50s1x4JepXV7dXLmpEztAuhe1XcsQs=`),
  unless `CEDRIC_SPARKLE_FEED_URL` / `CEDRIC_SPARKLE_PUBLIC_KEY` are set
  (and not empty) to override them, for a test build or a future key
  rotation. `SURequireSignedFeed` = true (the appcast itself must carry an
  EdDSA signature), `SUVerifyUpdateBeforeExtraction` = true,
  `SUAutomaticallyUpdate` = false (never installs
  without asking). bundle-app.sh refuses a feed or key with whitespace or
  `< > & " '`, and a feed that isn't `https://` (but see the loopback
  exception below).
- **Loopback exception, for a local test only.** The app and bundle-app.sh
  also take a plain `http://` feed whose host is exactly `127.0.0.1` or
  `localhost` (any port, no user or password), so an older test build can
  update from a signed feed served on the same Mac (see "Testing an update
  locally"). No other `http://` host is taken, Sparkle still requires the
  signed feed and signed updates, and `release.sh` refuses any feed that
  isn't `https://`.
- **Signing order** (`Scripts/sign-sparkle.sh`, used by release.sh and by
  bundle-app.sh's ad-hoc signing, `Scripts/sign-adhoc.sh`): Installer.xpc,
  Downloader.xpc (keeps its entitlements), Autoupdate, Updater.app, the
  framework, then the app. Never `--deep` to sign, only to verify.
  release.sh checks that all of them have the app's Team ID and the hardened
  runtime.
- **`Scripts/release.sh --appcast`** (off by default; the normal release is
  unchanged): signs the notarized zip with Sparkle's `sign_update`, checks the
  signature against the build's public key (`Scripts/ed-verify.swift`, so
  a key mismatch stops the release), checks that the built Info.plist
  carries that feed URL and key, adds an `<item>` to a local
  `dist/appcast.xml`, signs that feed, verifies it, and prints the two files
  to upload and where. The new feed is built, signed and verified in a temp
  `.xml` beside `dist/appcast.xml` (`Scripts/appcast-item.sh`) and replaces
  it only once it verifies, so a failed run keeps the last signed feed and
  can simply be run again. **It uploads nothing.** The feed URL and public key
  are the committed ones unless `CEDRIC_SPARKLE_FEED_URL` /
  `CEDRIC_SPARKLE_PUBLIC_KEY` override them (release.sh notes an override);
  it refuses to start without a download URL and exactly one private-key
  source, or with a feed that isn't `https://` or a key that isn't 32 bytes.
  It also refuses a key file inside the repository or one others can read, and
  a release that skips notarization or is built for one architecture only
  (`--host-arch`: the appcast item is offered to every Mac). `Scripts/updates-check.sh` tests those
  refusals.

## Downloads: the DMG for people, the zip for Sparkle (0.6.2)

The release job makes two artifacts from the same notarized, stapled
`Owlink.app` (release.sh's `dist/Owlink.app`, built and signed once):

- **`Owlink-<version>.dmg`, the download.** A drag-to-install disk image:
  Owlink.app and an alias (symlink) to /Applications (`Scripts/make-dmg.sh`,
  which mounts the image and checks the app on it has the same files,
  CDHash and stapled ticket as the bundle it was given). The DMG itself is
  signed with the Developer ID, notarized and stapled
  (`Scripts/release-dmg.sh`), Gatekeeper assesses it and the app on it, and
  `Scripts/smoke-launch.sh` launches the app copied out of it. The release
  notes, the README and the manual lead with it, and the Homebrew cask is to
  point at it from 0.6.2 on (changed at release time, with the published
  DMG's sha256).
- **`Owlink-<version>.zip`, the Sparkle enclosure**, signed with
  `sign_update` as in 0.6.0, and still attached to the release.

**Why the zip stays the enclosure.** 0.6.0 proved the zip path end to end
(signed feed, install, "You're up to date"). A zip update replaces the .app
in place and mounts nothing, so there is no attach/detach, licence window or
Finder-open step to fail. First install from a DMG and later updates from a
zip is a normal Mac pattern: Sparkle doesn't care how the app was first
installed. Pointing the enclosure at the DMG is valid, but it would change
the proven 0.6.0 update path in the same release that introduces DMG
packaging, for no gain to someone updating. Revisit only with a reason the
zip can't serve.

**Why a DMG at all (App Translocation).** macOS runs a quarantined app
through App Translocation (a random read-only path under
`…/AppTranslocation/`) until the user moves it with Finder, and Sparkle
can't update a translocated app ("Owlink can't be updated if it's running
from the location it was downloaded to"). In a throwaway macOS 26.6.2 VM
with the 0.6.0 zip, quarantined as Safari would (not a live Safari
download), on 2026-11-27:

| How Owlink got into /Applications | Quarantine flags before first launch | Translocated? | Check for Updates |
|---|---|---|---|
| Archive Utility, then a mouse drag in Finder (synthetic CGEvent mouse down, drag, up) from Downloads to /Applications | `0181` | no | "You're up to date!" |
| A DMG (app plus Applications alias), dragged onto the alias the same way | `0181` | no | "You're up to date!" |
| Archive Utility, then a Finder AppleScript `duplicate` | `0081` | **yes** | "can't be updated…" |
| Archive Utility, then a Finder AppleScript `move` (and, in the 0.6.0 QA, same-volume `/bin/mv`) | `0081` | **yes** | "can't be updated…" |
| `brew install --cask d4rkwyng/tap/owlink` (0.6.0 QA) | Homebrew Cask | no | "You're up to date!" |

So a real drag clears translocation; a scripted copy or move doesn't. The
DMG makes the drag the obvious thing to do, and Homebrew is a path that
updates too.

**Move to Applications, in the app.** For everyone else (a script
install, an app opened straight from Downloads or from the DMG itself),
a release build asks at launch, after the first frame, whether to move
itself to Applications when it is translocated
(`SecTranslocateIsTranslocatedURL` through dlsym, else the
`/AppTranslocation/` path), running from a read-only disk image, or any
other copy outside /Applications and ~/Applications, quarantined or not
(`Sources/CedricCore/AppRelocation.swift`,
`Sources/CedricApp/MoveToApplications.swift`). A check or debug build
never asks (that is how a build you made yourself runs). After LetsMove's
idea, in our own tested code:

0. before anything is copied, if something is already at the destination, it
   must be this Owlink: its CFBundleIdentifier equals the running app's and
   its signing Team ID (from an intact signature) equals the running app's
   own (`AppMover.destinationRefusal`; read through the Security framework,
   nothing hardcoded). Anything else, or anything that can't be read, is
   refused with a message naming it, and nothing is touched. It is checked
   again right before the swap;
1. copy the running bundle to a hidden staging name inside /Applications
   (~/Applications, created if needed, when /Applications isn't writable);
2. check that the copy is the running app: an intact signature (all
   architectures, nested code, strict) that satisfies the running
   process's designated requirement, and the running code's code
   directory hash on one of its architectures;
3. remove `com.apple.quarantine` from **that copy only**;
4. publish it: whatever is at /Applications/Owlink.app (asking first,
   unless it is this app's own translocation original) is exchanged with
   the copy in one `renamex_np(RENAME_SWAP)`, so that path always holds a
   whole app, and the old app, now at the staging name, goes to the
   Trash under its own name (`Owlink.app`, via a hidden holder folder
   that is removed with `rmdir` only). Only the very item that was there when the user was asked
   (device, inode and birth time) is replaced: anything put there since
   is left alone. With nothing there, an exclusive rename;
5. send the original to the Trash when it is somewhere writable (never
   the disk image) and still the item it was. This is best-effort: if it
   fails, the original stays where it is. Then reopen from /Applications
   once this process has quit.

A failure in 1–4 removes the staging copy and leaves the installed app as
it was. If the old app can't go to the Trash in step 4, the new one stays
installed and the old one is kept beside it, in its hidden holder folder or under the staging name. This is not a Gatekeeper bypass: it only runs in an app Gatekeeper has
already let run (the user said Open on the first launch), and it never
changes the download's, the disk image's or the translocated original's
quarantine, or any Gatekeeper setting. "Don't ask again", ticked with Not Now, stops the question
(the `OwlinkMoveToApplicationsSuppressed` user default).

## Release candidates and the tag job

A version number is never burned by a bad build: `release.yml` has two jobs.
`candidate` (by hand: `candidate_sha`, `version`, `verify_stamp`) builds,
signs, notarizes, staples (`stapler validate` on the zip's app, the DMG and the
DMG's app) and signs the appcast exactly as below, with the enclosure already
at `releases/download/v<version>/`, and uploads dmg, zip, appcast.xml,
release-notes.md and `candidate-manifest.txt` (commit, run id, verify stamp,
sha256 of each) as artifact `candidate-<version>`, kept 14 days. Its
eligibility checks run **origin/main's copy** of `Scripts/release-candidate.sh`
(fetched into a separate folder), never the dispatched ref's: the SHA must be
behind or identical to main (GitHub's compare API, any gh error stops the job),
the tag if it exists must be that commit (only a clean 404 means "no tag"),
`version` must equal Version.swift and the iOS `MARKETING_VERSION`, CHANGELOG
must have `## [version]`, and the local `VERIFY_TAG=1` stamp must say the same
commit and tree. Get the `verify_stamp` line with
`Scripts/release-candidate.sh stamp-line <.git/verify-stamps/<sha>>`. The
CHANGELOG section goes into the appcast item as a CDATA `<description>` (HTML,
`Scripts/changelog-html.py`) before the feed is signed, so the signature covers
it; there is no `releaseNotesLink`, which Sparkle would fetch unsigned.
Gate the files. Then tag the same commit with an annotated tag whose message
has exactly one `candidate-run: <run id>` line; the `release` job (no secrets,
no build) fetches that run's artifact and checks the run, the tag's commit
(the peeled commit or the tag object is accepted as the push SHA), the exact
file set and every sha256 against the manifest, and that the appcast is a
one-item feed whose enclosure is exactly the tag's zip URL, signed with the
committed public key (`Scripts/appcast-check.py`; needs OpenSSL 3+), then
attaches the files to a draft. A missing, expired ("candidate expired: re-run
candidate") or mismatched candidate fails the job; there is no rebuild path.
`verify_only` runs the checks and writes nothing. In CI (`tests.yml`) the self-test runs on `ubuntu-latest` (the tag job's OS; fails if OpenSSL lacks Ed25519), and `Scripts/appcast-notes-check.sh`, which needs Sparkle's `sign_update`, runs on macOS. `Scripts/release-candidate.sh
--self-test` (`Scripts/release-candidate-check.sh`) exercises the refusals.

## Signing in CI

After the notarized zip passes the launch smoke test, and the DMG is
made, notarized, stapled and smoke-tested the same way (above), release.yml:

1. writes `SPARKLE_ED_PRIVATE_KEY` to `$RUNNER_TEMP/sparkle-key/ed25519.key`
   (umask 077, folder 700, file 600; outside the checkout, never logged, no
   `set -x`), and stops unless the key's public half
   (`Scripts/sparkle-public-key.swift`, which prints only the public key) is
   the committed `hrWeLLjfQFt7O50s1x4JepXV7dXLmpEztAuhe1XcsQs=`;
2. signs `dist/Owlink-<version>.zip` with `sign_update --ed-key-file`,
   checks the reported length against the zip's size and the signature with
   `Scripts/ed-verify.swift` and the committed public key;
3. writes `dist/appcast.xml` as a new feed with that one item
   (`Scripts/appcast-item.sh`, which signs and verifies the feed). The
   enclosure is the tag's release asset,
   `https://github.com/d4rkwyng/owlink/releases/download/<tag>/Owlink-<version>.zip`
   (`<version>` is the tag without `v` and any `-rcN` suffix, as for the zip);
4. prints the zip's and the DMG's sha256 (also in the job summary, with
   the DMG's url and sha256 for the cask), deletes the key folder in an
   `if: always()` step, even when signing failed, and attaches the DMG, the
   zip and `appcast.xml` to the **draft** release. Nothing is published:
   not the release, not `https://owlink.app/appcast.xml`.

The appcast is a fresh one-item feed (no `--from`): once older versions are
listed, merge by hand or add the published feed as `--from`.
`.github/workflows/verify-sparkle-key.yml` (run by hand, `contents: read`)
checks the secret the same way on a dummy file and prints only PASS or FAIL.

## Decided

- **Signing key.** The EdDSA key pair was created by the account holder. The private key is in
  their login Keychain (made with a bare `generate_keys`, so under Sparkle's
  default account, `ed25519`); it never goes in the repository, a script or
  a CI log. Back it up offline (`generate_keys -x <file outside the repo>`,
  then delete that file): if it is lost, installed copies can't take
  another update. The **public key** is committed (it is not secret):
  `hrWeLLjfQFt7O50s1x4JepXV7dXLmpEztAuhe1XcsQs=`.
- **Feed URL:** `https://owlink.app/appcast.xml`, permanent (every installed
  copy keeps it).
- **Where they go:** committed as defaults in `Scripts/sparkle-defaults.sh`,
  read by bundle-app.sh and release.sh, so every release build, including
  the GitHub release workflow's (`.github/workflows/release.yml`), carries
  them. The environment variables remain as overrides.
- **CI signing.** `.github/workflows/release.yml` signs the update on a tag
  (below, "Signing in CI"). The private key is the repository secret
  `SPARKLE_ED_PRIVATE_KEY` (`generate_keys -x` output: base64 of the 32-byte
  seed); only release.yml and the dispatch-only `verify-sparkle-key.yml` get
  it, never `tests.yml` or anything run on a pull request.
- **Automatic checks: asked on first launch** (0.6.5). Info.plist has no
  `SUEnableAutomaticChecks`; the answer is stored in that Sparkle user
  default. Sparkle 2.10.1 prompts on the *second* launch when the key is
  absent (SPUUpdater.h), so Owlink asks itself on the first, before it
  starts Sparkle (`UpdateCheckPolicy`, `Updater.swift`): default button
  Check Automatically, no check before the answer. A stored choice is kept;
  an existing user with no stored choice but an earlier Sparkle launch or
  check (`SUHasLaunchedBefore` / `SULastCheckTime`) was already being
  checked daily, so keeps checking without a prompt (stored as true).
  Sparkle checks about once a day and **still asks before installing**
  (`SUAutomaticallyUpdate` = false). Settings › General shows and changes
  the same default; Check for Updates… works either way. Check and debug
  builds never start the updater, so tests and UI runs never see the prompt.
  Quitting while the alert is up stores nothing, so it asks again next launch.
  A script or VM that launches a **release** build with fresh defaults must
  answer it first (`defaults write net.mindtricks.cedric SUEnableAutomaticChecks -bool false`
  in the VM or throwaway account, never the real one) or pass
  `-SUEnableAutomaticChecks '<false/>'` (the argument domain: that launch only,
  nothing written); `launch-check.sh --release`, `smoke-launch.sh` and the
  release-config CI launches pass it.

## Waiting for the release (not done here)

- **Hosting.** Nothing is published at `https://owlink.app/appcast.xml` yet.
  Pick where the zips live (the GitHub release, as now, is fine) and write
  it as `CEDRIC_SPARKLE_DOWNLOAD_URL` with `{version}` in it (`https://`).
  Until a signed feed is uploaded, a release build's check finds nothing.
- **Publishing the feed.** CI signs the zip and writes a signed
  `appcast.xml` (below), but uploads nothing to owlink.app. After publishing
  the draft release, the account holder copies its `appcast.xml` to
  `https://owlink.app/appcast.xml` by hand. Locally, `release.sh --appcast`
  (below) still does the same signing from the Keychain key.
- **Homebrew cask (`d4rkwyng/tap/owlink`).**
  - Sparkle replaces `/Applications/Owlink.app` in place. The cask's
    `binary` link to `Contents/Resources/cedric` keeps working, and `zap`
    already covers Sparkle's cache (`~/Library/Caches/net.mindtricks.cedric`).
  - Owlink can't see the cask, so a Homebrew copy checks daily too (it asks
    before installing; its user can turn the check off).
  - **`auto_updates true`**: add it to the cask, but **not in the same bump
    as the first version with updates on**. With `auto_updates true`,
    `brew upgrade` skips the cask (unless `--greedy`), and older copies
    can't update themselves, so they would stay behind. Bump the cask
    without it to the first update-enabled version. Add `auto_updates true`
    in a later bump, once most users have that version. Until then, a copy
    Sparkle already updated gets the same version again on `brew upgrade`,
    which is harmless.

## First signed release, step by step

1. Choose the download URL and set up the hosting for the feed (above).
2. Dry run, which uploads nothing and signs nothing (the feed and public
   key are the committed ones):
   ```sh
   CEDRIC_SPARKLE_DOWNLOAD_URL='https://…/v{version}/Owlink-{version}.zip' \
   CEDRIC_SPARKLE_KEYCHAIN_ACCOUNT=ed25519 Scripts/release.sh --dry-run --appcast
   ```
3. The real run: the same command without `--dry-run`. It builds, signs,
   notarizes, staples, launch-checks, zips, signs the zip for Sparkle,
   verifies it against the public key, checks the app's Info.plist has the
   feed and key, and writes and signs `dist/appcast.xml`. From the next
   release on, pass the published feed as `CEDRIC_SPARKLE_APPCAST=<local
   copy>` so the new item is added to it.
4. Upload by hand, in this order: the zip to its download URL, then
   `dist/appcast.xml` to `https://owlink.app/appcast.xml`.
5. Bump the cask (version, and from 0.6.2 the DMG's url and sha256 from the
   job summary), without `auto_updates` (see above).
6. The first update-enabled release has nothing to update from. The first
   real test is the next release: install the update-enabled version,
   publish the next one, and use Check for Updates….

## Testing an update locally

An older build can be updated to a newer one on this Mac without the real
key, the real feed or the network, using the loopback exception (done this
way for 0.6; nothing here touches the real key or the real data):

1. A throwaway EdDSA key that is not the real one. `generate_keys --account
   <throwaway>` works, but `sign_update --account` then asks for the login
   Keychain password before it can read that item; unattended, use a key
   file instead: 32 random bytes as base64 in a `chmod 600` file in a temp
   folder (CryptoKit's `Curve25519.Signing.PrivateKey().rawRepresentation`),
   its public key from `.publicKey.rawRepresentation`, and
   `sign_update --ed-key-file <file>`. Never the default Keychain account
   (`ed25519`), which holds the real key.
2. Two `bundle-app.sh --release --out <temp>` builds, with `CEDRIC_VERSION`
   set to an older and a newer version, `CEDRIC_SPARKLE_PUBLIC_KEY` = the
   throwaway public key and
   `CEDRIC_SPARKLE_FEED_URL=http://127.0.0.1:<port>/appcast.xml`. Give both
   copies the same test `CFBundleIdentifier` (say
   `net.mindtricks.cedric.sparkletest`) and re-sign them with
   `Scripts/sign-adhoc.sh`, so they never share `net.mindtricks.cedric`'s
   defaults.
3. Zip the newer app (`ditto -c -k --keepParent`), sign the zip, write an
   appcast with that item (`swift Scripts/appcast-insert.swift - appcast.xml
   <version> <url> <length> <signature> <date>`), sign the appcast with
   `sign_update` too, and serve the folder with
   `python3 -I -m http.server <port> --bind 127.0.0.1`.
4. Launch a copy of the older app through Launch Services with a temp
   home: `open -n --env CFFIXED_USER_HOME=<temp home> <copy>/Owlink.app`.
   A release binary ignores the test folder overrides; the temp home is what
   keeps it out of the real `~/Library/Application Support/Cedric` (its
   user defaults still go to the real `~/Library/Preferences`, under the test
   bundle id; delete that domain afterwards). The automatic check fetches the
   feed at launch and offers the update.
5. To install without clicking (a locked screen can't be clicked), set
   `defaults write <test bundle id> SUAutomaticallyUpdate -bool YES` for the
   test domain only: Sparkle downloads and verifies in the background and
   installs when the app quits, without relaunching it. Quit the copy
   (`NSRunningApplication(processIdentifier:).terminate()`), then check its
   `CFBundleVersion`. Never let Sparkle relaunch an updated copy (Install and
   Relaunch): Launch Services would start it with the real home.
6. The same with an item whose `edSignature` is wrong, one with none, and a
   feed edited after signing: the copy must stay at the older version (the
   last is refused before the zip is even downloaded).

## Not done yet

- No release notes in the appcast item (Sparkle shows the item's title only).
  A `<sparkle:releaseNotesLink>` to the GitHub release could be added.
- No delta updates.
- release.yml writes a one-item feed; it doesn't merge into the published
  appcast (`--from`) or upload it.
