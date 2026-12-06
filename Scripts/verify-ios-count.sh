#!/bin/bash
# Scripts/verify-ios-count.sh: sourced by Scripts/verify.sh (stage 6) and by
# Scripts/verify-ios-count-check.sh. Defines functions; runs nothing.
#
# IOS_TEST_TARGETS is the set of test targets stage 6 runs. It must equal the
# -only-testing set of CI's ios-test job (.github/workflows/tests.yml);
# verify-ios-count-check.sh fails if they drift.
IOS_TEST_TARGETS=(OwlinkCoreTests OwlinkAITests OwlinkSnapshotTests)

# ios_count_log <xcodebuild-test-log>
# Prints "<xctest> <swifttesting> <total>" for the passed tests in the log.
#   XCTest:        one "Test Case '...' passed" line per test.
#   Swift Testing: the "Test run with N tests ... passed" summary line (N counts
#                  parameterized cases once per test, like the runner does).
# xcodebuild may print the XCTest result twice (build tool echo); only lines that
# start with "Test Case" are counted, never the "Test Suite" lines.
ios_count_log() {
    local log="$1" xc st
    xc="$(grep -cE "^Test [Cc]ase .* passed" "$log" || true)"
    st="$(grep -E "Test run with [0-9]+ tests? .*passed" "$log" \
        | grep -oE "Test run with [0-9]+" | grep -oE "[0-9]+$" \
        | awk '{ s += $1 } END { print s + 0 }' || true)"
    st="${st:-0}"
    echo "$xc $st $((xc + st))"
}
