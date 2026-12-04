#!/bin/bash
# Scripts/verify.sh — the local pass required before a push or claiming done.
# Writes a stamp for this exact HEAD, and only if the work tree is clean.
#
#   Scripts/verify.sh
#
# Env:
#   VERIFY_JOBS     compile jobs (default 4, to keep the host responsive)
#   DEVELOPER_DIR   honored if set; this script never runs xcode-select
#   VERIFY_IOS_DD   iOS derived-data dir (default ~/Library/Caches/owlink-verify-ios-dd)
#   VERIFY_SKIP_IOS_BUILD=1  skip the iOS build stage. This is an OVERRIDE, the
#                   same as VERIFY_PUSH_OVERRIDE and --no-verify: it needs HK-47's OK.
#                   The stamp records ios_build=skipped.
#
# The iOS stage is a compile check (build-for-testing, generic iOS Simulator
# destination, no simulator boot). It does NOT replace CI's ios-test job.
# verify.sh is local-only (CI never runs it; the pre-push hook and Claude Stop hook
# only check its stamp). The iOS stage needs a full Xcode: DEVELOPER_DIR, else
# /Applications/Xcode.app.
# Worktrees share the iOS derived-data dir, so the stage holds a mkdir lock
# ($VERIFY_IOS_DD.lock) and waits up to 30 minutes for another run to finish.
#
# The stamp lives under $(git rev-parse --git-common-dir)/verify-stamps/<sha>,
# outside the work tree, so it does not dirty the tree.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "verify.sh: not a git work tree" >&2
    exit 2
fi

if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
    echo "verify.sh: working tree is not clean. Commit or stash, then rerun." >&2
    git status --porcelain >&2
    exit 1
fi

# Never call xcode-select. Honor DEVELOPER_DIR if the caller set it.
SHA="$(git rev-parse HEAD)"
JOBS="${VERIFY_JOBS:-4}"
echo "==> verify.sh: HEAD $SHA  jobs=$JOBS  DEVELOPER_DIR=${DEVELOPER_DIR:-<unset>}"


# Scripts/test.sh is the repo's real compile-and-test entry point: under the
# Command Line Tools it passes the TestingMacros plugin path that a bare
# `swift build` misses. It builds, then runs the suite. .build is not wiped.
echo "==> [1-2/5] clean build and full suite (Scripts/test.sh)"
Scripts/test.sh --jobs "$JOBS"

echo "==> [3/5] timing-test 5x loop"
echo "verify.sh: SKIPPED timing-test 5x loop: this repo has no Scripts/ timing-stress script."

echo "==> [4/5] Swift 6.1 build"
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

# CI's ios-test job compiles the test targets for iOS, which the macOS build
# above never does (a bare `Process` in Tests/CedricCoreTests passed here and
# failed there). Generic simulator destination: no simulator is booted. The
# derived-data dir persists so a repeat run is a warm, incremental build.
IOS_BUILD="ran"
echo "==> [5/5] iOS build-for-testing (generic iOS Simulator)"
if [ "${VERIFY_SKIP_IOS_BUILD:-}" = "1" ]; then
    IOS_BUILD="skipped"
    echo "verify.sh: iOS build SKIPPED (override: needs HK-47's OK)"
else
    IOS_DD="${VERIFY_IOS_DD:-$HOME/Library/Caches/owlink-verify-ios-dd}"
    mkdir -p "$(dirname "$IOS_DD")"
    IOS_LOCK="$IOS_DD.lock"
    waited=0
    until mkdir "$IOS_LOCK" 2>/dev/null; do
        holder="$(cat "$IOS_LOCK/pid" 2>/dev/null || true)"
        if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
            echo "verify.sh: breaking stale iOS build cache lock (pid $holder is dead)" >&2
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
        echo "verify.sh: the iOS build needs a full Xcode; no xcodebuild in $IOS_DEVDIR (set DEVELOPER_DIR)" >&2
        exit 1
    fi
    export DEVELOPER_DIR="$IOS_DEVDIR"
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
    rm -rf "$IOS_LOCK"
    trap - EXIT
fi

stamp_dir="$(git rev-parse --git-common-dir)/verify-stamps"
mkdir -p "$stamp_dir"
stamp="$stamp_dir/$SHA"
{
    echo "sha=$SHA"
    echo "clean=1"
    echo "tree=$(git rev-parse "HEAD^{tree}")"
    echo "verified_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "host=$(hostname)"
    echo "worktree=$(pwd)"
    echo "ios_build=$IOS_BUILD"
} > "$stamp"
echo "verify.sh: stamped $SHA -> $stamp"
