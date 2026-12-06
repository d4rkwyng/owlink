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
#     Sources/, Package.swift and Package.resolved;
#   - the folder references ../Resources/AI and ../Resources/Preview (bundled
#     into the app and the snapshot target: the model catalog, preview assets),
#     so Resources/.
# Every top-level folder the generator references ('../X/...') must be in
# IOS_TEST_PREFIXES or in IOS_TEST_GEN_EXCLUDED; Scripts/verify-ios-trigger-check.sh
# fails if a new one appears in neither, so the list can't drift silently.
# It compiles NO path under Tests/: Tests/CedricCoreTests and Tests/CedricAITests
# belong to the OwlinkCoreTests and OwlinkAITests targets, which stage 6 does
# not run. So a Tests/-only diff does not trigger it. If the target ever gains a
# Tests/ group, add its prefix to IOS_TEST_TESTS_PREFIXES.
IOS_TEST_PREFIXES=("ios/" "Sources/" "Resources/" "Package.swift" "Package.resolved")
# Generator-referenced folders deliberately NOT triggers: Tests/ (the
# OwlinkCoreTests/OwlinkAITests groups; stage 6 runs only OwlinkSnapshotTests).
IOS_TEST_GEN_EXCLUDED=("Tests/")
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

# ios_coreai_needed: whether the iOS OwlinkCoreTests and OwlinkAITests must run
# in a day-to-day verify (HK-47 2026-12-05). Prints "needed: <why>" or
# "not-needed: <why>"; returns 0 when needed. Needed when the diff against the
# base touches ios/ or Tests/, or a changed Sources/ file has platform-conditional
# code (`#if os(iOS)`, `canImport(UIKit)`). Fail safe like ios_tests_needed.
# Tag-time verify never asks: it always runs all three targets.
IOS_COREAI_PREFIXES=("ios/" "Tests/")
IOS_COREAI_PLATFORM_RE='#if[^/]*(os\(iOS\)|canImport\(UIKit\))|#elseif[^/]*(os\(iOS\)|canImport\(UIKit\))'
ios_coreai_needed() {
    local base="${VERIFY_IOS_BASE:-origin/main}" head mb files f p
    if ! git rev-parse --verify -q "$base^{commit}" >/dev/null; then
        echo "needed: $base does not resolve"; return 0
    fi
    head="$(git rev-parse HEAD)"
    if ! mb="$(git merge-base "$base" HEAD 2>/dev/null)" || [ -z "$mb" ]; then
        echo "needed: no merge-base with $base"; return 0
    fi
    if [ "$mb" = "$head" ]; then
        echo "needed: HEAD is on $base (nothing to diff against)"; return 0
    fi
    if ! files="$(git diff --name-only "$base...HEAD" 2>/dev/null)"; then
        echo "needed: git diff against $base failed"; return 0
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        for p in "${IOS_COREAI_PREFIXES[@]}"; do
            case "$f" in "$p"*) echo "needed: $f changed"; return 0;; esac
        done
        case "$f" in
            Sources/*.swift)
                # The file as it is at HEAD (a deleted file has nothing to grep).
                if git cat-file -e "HEAD:$f" 2>/dev/null \
                    && git show "HEAD:$f" | grep -qE "$IOS_COREAI_PLATFORM_RE"; then
                    echo "needed: $f changed and has iOS-conditional code"; return 0
                fi;;
        esac
    done <<< "$files"
    echo "not-needed: no ios/ or Tests/ path and no iOS-conditional Sources file changed against $base"
    return 1
}

# verify_is_tag_run: 0 when this verify is the release/tag path: VERIFY_TAG=1
# (set by whoever runs verify for a release), or HEAD is exactly a tag (the
# detached checkout of a tag). Tag-time verify always runs all three iOS targets.
verify_is_tag_run() {
    [ "${VERIFY_TAG:-}" = "1" ] && return 0
    git describe --exact-match --tags HEAD >/dev/null 2>&1 && return 0
    return 1
}
