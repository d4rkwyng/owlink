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

# ios_targets_to_run <tag-run 0|1> <coreai 0|1> [<snapshot 0|1>]
# Prints the targets stage 6 runs, one line, space separated, or an empty
# line when none run. OwlinkSnapshotTests comes first when tag=1 or snapshot
# is 1 (the default, so a two-argument call still includes it). Then
# "OwlinkCoreTests OwlinkAITests" when tag=1 or coreai=1.
ios_targets_to_run() {
    local tag="$1" coreai="$2" snap="${3:-1}" out=""
    if [ "$tag" = 1 ] || [ "$snap" = 1 ]; then out="OwlinkSnapshotTests"; fi
    if [ "$tag" = 1 ] || [ "$coreai" = 1 ]; then
        if [ -n "$out" ]; then out="$out OwlinkCoreTests OwlinkAITests"
        else out="OwlinkCoreTests OwlinkAITests"; fi
    fi
    echo "$out"
}

# ios_tag_stamp_ok <stamp-file>: 0 only when the stamp shows all three iOS targets
# ran (ios_tests=ran, ios_core=ran, ios_ai=ran). A tag-time verify and a tag push
# need this; not-run, skipped or a missing line is a failure.
ios_tag_stamp_ok() {
    grep -q '^ios_tests=ran$' "$1" && grep -q '^ios_core=ran$' "$1" && grep -q '^ios_ai=ran$' "$1"
}
