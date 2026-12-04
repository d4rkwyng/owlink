#!/bin/bash
# Scripts/verify-ios-trigger.sh: sourced by Scripts/verify.sh (stage 6) and by
# Scripts/verify-ios-trigger-check.sh. Defines ios_tests_needed; runs nothing.
#
# ios_tests_needed prints one line, "needed: <why>" or "not-needed: <why>", and
# returns 0 when OwlinkSnapshotTests must run, 1 when they need not.
#
# What the OwlinkSnapshotTests target compiles (ios/Scripts/gen-xcodeproj.py,
# checked against ios/Owlink.xcodeproj/project.pbxproj):
#   - ios/Owlink and ios/OwlinkSnapshotTests (synchronized groups), so ios/;
#   - the CedricCore and CedricAI products of the local package "..", so
#     Sources/, Package.swift and Package.resolved.
# It compiles NO path under Tests/: Tests/CedricCoreTests and Tests/CedricAITests
# belong to the OwlinkCoreTests and OwlinkAITests targets, which stage 6 does
# not run. So a Tests/-only diff does not trigger it. If the target ever gains a
# Tests/ group, add its prefix to IOS_TEST_TESTS_PREFIXES.
IOS_TEST_PREFIXES=("ios/" "Sources/" "Package.swift" "Package.resolved")
IOS_TEST_TESTS_PREFIXES=()

ios_tests_needed() {
    # Fail safe: anything we cannot compute means run the tests.
    local base="${VERIFY_IOS_BASE:-origin/main}" head mb files f p
    if ! git rev-parse --verify -q "$base^{commit}" >/dev/null; then
        echo "needed: $base does not resolve"; return 0
    fi
    head="$(git rev-parse HEAD)"
    if ! mb="$(git merge-base "$base" HEAD 2>/dev/null)" || [ -z "$mb" ]; then
        echo "needed: no merge-base with $base"; return 0
    fi
    # HEAD is $base or an ancestor of it (verifying main, or a tag on it).
    if [ "$mb" = "$head" ]; then
        echo "needed: HEAD is on $base (nothing to diff against)"; return 0
    fi
    if ! files="$(git diff --name-only "$base...HEAD" 2>/dev/null)"; then
        echo "needed: git diff against $base failed"; return 0
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        for p in "${IOS_TEST_PREFIXES[@]}" ${IOS_TEST_TESTS_PREFIXES[@]+"${IOS_TEST_TESTS_PREFIXES[@]}"}; do
            case "$f" in "$p"*) echo "needed: $f changed"; return 0;; esac
        done
    done <<< "$files"
    echo "not-needed: no iOS-compiled path changed against $base"
    return 1
}
