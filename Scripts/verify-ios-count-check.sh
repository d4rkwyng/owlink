#!/bin/bash
# Scripts/verify-ios-count-check.sh: checks the iOS stage of Scripts/verify.sh.
#  1. verify runs the same test targets as CI's ios-test job (-only-testing set);
#  2. the iOS derived-data default is per work tree, not a shared cache;
#  3. the iOS test log is kept next to the stamp and per-target counts and the
#     .xctest hash are written to it;
#  4. ios_count_log counts XCTest and Swift Testing, and a log with one more test
#     counts exactly one more (the "+1 branch" case).
# Override VERIFY_SH / WORKFLOW / COUNT_SH to point at other copies.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
verify="${VERIFY_SH:-$root/Scripts/verify.sh}"
workflow="${WORKFLOW:-$root/.github/workflows/tests.yml}"
count_sh="${COUNT_SH:-$root/Scripts/verify-ios-count.sh}"
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (got $1, want $2)"; fails=$((fails+1)); fi; }

# 1. target sets
ci_set="$(grep -E '^\s*-only-testing:' "$workflow" | grep -oE 'only-testing:[A-Za-z]+' | cut -d: -f2 | sort -u | tr '\n' ' ')"
if [ -f "$count_sh" ]; then
    # shellcheck source=verify-ios-count.sh
    . "$count_sh"
    verify_set="$(printf '%s\n' "${IOS_TEST_TARGETS[@]}" | sort -u | tr '\n' ' ')"
else
    verify_set="<no $count_sh>"
fi
[ "$ci_set" = "$verify_set" ]; check $? 0 "verify test targets == CI targets (CI: $ci_set; verify: $verify_set)"

# 2. derived data is per tree
grep -qE 'VERIFY_IOS_DD:-\$HOME|owlink-verify-ios-dd\}' "$verify"; check $? 1 "iOS derived-data default is not a shared \$HOME cache"

# 3. log kept, counts and hash in the stamp
grep -q 'verify-stamps' "$verify" && grep -q '\.ios\.log' "$verify"; check $? 0 "iOS test log is kept next to the stamp"
grep -q 'rm -f "\$IOS_TLOG"' "$verify"; check $? 1 "iOS test log is not deleted"
grep -q 'ios_tests_\$tgt=' "$verify"; check $? 0 "stamp records ios_tests_<target>=N"
grep -q 'ios_xctest_hash_\$tgt=' "$verify"; check $? 0 "stamp records the built .xctest hash"

# 4. counter
if [ -f "$count_sh" ]; then
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    mk() { # <xctest count> <swift testing count> <out>
        local i; : > "$3"
        echo "Test Suite 'Selected tests' started" >> "$3"
        for ((i = 1; i <= $1; i++)); do
            printf "Test Case '-[OwlinkSnapshotTests.FooTests testCase%d]' passed (0.010 seconds).\n" "$i" >> "$3"
        done
        echo "Test Suite 'FooTests' passed at 2026-12-05." >> "$3"
        if [ "$2" -gt 0 ]; then echo "✔ Test run with $2 tests in 3 suites passed after 1.5 seconds." >> "$3"; fi
    }
    mk 609 0 "$tmp/base.log"; mk 610 0 "$tmp/plus1.log"; mk 610 2163 "$tmp/both.log"
    check "$(ios_count_log "$tmp/base.log")" "609 0 609" "counter: 609 XCTest"
    check "$(ios_count_log "$tmp/plus1.log")" "610 0 610" "counter: +1 test gives 610"
    check "$(ios_count_log "$tmp/both.log")" "610 2163 2773" "counter: XCTest plus Swift Testing"
    : > "$tmp/empty.log"
    check "$(ios_count_log "$tmp/empty.log")" "0 0 0" "counter: empty log is 0"
else
    echo "FAIL counter: $count_sh missing"; fails=$((fails+1))
fi

[ "$fails" = 0 ] && echo "verify-ios-count-check: all ok" || { echo "verify-ios-count-check: $fails FAILED"; exit 1; }
