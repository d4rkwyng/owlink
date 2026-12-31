#!/bin/bash
# Tag-time verify: this gate is not Scripts/verify.sh. For an ios-x.y.z-N
# (TestFlight) tag, also run `VERIFY_TAG=1 Scripts/verify.sh` on the tagged
# commit before pushing the tag, or the pre-push hook refuses the tag push.
# ios-gate.sh — the iOS test gate: build Owlink for the simulator, run
# OwlinkSnapshotTests and OwlinkUITests on four dedicated simulators
# (gate-iphone, gate-ipad-mini, gate-ipad-pro-11, gate-ipad-pro-13): these
# XCUITest/snapshot results are the gate's pass/fail source of truth. Before
# them, on a fresh boot of each device, AXe (Scripts/ios-gate-axe.py) drives
# the real app as a second, independent touch path: open a document, the ••• menu and its
# Preview submenu, Ask Cedric and Done, ⌘, (axe key-combo --modifiers 227
# --key 54), the back chevron; it saves describe-ui JSON and screenshots
# and checks them. Screenshots of the main screens (and AXe's) are saved
# per build, pixel-diffed against the previous build's, and a pass/fail
# summary prints xcodebuild's own result lines and AXe's per device.
#
# Usage:  Scripts/ios-gate.sh            (from anywhere in the repo)
#   GATE_DEVICES="gate-iphone gate-ipad-mini"   only these gate devices
#   GATE_SERIAL=1                 devices one after another (default: in parallel)
#   GATE_DIFF_THRESHOLD=2.0       percent of differing pixels that counts as a change
#   GATE_DIFF_STRICT=1            a screenshot change above the threshold fails the gate too
#   GATE_FRESH_BOOT=0             don't shut down and boot each gate device first (AXe's ⌘, then
#                                 meets whatever an earlier XCUITest run left; see run_device)
#   GATE_AXE=0                    skip the AXe touch driver (default: run it; AXe 2.1.x/2.2.x at
#                                 /opt/homebrew/bin/axe or on PATH)
#   GATE_SHOTS=~/Orchestrator/scratch/owlink-ios-gate/shots   where build folders go
# Exit status: 0 when every test passed (or failed only as a named known
# failure) and every AXe check passed, 1 on any unexpected test failure, an
# AXe check failure, or a build/run error. A missing screenshot baseline (the
# first run, or new names such as AXe's) is saved, never a failure.
#
# Safe to re-run: it reuses (or creates) only the gate-* simulators, never
# shuts down anything but a gate-* device it is about to boot fresh
# (and, on exit, the gate-* devices this run booted),
# never calls xcode-select, and writes each run to a
# new /tmp/ios-gate-run-<time> folder (derived data: this checkout's .dd/ios-gate).
set -u

DEV=/Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR=$DEV
unset ANTHROPIC_API_KEY XAI_API_KEY
REPO=$(cd "$(dirname "$0")/.." && pwd)
PROJECT=$REPO/ios/Owlink.xcodeproj
# Per checkout: in a shared folder, a second worktree's gate could test the first one's build.
DD=$REPO/.dd/ios-gate
RUN=/tmp/ios-gate-run-$(date +%Y%m%d-%H%M%S)
# Every gate-* simulator this run boots is listed here, and the EXIT trap
# shuts exactly those down again, also when the gate is killed or fails.
# Left booted, the 4 gate devices held ~10 GB of swap for hours
# (2026-12-05). A device that was already booted and that this run did
# not boot (GATE_FRESH_BOOT=0) is left alone, as is every other simulator.
BOOTED_LIST=$RUN.booted
note_booted() { echo "$1" >> "$BOOTED_LIST"; }
shutdown_booted() {
    [ -f "$BOOTED_LIST" ] || return 0
    local left=""
    for u in $(sort -u "$BOOTED_LIST"); do
        xcrun simctl shutdown "$u" > /dev/null 2>&1 && continue
        # Already shut down is fine; one still booted stays in the list.
        xcrun simctl list devices booted 2>/dev/null | grep -qF "$u" && left="$left$u
"
    done
    if [ -n "$left" ]; then
        printf '%s' "$left" > "$BOOTED_LIST"
        echo "WARNING: still booted, shut down by hand (list: $BOOTED_LIST):" >&2
        printf '%s' "$left" >&2
    else
        rm -f "$BOOTED_LIST"
    fi
}
trap shutdown_booted EXIT
SHOTS=${GATE_SHOTS:-$HOME/Orchestrator/scratch/owlink-ios-gate/shots}
THRESHOLD=${GATE_DIFF_THRESHOLD:-2.0}
RUNTIME=com.apple.CoreSimulator.SimRuntime.iOS-27-2
TARGETS="OwlinkSnapshotTests OwlinkUITests"
# The UI tests that send hardware-key events (typeKey, directly or through a
# helper): ⌘ chords, the ⌃⌥⇧⌘K shortcuts key, the Shift prime. They are not
# run while other gate devices are running tests: in the 4-device parallel
# run on 6610238c (load ~500) the key tests were the only flaky ones
# (testMenuBarCommandsReachTheEditor, the two testCommandComma...OverAskSheet
# tests, testDocumentEditShortcutsLeaveTextUnchangedWhileFindHasFocus: each
# failed in the parallel run and passed alone, ⌘, even opening the system
# Settings app). So the gate runs every other test on the four devices in
# parallel, then these on one device at a time. The list is the 11 tests whose
# bodies reach typeKey (checked 2026-12-03); a new test that sends keys belongs here.
KEY_TESTS="testDocumentEditShortcutsLeaveTextUnchangedWhileFindHasFocus testMenuBarCommandsReachTheEditor testCommandCommaOpensSettingsOnIPad testCommandCommaFirstInALaunchAfterAskSheetClosed testCommandCommaFirstInALaunchOverAskSheet testCommandCommaOverAskSheetInRepeatedLaunches testPresentShortcutsOverARoot testKeyboardShortcutsOverTheEditorsSheetAndAlert testBookmarkAllMatchesStaysEnabledWhileFindHasFocus testClearBookmarksDisabledWhileFindWithAQueryHasFocus testClearBookmarksDisabledWhileEmptyOrClearedFindHasFocus"
# Tests allowed to fail, named in the summary (none: the four UI tests that
# failed at b60886f pass now).
KNOWN_FAILURES=""
mkdir -p "$RUN"

device_type() {
    case $1 in
        gate-iphone|gate-key-iphone) echo com.apple.CoreSimulator.SimDeviceType.iPhone-17 ;;
        gate-ipad-mini|gate-key-ipad-mini) echo com.apple.CoreSimulator.SimDeviceType.iPad-mini-A20-Pro ;;
        gate-ipad-pro-11|gate-key-ipad-pro-11) echo com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB ;;
        gate-ipad-pro-13|gate-key-ipad-pro-13) echo com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB ;;
    esac
}

# The UDID of a gate device, created if it isn't there (never any other device).
gate_udid() {
    local name=$1 udid
    udid=$(xcrun simctl list devices | sed -n "s/^ *$name (\([0-9A-F-]\{36\}\)).*/\1/p" | head -1)
    if [ -z "$udid" ]; then
        udid=$(xcrun simctl create "$name" "$(device_type "$name")" "$RUNTIME") || return 1
        echo "created $name $udid" >&2
    fi
    echo "$udid"
}

DEVICES=${GATE_DEVICES:-gate-iphone gate-ipad-mini gate-ipad-pro-11 gate-ipad-pro-13}
AXE=$(command -v axe || echo /opt/homebrew/bin/axe)
RUN_AXE=${GATE_AXE:-1}
AXE_VERSION="not run (GATE_AXE=0)"
if [ "$RUN_AXE" != 0 ]; then
    AXE_VERSION=$("$AXE" --version 2>/dev/null) || AXE_VERSION="AXe not found at $AXE"
fi
for d in $DEVICES; do
    [ -n "$(device_type "$d")" ] || { echo "not a gate device: $d" >&2; exit 2; }
done

# Every MARKETING_VERSION, a key for one SDK too ("MARKETING_VERSION[sdk=iphoneos*]"): one version, or the label would lie.
VERSION=$(sed -n 's/^[[:space:]]*"\{0,1\}MARKETING_VERSION\(\[[^]]*\]\)*"\{0,1\} = "\{0,1\}\([^";]*\)"\{0,1\};.*/\2/p' "$PROJECT/project.pbxproj" | sort -u)
case "$VERSION" in ''|*$'\n'*) echo "GATE FAIL: the project needs one MARKETING_VERSION; found: $(tr '\n' ' ' <<<"$VERSION")" >&2; exit 2 ;; esac
BUILD=$(sed -n 's/.*CURRENT_PROJECT_VERSION = \([0-9]*\);/\1/p' "$PROJECT/project.pbxproj" | head -1)
SHA=$(git -C "$REPO" rev-parse --short HEAD)
LABEL=$VERSION-$BUILD-$SHA
echo "== iOS gate: Owlink $VERSION ($BUILD) at $SHA; run folder $RUN; AXe: $AXE_VERSION"

# 1. Build once for every simulator.
echo "== build (build-for-testing)"
if ! xcodebuild -project "$PROJECT" -scheme Owlink -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath "$DD" build-for-testing > "$RUN/build.log" 2>&1; then
    grep -E "error:" "$RUN/build.log" | head -20
    echo "GATE FAIL: the build failed (see $RUN/build.log)"
    exit 1
fi
grep -E "\*\* TEST BUILD SUCCEEDED \*\*" "$RUN/build.log"

# 2. Per device: a fresh boot, the AXe touch driver, then the tests.
OUT=$SHOTS/$LABEL
APP=$DD/Build/Products/Debug-iphonesimulator/Owlink.app
mkdir -p "$OUT/axe"
run_axe() {
    local name=$1 udid=$2
    # AXe 2.2.0's release notes add only `axe remote` (and mirror renames; the
    # 2.1 `axe mirror` commands still run), and on 2026-12-03 the commands
    # used here (describe-ui --minimal-keys, tap -x/-y, swipe, screenshot,
    # key-combo --modifiers 227 --key 54) gave a full 7-step PASS on
    # gate-ipad-mini with 2.2.0. 2.1.x worked before that. Anything else is
    # unverified, so it fails loudly rather than guessing.
    if [[ $AXE_VERSION =~ ^v?2\.[12]\. ]]; then
        AXE=$AXE python3 -I "$REPO/Scripts/ios-gate-axe.py" "$udid" "$name" "$APP" "$OUT/axe" > "$RUN/$name-axe.log" 2>&1
        echo $? > "$RUN/$name-axe.exit"
    else
        echo "AXE $name FAIL: AXe 2.1.x or 2.2.x needed ($AXE_VERSION)" > "$RUN/$name-axe.log"
        echo 1 > "$RUN/$name-axe.exit"
    fi
}
run_device() {
    local name=$1 udid=$2 t
    # A fresh boot of this gate device (only gate-* devices get here). After
    # XCUITest has sent ⌘-chords (typeKey) in a boot, the simulator hands a
    # real ⌘, (AXe's HID key-down) to the system Settings app instead of
    # Owlink until the next boot (2026-11-24, all three iPads; a fresh boot
    # or a UI test without key events leaves it with Owlink). So AXe goes
    # first, on a fresh boot; the XCUITests follow.
    if [ "${GATE_FRESH_BOOT:-1}" != 0 ]; then
        xcrun simctl shutdown "$udid" > /dev/null 2>&1
    fi
    # simctl boot fails on an already-booted device: only a real boot is ours.
    xcrun simctl boot "$udid" > /dev/null 2>&1 && note_booted "$udid"
    xcrun simctl bootstatus "$udid" > /dev/null 2>&1
    # A steady status bar for the screenshots (the gate device only).
    xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 \
        --wifiBars 3 --cellularBars 4 > /dev/null 2>&1
    [ "$RUN_AXE" != 0 ] && run_axe "$name" "$udid"
    for t in $TARGETS; do
        local extra=()
        if [ "$t" = OwlinkUITests ]; then
            for k in $KEY_TESTS; do extra+=(-skip-testing:"OwlinkUITests/OwlinkUITests/$k"); done
        fi
        xcodebuild -project "$PROJECT" -scheme Owlink -destination "platform=iOS Simulator,id=$udid" \
            -derivedDataPath "$DD" -resultBundlePath "$RUN/$name-$t.xcresult" \
            test-without-building -only-testing:"$t" ${extra[@]+"${extra[@]}"} > "$RUN/$name-$t.log" 2>&1
        echo $? > "$RUN/$name-$t.exit"
    done
}
# The key-event UI tests, on this device only (the caller runs devices one at a time).
run_key_tests() {
    local name=$1 udid=$2 k only=()
    for k in $KEY_TESTS; do only+=(-only-testing:"OwlinkUITests/OwlinkUITests/$k"); done
    xcodebuild -project "$PROJECT" -scheme Owlink -destination "platform=iOS Simulator,id=$udid" \
        -derivedDataPath "$DD" -resultBundlePath "$RUN/$name-$KEYTARGET.xcresult" \
        test-without-building "${only[@]}" > "$RUN/$name-$KEYTARGET.log" 2>&1
    echo $? > "$RUN/$name-$KEYTARGET.exit"
}
KEYTARGET=OwlinkUITests-keys

# GATE_KEY_LAYOUT: where the key-event UI tests (KEY_TESTS) run.
#   lane   (default) one lane of its own, a device after another, on separate gate-key-*
#          simulators (same device types), at the same time as the 4-way suites: only one
#          simulator is sent key events at any moment.
#   pairs  after the 4-way phase, two devices at a time on the gate devices.
#   serial after the 4-way phase, one device at a time.
KEY_LAYOUT=${GATE_KEY_LAYOUT:-lane}
# GATE_KEY_LANES (default 2): how many lanes; devices are dealt out to them in turn.
# Each lane is serial inside, and each device has its own gate-key-* simulator.
run_key_lane() {
    local lane=$1 i=0 d kname kudid n
    # Start after the snapshot tests: in run A (lane started with them, 5 simulators busy) one
    # snapshot test (testRefreshThisDocumentKeepsScrollHistoryAndDrawDiagrams, a WKWebView
    # scroll restore, 30 s timeout) failed on the mini; it passed 30 of 30 alone.
    for n in $(seq 1 240); do
        [ "$(ls "$RUN"/*-OwlinkSnapshotTests.exit 2>/dev/null | wc -l | tr -d ' ')" -ge "$(echo $DEVICES | wc -w | tr -d ' ')" ] && break
        sleep 10
    done
    for d in $DEVICES; do
        i=$((i + 1))
        [ $(( (i - 1) % ${GATE_KEY_LANES:-2} )) = "$lane" ] || continue
        kname=gate-key-${d#gate-}
        kudid=$(gate_udid "$kname") || { echo "couldn't find or create $kname" > "$RUN/$d-$KEYTARGET.log"; echo 1 > "$RUN/$d-$KEYTARGET.exit"; continue; }
        echo "== key lane: $kname ($kudid) for $d"
        xcrun simctl shutdown "$kudid" > /dev/null 2>&1
        xcrun simctl boot "$kudid" > /dev/null 2>&1 && note_booted "$kudid"
        xcrun simctl bootstatus "$kudid" > /dev/null 2>&1
        xcrun simctl status_bar "$kudid" override --time 9:41 --batteryState charged --batteryLevel 100 \
            --wifiBars 3 --cellularBars 4 > /dev/null 2>&1
        run_key_tests "$d" "$kudid"
        xcrun simctl shutdown "$kudid" > /dev/null 2>&1
    done
}

declare_udid() { eval "UDID_$(echo "$1" | tr -- '-' '_')=$2"; }
udid_of() { eval "echo \$UDID_$(echo "$1" | tr -- '-' '_')"; }
for d in $DEVICES; do
    udid=$(gate_udid "$d") || { echo "GATE FAIL: couldn't find or create $d"; exit 1; }
    declare_udid "$d" "$udid"
    echo "== $d ($udid): fresh boot, AXe, $TARGETS"
    if [ -n "${GATE_SERIAL:-}" ]; then run_device "$d" "$udid"; else run_device "$d" "$udid" & fi
done
if [ "$KEY_LAYOUT" = lane ]; then
    echo "== key-event UI tests: ${GATE_KEY_LANES:-2} lane(s) of their own (gate-key-* simulators), alongside"
    for lane in $(seq 0 $(( ${GATE_KEY_LANES:-2} - 1 ))); do run_key_lane "$lane" & done
fi
wait
# 2b. The key-event UI tests (see KEY_TESTS and GATE_KEY_LAYOUT).
case $KEY_LAYOUT in
    lane) ;;
    pairs)
        n=0
        for d in $DEVICES; do
            echo "== $d: key-event UI tests, two at a time"
            run_key_tests "$d" "$(udid_of "$d")" &
            n=$((n + 1)); [ $((n % 2)) = 0 ] && wait
        done
        wait ;;
    *)
        for d in $DEVICES; do
            echo "== $d: key-event UI tests, alone"
            run_key_tests "$d" "$(udid_of "$d")"
        done ;;
esac

# 3. Screenshots of the main screens (testGateScreenshots' attachments).

# Fail closed: every device must export exactly GATE_SHOTS_PER_DEVICE images
# (the gateShot calls in testGateScreenshots). A missing result bundle, a
# failed export, a missing manifest or any other count fails the gate: zero
# images must never read as "nothing changed".
GATE_SHOTS_PER_DEVICE=$(grep -c '^[[:space:]]*gateShot("' "$REPO/ios/OwlinkUITests/OwlinkUITests.swift")
SHOT_FAIL=0
if [ "${GATE_SHOTS_PER_DEVICE:-0}" -lt 1 ]; then
    echo "   SHOT FAIL: found no gateShot calls in OwlinkUITests.swift (expected count unknown)"
    SHOT_FAIL=1
fi
for d in $DEVICES; do
    bundle=$RUN/$d-OwlinkUITests.xcresult
    if [ ! -d "$bundle" ]; then
        echo "   SHOT FAIL: $d: no result bundle $bundle, no screenshots"
        SHOT_FAIL=1
        continue
    fi
    att=$RUN/$d-attachments
    mkdir -p "$att"
    if ! xcrun xcresulttool export attachments --path "$bundle" --output-path "$att" \
            --test-id "OwlinkUITests/testGateScreenshots()" > "$RUN/$d-export.log" 2>&1; then
        echo "   SHOT FAIL: $d: xcresulttool export failed (see $RUN/$d-export.log)"
        SHOT_FAIL=1
        continue
    fi
    python3 -I "$REPO/Scripts/ios-gate-import.py" "$att" "$OUT" "$d" "$GATE_SHOTS_PER_DEVICE" || SHOT_FAIL=1
done
SHOT_COUNT=$(find "$OUT" -name '*.png' | wc -l | tr -d ' ')
echo "== screenshots: $SHOT_COUNT in $OUT"
EXPECTED_TOTAL=$(( ${GATE_SHOTS_PER_DEVICE:-0} * $(echo $DEVICES | wc -w | tr -d ' ') ))
if [ "$(find "$OUT" -maxdepth 1 -name '*.png' | wc -l | tr -d ' ')" -lt "$EXPECTED_TOTAL" ] || [ "$EXPECTED_TOTAL" -lt 1 ]; then
    echo "   SHOT FAIL: fewer than the expected $EXPECTED_TOTAL screenshots in $OUT"
    SHOT_FAIL=1
fi

# 4. Pixel diff against the previous build's folder (the newest other one).
DIFF_RESULT="no previous build"
PREV=$(ls -td "$SHOTS"/*/ 2>/dev/null | sed 's#/$##' | grep -vx "$OUT" | head -1)
if [ -z "$PREV" ]; then
    echo "== pixel diff: no previous build's screenshots in $SHOTS: this run's are the baseline"
    DIFF_RESULT="baseline saved (no previous build)"
else
    echo "== pixel diff: $(basename "$PREV") -> $LABEL (threshold $THRESHOLD%)"
    [ -d "$PREV/axe" ] || echo "   (no AXe screenshots in $(basename "$PREV"): this run's axe/ set is their baseline)"
    if python3 -I "$REPO/Scripts/ios-gate-pixdiff.py" "$PREV" "$OUT" "$THRESHOLD"; then
        DIFF_RESULT="PASS (nothing above $THRESHOLD%)"
    else
        DIFF_RESULT="FAIL (images above $THRESHOLD%: see the list above)"
    fi
fi

# 5. Summary: xcodebuild's own lines, failures named.
echo
echo "== summary: Owlink $VERSION ($BUILD) at $SHA"
UNEXPECTED=0
for d in $DEVICES; do
    for t in $TARGETS $KEYTARGET; do
        log=$RUN/$d-$t.log
        line=$(grep -E "^[[:space:]]*Executed [0-9]+ tests?, with" "$log" 2>/dev/null | tail -1 | sed 's/^[[:space:]]*//')
        code=$(cat "$RUN/$d-$t.exit" 2>/dev/null || echo "?")
        printf '%-17s %-20s %s\n' "$d" "$t" "${line:-no result line (exit $code; see $log)}"
        failed=$(grep -E "^Test Case '-\[[^]]+\]' failed" "$log" 2>/dev/null | sed -E "s/^Test Case '-\[[^ ]+ ([^]]+)\]'.*/\1/" | sort -u)
        for f in $failed; do
            if echo " $KNOWN_FAILURES " | grep -q " $f "; then
                echo "    known failure: $f"
            else
                echo "    FAILED: $f"
                grep -E "error: -\[[^ ]+ $f\]" "$log" | head -2 | sed 's/^/      /'
                UNEXPECTED=1
            fi
        done
        if [ -z "$line" ] || { [ "$code" != 0 ] && [ -z "$failed" ]; }; then
            echo "    run error (exit $code), see $log"
            UNEXPECTED=1
        fi
        skipped=$(grep -E "^Test Case '-\[[^]]+\]' skipped" "$log" 2>/dev/null | sed -E "s/^Test Case '-\[[^ ]+ ([^]]+)\]'.*/\1/" | sort -u | tr '\n' ' ')
        [ -n "$skipped" ] && echo "    skipped: $skipped"
    done
done
echo "AXe: $AXE_VERSION"
if [ "$RUN_AXE" != 0 ]; then
    for d in $DEVICES; do
        line=$(grep -E "^AXE " "$RUN/$d-axe.log" 2>/dev/null | tail -1)
        code=$(cat "$RUN/$d-axe.exit" 2>/dev/null || echo "?")
        printf '%-17s %-20s %s\n' "$d" "AXe" "${line:-no AXe result (exit $code; see $RUN/$d-axe.log)}"
        if [ "$code" != 0 ]; then
            grep -E "FAIL" "$RUN/$d-axe.log" | grep -v "^AXE " | head -3 | sed 's/^/    /'
            UNEXPECTED=1
        fi
    done
fi
echo "screenshots: $OUT ($SHOT_COUNT)"
echo "pixel diff: $DIFF_RESULT"
if [ "$UNEXPECTED" != 0 ]; then
    echo "GATE FAIL: unexpected test or AXe failures (logs and result bundles in $RUN)"
    exit 1
fi
if [ "$SHOT_FAIL" != 0 ]; then
    echo "GATE FAIL: the gate screenshots were not all exported (see the SHOT FAIL lines above)"
    exit 1
fi
if [ -n "${GATE_DIFF_STRICT:-}" ] && [[ $DIFF_RESULT == FAIL* ]]; then
    echo "GATE FAIL: screenshots changed above $THRESHOLD% (GATE_DIFF_STRICT)"
    exit 1
fi
echo "GATE PASS"
