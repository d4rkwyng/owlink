#!/bin/bash
# Scripts/verify.sh — the local pass required before a push or claiming done.
# Writes a stamp for this exact HEAD, and only if the work tree is clean.
#
#   Scripts/verify.sh
#
# Env:
#   VERIFY_JOBS     compile jobs (default 4, to keep the host responsive)
#   DEVELOPER_DIR   honored if set; this script never runs xcode-select
#   VERIFY_IOS_DD   iOS derived-data dir (default <work tree>/.dd/verify-ios, per tree,
#                   so a test bundle built from another tree is never reused)
#   VERIFY_SKIP_IOS_BUILD=1  skip the iOS build stage. This is an OVERRIDE, the
#                   same as VERIFY_PUSH_OVERRIDE and --no-verify: it needs HK-47's OK.
#                   The stamp records ios_build=skipped.
#   VERIFY_SKIP_APPROVAL  REQUIRED, non-empty, whenever either skip is set, e.g.
#                   "HK-47 2026-12-04 <reason>". Without it verify.sh exits 1. The
#                   stamp records it as ios_build_skip_approval= / ios_tests_skip_approval=,
#                   and the pre-push hook refuses a skipped stamp lacking that line.
#   VERIFY_SKIP_IOS_TESTS=1  skip the iOS test stage. Same kind of OVERRIDE: it
#                   needs HK-47's OK. The stamp records ios_tests=skipped.
#   VERIFY_IOS_SIM  destination for the iOS test stage (default
#                   'platform=iOS Simulator,name=iPhone 17,OS=27.2').
#   VERIFY_IOS_BASE base ref the iOS test trigger diffs against (default origin/main).
#
# Stage 5 is a compile check (build-for-testing, generic iOS Simulator
# destination, no simulator boot). Stage 6 runs iOS tests on a booted
# simulator. OwlinkSnapshotTests runs when the diff against origin/main
# touches what that target compiles (see Scripts/verify-ios-trigger.sh) or
# touches an iOS gate script (verify.sh, verify-ios-trigger.sh,
# verify-ios-count.sh: IOS_GATE_FILES), and also when HEAD is on origin/main
# or origin/main or the merge-base cannot be computed. OwlinkCoreTests and
# OwlinkAITests run on their own when the diff touches ios/, Tests/, an
# iOS-conditional Sources file, or a gate script: a Tests/-only diff runs
# Core and AI and does not run Snapshot. The stamp records
# ios_tests=ran|not-needed|skipped for OwlinkSnapshotTests (ran only when
# that target ran). Neither stage replaces CI's ios-test job (which also
# runs the Core, AI and UI targets).
# verify.sh is local-only (CI never runs it; the pre-push hook and Claude Stop hook
# only check its stamp). The iOS stage needs a full Xcode: DEVELOPER_DIR, else
# /Applications/Xcode.app.
# Worktrees share the iOS derived-data dir, so stages 5 and 6 hold one mkdir lock
# ($VERIFY_IOS_DD.lock) across both, and wait up to 30 minutes for another run.
#
# The stamp lives under $(git rev-parse --git-common-dir)/verify-stamps/<sha>,
# outside the work tree, so it does not dirty the tree.
# Scripts/verify-stamp.sh writes it, and refuses (no stamp, exit 1) if HEAD moved
# or the tree went dirty during the run.
#
# Do not run verify in a work tree where anything else is working: no commits,
# checkouts or edits while it runs. The recheck only sees the final state, so an
# edit that is made and reverted mid-run cannot be detected.
set -euo pipefail
cd "$(dirname "$0")/.."
. Scripts/verify-ios-trigger.sh
. Scripts/verify-ios-count.sh

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "verify.sh: not a git work tree" >&2
    exit 2
fi

# A rerun starts with no stamp for this HEAD (astra-443): the stamp is written only
# at the very end, so a rerun that fails (or is refused) must not leave an older
# passing stamp for the same commit valid for the pre-push hook.
STAMP_DIR0="$(git rev-parse --path-format=absolute --git-common-dir)/verify-stamps"
HEAD0="$(git rev-parse HEAD)"
if ! rm -f "$STAMP_DIR0/$HEAD0" "$STAMP_DIR0/$HEAD0.ios.log"; then
    echo "verify.sh: could not remove the old stamp for $HEAD0 in $STAMP_DIR0. Not running." >&2
    exit 1
fi
# git status failing (a corrupt index) must not read as a clean tree (astra-483).
if ! porcelain="$(git status --porcelain --untracked-files=normal)"; then
    echo "verify.sh: git status failed, so the tree cannot be shown clean. Not running." >&2
    exit 1
fi

# A skip is an override that needs HK-47's OK, recorded in VERIFY_SKIP_APPROVAL.
for skip in VERIFY_SKIP_IOS_BUILD VERIFY_SKIP_IOS_TESTS; do
    if [ "${!skip:-}" = "1" ] && [ -z "${VERIFY_SKIP_APPROVAL:-}" ]; then
        echo "verify.sh: $skip=1 needs HK-47's OK: set VERIFY_SKIP_APPROVAL to a non-empty approval note (e.g. \"HK-47 2026-12-04 <reason>\")." >&2
        exit 1
    fi
done

# Tag-time verify (the release path): VERIFY_TAG=1, or HEAD is exactly a tag.
# It always runs all three iOS targets and may not skip any iOS stage.
TAG_RUN=0
if verify_is_tag_run; then TAG_RUN=1; fi
if [ "$TAG_RUN" = 1 ]; then
    for skip in VERIFY_SKIP_IOS_BUILD VERIFY_SKIP_IOS_TESTS; do
        if [ "${!skip:-}" = "1" ]; then
            echo "verify.sh: tag-time verify cannot use $skip=1: a tag needs the iOS build and all three iOS test targets." >&2
            exit 1
        fi
    done
fi

if [ -n "$porcelain" ]; then
    echo "verify.sh: working tree is not clean. Commit or stash, then rerun." >&2
    echo "$porcelain" >&2
    exit 1
fi

# Never call xcode-select. Honor DEVELOPER_DIR if the caller set it.
SHA="$(git rev-parse HEAD)"
TREE="$(git rev-parse "$SHA^{tree}")"
JOBS="${VERIFY_JOBS:-4}"
echo "==> verify.sh: HEAD $SHA  jobs=$JOBS  DEVELOPER_DIR=${DEVELOPER_DIR:-<unset>}"


# Scripts/test.sh is the repo's real compile-and-test entry point: under the
# Command Line Tools it passes the TestingMacros plugin path that a bare
# `swift build` misses. It builds, then runs the suite. .build is not wiped.
echo "==> [1-2/6] clean build and full suite (Scripts/test.sh)"
Scripts/test.sh --jobs "$JOBS"

# The release scripts' own checks (no secrets). Scripts/appcast-notes-check.sh
# needs the Sparkle sign_update that SwiftPM resolved for the build above; it
# FAILS when that is missing, never skips.
echo "==> [2b/6] release scripts: release-notes link in the signed appcast, release-candidate self-test"
Scripts/appcast-notes-check.sh
Scripts/release-candidate.sh --self-test

echo "==> [3/6] timing-test 5x loop"
echo "verify.sh: SKIPPED timing-test 5x loop: this repo has no Scripts/ timing-stress script."

echo "==> [4/6] Swift 6.1 build"
SWIFT61_DIR="${SWIFT61_TOOLCHAIN_DIR:-$HOME/Library/Developer/Toolchains/swift-6.1.2-RELEASE.xctoolchain}"
SWIFT61_ID="${SWIFT61_TOOLCHAIN_ID:-org.swift.612202505261a}"
SDK16=""
for d in \
    /Applications/Xcode-16.4.0.app/Contents/Developer \
    /Applications/Xcode-16.4.app/Contents/Developer \
    /Applications/Xcode_16.4.app/Contents/Developer \
    /Applications/Xcode_16.4.0.app/Contents/Developer \
    /Applications/Xcode-16.3.0.app/Contents/Developer \
    /Applications/Xcode-16.3.app/Contents/Developer \
    /Applications/Xcode_16.3.app/Contents/Developer
do
    if [ -d "$d" ]; then SDK16="$d"; break; fi
done
if [ ! -d "$SWIFT61_DIR" ]; then
    echo "verify.sh: SKIPPED Swift 6.1 build: toolchain not installed at $SWIFT61_DIR."
elif [ -z "$SDK16" ]; then
    echo "verify.sh: SKIPPED Swift 6.1 build: the 6.1.2 toolchain cannot compile against the 26/27 SDKs. Install Xcode 16.4 alongside the current Xcode (do not change xcode-select) and rerun."
else
    echo "verify.sh: Swift 6.1 build with TOOLCHAINS=$SWIFT61_ID DEVELOPER_DIR=$SDK16"
    DEVELOPER_DIR="$SDK16" TOOLCHAINS="$SWIFT61_ID" xcrun --toolchain "$SWIFT61_ID" swift build --build-tests --jobs "$JOBS"
fi

# The build CI's release-config job makes (universal, release, no CEDRIC_CHECKS), which
# the debug build above can't stand in for. GitHub skips that job on a pull request that
# only changes app code, so it is made here and the stamp says so (release_build=ran);
# the merge gate wants that line. The app is built, signed ad hoc and searched, never
# launched: the launch checks use the account's real Application Support and stay on CI.
echo "==> [4b/6] release build"
RELEASE_BUILD="not-needed"
needed="$(Scripts/mac-jobs-needed.sh "${VERIFY_IOS_BASE:-origin/main}" HEAD)"
if [ "$TAG_RUN" = 1 ] || ! grep -qx "release_build=false" <<<"$needed"; then
    RB_OUT="$(pwd)/.dd/release-build"
    RB_DEVDIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
    mkdir -p "$RB_OUT"
    DEVELOPER_DIR="$RB_DEVDIR" Scripts/bundle-app.sh --no-sign --release --universal --out "$RB_OUT"
    DEVELOPER_DIR="$RB_DEVDIR" Scripts/sign-adhoc.sh "$RB_OUT/Owlink.app"
    Scripts/owl-check-bundle.sh --absent "$RB_OUT/Owlink.app"
    RELEASE_BUILD="ran"
else
    echo "verify.sh: release build not needed"
fi

# CI's ios-test job compiles the test targets for iOS, which the macOS build
# above never does (a bare `Process` in Tests/CedricCoreTests passed here and
# failed there). Generic simulator destination: no simulator is booted. The
# derived-data dir persists so a repeat run is a warm, incremental build.
IOS_BUILD="ran"
IOS_TESTS="not-needed"
ios_stamp_extra=()
IOS_CORE="not-run"
IOS_AI="not-run"
IOS_RUN_TARGETS=()
IOS_PREPARED=0
# Takes the shared derived-data lock and picks a full Xcode. Idempotent; the
# lock is released by the EXIT trap, or explicitly after stage 6.
ios_prepare() {
    [ "$IOS_PREPARED" = 1 ] && return 0
    # Per-tree by default (gitignored .dd/): a derived-data dir shared across
    # worktrees can hand stage 6 a test bundle built from another tree's sources.
    IOS_DD="${VERIFY_IOS_DD:-$(pwd)/.dd/verify-ios}"
    mkdir -p "$(dirname "$IOS_DD")"
    IOS_LOCK="$IOS_DD.lock"
    local waited=0 holder
    until mkdir "$IOS_LOCK" 2>/dev/null; do
        holder="$(cat "$IOS_LOCK/pid" 2>/dev/null || true)"
        if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
            echo "verify.sh: breaking stale iOS build cache lock (pid $holder is dead)" >&2
            rm -rf "$IOS_LOCK"
            continue
        fi
        # Killed between mkdir and writing its pid: no one is left to remove it (tools-01).
        if [ -z "$holder" ] && [ -n "$(find "$IOS_LOCK" -maxdepth 0 -mmin +2 2>/dev/null)" ]; then
            echo "verify.sh: breaking stale iOS build cache lock (no pid for over 2 minutes)" >&2
            rm -rf "$IOS_LOCK"
            continue
        fi
        if [ "$waited" -ge 1800 ]; then
            echo "verify.sh: gave up after 30 minutes waiting for the iOS build cache lock (held by pid ${holder:-unknown}): $IOS_LOCK" >&2
            exit 1
        fi
        if [ $((waited % 60)) -eq 0 ]; then
            echo "verify.sh: waiting for the iOS build cache lock (held by pid ${holder:-unknown})" >&2
        fi
        sleep 10
        waited=$((waited + 10))
    done
    echo "$$" > "$IOS_LOCK/pid"
    trap 'rm -rf "$IOS_LOCK"' EXIT
    mkdir -p "$IOS_DD"
    # xcodebuild needs a full Xcode, not the Command Line Tools: the caller's
    # DEVELOPER_DIR wins, else Xcode.app (this script still never runs xcode-select).
    IOS_DEVDIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
    if [ ! -x "$IOS_DEVDIR/usr/bin/xcodebuild" ]; then
        echo "verify.sh: the iOS stages need a full Xcode; no xcodebuild in $IOS_DEVDIR (set DEVELOPER_DIR)" >&2
        exit 1
    fi
    export DEVELOPER_DIR="$IOS_DEVDIR"
    IOS_PREPARED=1
}

echo "==> [5/6] iOS build-for-testing (generic iOS Simulator)"
if [ "${VERIFY_SKIP_IOS_BUILD:-}" = "1" ]; then
    IOS_BUILD="skipped"
    echo "verify.sh: iOS build SKIPPED (override: needs HK-47's OK)"
else
    ios_prepare
    IOS_LOG="$(mktemp -t owlink-verify-ios)"
    # Same package-resolve retry as CI: 5 minutes a try, three tries.
    resolved=0
    for i in 1 2 3; do
        if perl -e 'alarm shift; exec @ARGV' 300 xcodebuild -resolvePackageDependencies \
            -project ios/Owlink.xcodeproj -scheme Owlink -derivedDataPath "$IOS_DD" >"$IOS_LOG" 2>&1; then
            resolved=1; break
        fi
        echo "verify.sh: xcodebuild -resolvePackageDependencies try $i failed or took over 5 minutes" >&2
        sleep 15
    done
    if [ "$resolved" != 1 ]; then
        tail -n 20 "$IOS_LOG" >&2
        echo "verify.sh: iOS package resolve failed 3 times; see $IOS_LOG" >&2
        exit 1
    fi
    if ! xcodebuild build-for-testing \
        -project ios/Owlink.xcodeproj -scheme Owlink \
        -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath "$IOS_DD" \
        CODE_SIGNING_ALLOWED=NO >"$IOS_LOG" 2>&1; then
        echo "verify.sh: iOS build-for-testing FAILED. First errors (full log: $IOS_LOG):" >&2
        grep -E ": error:" "$IOS_LOG" | awk '!seen[$0]++' | head -n 15 >&2 || true
        exit 1
    fi
    rm -f "$IOS_LOG"
fi

# Stage 6: the iOS test targets CI runs (OwlinkCoreTests, OwlinkAITests,
# OwlinkSnapshotTests) on a simulator. ios_stage_plan decides each one on
# its own. Day-to-day: Snapshot when the Snapshot trigger fires, Core and AI
# when the diff touches ios/, Tests/, iOS-conditional Sources or an iOS gate
# script (IOS_GATE_FILES in verify-ios-trigger.sh; ios_coreai_needed). A
# Tests/-only diff runs Core and AI and not Snapshot, and the stamp says
# ios_tests=not-needed (ios_tests= means OwlinkSnapshotTests ran). A target
# that did not run stays ios_core=not-run or ios_ai=not-run.
# Tag-time verify (VERIFY_TAG=1 or HEAD exactly at a tag) always runs all
# three and fails otherwise.
# The scheme's test action lists four testables (Core, AI, Snapshot, UI), so
# -only-testing is required; `-parallel-testing-enabled NO -jobs` match the
# earlier 595-test run. The stamp records ios_tests_<target>=N, the built
# .xctest hash, and the kept log path (<git-common-dir>/verify-stamps/<sha>.ios.log).
echo "==> [6/6] iOS tests"
if [ "${VERIFY_SKIP_IOS_TESTS:-}" = "1" ]; then
    IOS_TESTS="skipped"
    echo "verify.sh: iOS tests SKIPPED (override: needs HK-47's OK)"
else
    set +e; ios_stage_plan "$TAG_RUN"; set -e
    echo "verify.sh: iOS test trigger: $IOS_PLAN_WHY"
    if [ "$TAG_RUN" = 1 ]; then echo "verify.sh: tag-time verify: running all three iOS targets"; fi
    echo "verify.sh: iOS Core/AI trigger: $IOS_PLAN_CWHY"
    IOS_RUN_TARGETS=($IOS_PLAN_TARGETS)
    echo "verify.sh: iOS targets planned: ${IOS_PLAN_TARGETS:-none}"
    if [ "${#IOS_RUN_TARGETS[@]}" -eq 0 ]; then
        echo "verify.sh: iOS tests not needed"
    else
        ios_prepare
        IOS_SIM="${VERIFY_IOS_SIM:-platform=iOS Simulator,name=iPhone 17,OS=27.2}"
        # One xcodebuild run per target, the same set CI runs, appended to one log
        # that is KEPT next to the stamp. The count per target is read from that
        # log, XCTest and Swift Testing both (Scripts/verify-ios-count.sh).
        STAMP_DIR="$(git rev-parse --path-format=absolute --git-common-dir)/verify-stamps"
        mkdir -p "$STAMP_DIR"
        IOS_TLOG="$STAMP_DIR/$SHA.ios.log"
        : > "$IOS_TLOG"
        for tgt in "${IOS_RUN_TARGETS[@]}"; do
            t0=$SECONDS
            TGT_LOG="$IOS_TLOG.$tgt.part"
            if ! xcodebuild test \
                -project ios/Owlink.xcodeproj -scheme Owlink \
                -destination "$IOS_SIM" \
                -derivedDataPath "$IOS_DD" \
                -only-testing:"$tgt" \
                -jobs "$JOBS" -parallel-testing-enabled NO \
                CODE_SIGNING_ALLOWED=NO >"$TGT_LOG" 2>&1; then
                { echo "=== $tgt"; cat "$TGT_LOG"; } >> "$IOS_TLOG"; rm -f "$TGT_LOG"
                echo "verify.sh: iOS $tgt FAILED (full log: $IOS_TLOG). Failing tests and errors:" >&2
                { grep -E "^Test Case .* failed|^Test case .* failed|✘|: error:" "$IOS_TLOG" || true; } | awk '!seen[$0]++' | head -n 40 >&2
                exit 1
            fi
            read -r xc st total <<< "$(ios_count_log "$TGT_LOG")"
            { echo "=== $tgt"; cat "$TGT_LOG"; } >> "$IOS_TLOG"; rm -f "$TGT_LOG"
            if [ "$total" -le 0 ]; then
                echo "verify.sh: iOS $tgt passed but the log shows 0 passed tests (log: $IOS_TLOG). Not stamping." >&2
                exit 1
            fi
            echo "verify.sh: iOS $tgt passed in $((SECONDS - t0)) s: $total tests (XCTest $xc, Swift Testing $st)"
            xctest_bin="$IOS_DD/Build/Products/Debug-iphonesimulator/$tgt.xctest/$tgt"
            if [ -f "$xctest_bin" ]; then xhash="$(shasum -a 256 "$xctest_bin" | cut -c1-16)"; else xhash="missing"; fi
            ios_stamp_extra+=("ios_tests_$tgt=$total" "ios_xctest_hash_$tgt=$xhash")
            case "$tgt" in OwlinkSnapshotTests) IOS_TESTS=ran;; OwlinkCoreTests) IOS_CORE=ran;; OwlinkAITests) IOS_AI=ran;; esac
        done
        ios_stamp_extra+=("ios_tests_log=$IOS_TLOG" "ios_dd=$IOS_DD")
    fi
fi
if [ "$IOS_PREPARED" = 1 ]; then
    rm -rf "$IOS_LOCK"
    trap - EXIT
fi

if [ "$TAG_RUN" = 1 ] && { [ "$IOS_TESTS" != ran ] || [ "$IOS_CORE" != ran ] || [ "$IOS_AI" != ran ]; }; then
    echo "verify.sh: tag-time verify FAILED: ios_tests=$IOS_TESTS ios_core=$IOS_CORE ios_ai=$IOS_AI (all three must be ran)." >&2
    exit 1
fi
stamp_extra=("verify_kind=$([ "$TAG_RUN" = 1 ] && echo tag || echo dev)" "ios_build=$IOS_BUILD" "ios_tests=$IOS_TESTS" "ios_core=$IOS_CORE" "ios_ai=$IOS_AI" "release_build=$RELEASE_BUILD" ${ios_stamp_extra[@]+"${ios_stamp_extra[@]}"})
if [ "$IOS_BUILD" = "skipped" ]; then stamp_extra+=("ios_build_skip_approval=$VERIFY_SKIP_APPROVAL"); fi
if [ "$IOS_TESTS" = "skipped" ]; then stamp_extra+=("ios_tests_skip_approval=$VERIFY_SKIP_APPROVAL"); fi
# Rechecks HEAD == $SHA and a clean tree, then writes the stamp (or exits 1 without one).
Scripts/verify-stamp.sh "$SHA" "$TREE" "${stamp_extra[@]}"
