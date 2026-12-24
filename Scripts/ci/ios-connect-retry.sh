#!/bin/bash
# Scripts/ci/ios-connect-retry.sh: the ios-test "Tests" step with a per-bundle
# retry for ONE infrastructure failure (tools-07): xctest "The test runner hung
# before establishing connection" for a bundle's host (exit 65, no test
# failed, other bundles may have run). Decision rule: ios-connect-retry.py.
#
#   Scripts/ci/ios-connect-retry.sh
#
# 1. Run all three bundles (ios-test-run.sh) -> build/ios-tests.log/.xcresult.
# 2. Exit 0 -> done. Otherwise ask `ios-connect-retry.py classify`: only the
#    no-connection case (and nothing else: no test failure, no watchdog kill,
#    no build error) is retried; anything else fails with the original status.
# 3. Retry once: warn, reboot the simulator, rerun ONLY the incomplete bundles
#    -> build/ios-tests-retry.log/.xcresult. Pass only if that run passes; if
#    it fails, exit 1 with an ::error:: (the bundle, "runner never connected
#    twice" when it hung again).
#
# Testing hooks (ios-connect-retry-selftest.sh): IOS_RUNNER (the run command,
# called as RUNNER RESULT_BUNDLE BUNDLE...), IOS_SIM_REBOOT (the reboot
# command), IOS_REPO (where Tests/ lives), IOS_BUILD_DIR (default build).
# Needs bash 3.2 and python3 only.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
runner="${IOS_RUNNER:-$here/ios-test-run.sh}"
repo="${IOS_REPO:-.}"
bd="${IOS_BUILD_DIR:-build}"
all="OwlinkCoreTests OwlinkAITests OwlinkSnapshotTests"
mkdir -p "$bd"

# Fail closed (HK-47 2026-12-08): success needs each bundle's OWN pass line
# across the first run and any retry, whatever the exit codes say.
require_all_passed() {
    local r
    r="$(python3 -I "$here/ios-connect-retry.py" passed --repo "$repo" "$@")" && { echo "ios-test: $r"; return 0; }
    echo "::error::ios-test: exit status was 0 but not every bundle has its own pass line ($r); failing closed"
    return 1
}

# shellcheck disable=SC2086 # $all is a word list on purpose
"$runner" "$bd/ios-tests.xcresult" $all 2>&1 | tee "$bd/ios-tests.log"
rc=${PIPESTATUS[0]}
if [ "$rc" -eq 0 ]; then
    require_all_passed --log "$bd/ios-tests.log" && exit 0
    exit 1
fi

verdict_all="$(python3 -I "$here/ios-connect-retry.py" classify --log "$bd/ios-tests.log" \
    --xcresult "$bd/ios-tests.xcresult" --repo "$repo")"
verdict="$(printf '%s\n' "$verdict_all" | sed -n 1p)"
why="$(printf '%s\n' "$verdict_all" | sed -n 's/^WHY //p')"
case "$verdict" in
    "RETRY "*) missing="${verdict#RETRY }" ;;
    *)
        echo "ios-test: not retried ($verdict); failing with status $rc"
        exit "$rc"
        ;;
esac

[ -n "$why" ] || why="$missing (not complete)"
msg="ios-test INFRA RETRY (tools-07): $why; simulator rebooted; retrying once"
echo "::warning::$msg"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && echo "$msg" >> "$GITHUB_STEP_SUMMARY"

# Reboot, no erase: the hang is the runner connection, not simulator data, and
# every run reinstalls the app; an erase would add minutes for nothing.
if [ -n "${IOS_SIM_REBOOT:-}" ]; then
    $IOS_SIM_REBOOT || echo "::warning::simulator reboot command failed; retrying anyway"
else
    xcrun simctl shutdown all || true
    udid="$(xcrun simctl list devices -j | python3 -I "$here/ios-connect-retry.py" sim-udid 'iPhone 17' 27.2)" || udid=""
    if [ -n "$udid" ]; then
        xcrun simctl bootstatus "$udid" -b || echo "::warning::simulator boot failed; retrying anyway"
    else
        echo "::warning::iPhone 17 / iOS 27.2 not found by simctl; retrying anyway"
    fi
fi

# shellcheck disable=SC2086 # $missing is a word list on purpose
"$runner" "$bd/ios-tests-retry.xcresult" $missing 2>&1 | tee "$bd/ios-tests-retry.log"
rc2=${PIPESTATUS[0]}
if [ "$rc2" -eq 0 ]; then
    echo "ios-test: $missing passed on the retry"
    require_all_passed --log "$bd/ios-tests.log" --log "$bd/ios-tests-retry.log" && exit 0
    exit 1
fi

if grep -q "hung before establishing connection" "$bd/ios-tests-retry.log"; then
    echo "::error::ios-test: $missing runner never connected twice (retry exit $rc2)"
else
    echo "::error::ios-test: $missing failed on the retry (exit $rc2); first run: no connection"
fi
exit 1
