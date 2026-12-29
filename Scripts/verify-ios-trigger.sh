#!/bin/bash
# Scripts/verify-ios-trigger.sh: sourced by Scripts/verify.sh (stage 6) and by
# Scripts/verify-ios-trigger-check.sh. Defines ios_tests_needed,
# ios_coreai_needed and ios_stage_plan; runs nothing.
#
# ios_tests_needed prints one line, "needed: <why>" or "not-needed: <why>", and
# returns 0 when OwlinkSnapshotTests must run, 1 when they need not.
# A diff that lists an IOS_GATE_FILES path (exact, case-insensitive) makes both
# ios_tests_needed and ios_coreai_needed return 0: a change to the gate runs
# the gate (Snapshot, Core, and AI).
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
# belong to the OwlinkCoreTests and OwlinkAITests targets. A Tests/-only diff
# does not trigger Snapshot, but it does run Core/AI via ios_stage_plan.
# If OwlinkSnapshotTests ever gains a Tests/ group, add its prefix to
# IOS_TEST_TESTS_PREFIXES.
IOS_TEST_PREFIXES=("ios/" "Sources/" "Resources/" "Package.swift" "Package.resolved")
# Generator-referenced folders deliberately NOT Snapshot triggers: Tests/
# (the OwlinkCoreTests/OwlinkAITests groups). A Tests/ change still runs
# Core/AI via ios_stage_plan.
IOS_TEST_GEN_EXCLUDED=("Tests/")
IOS_TEST_TESTS_PREFIXES=()
# Exact paths, not prefixes. Scripts/a.sh and Scripts/verify-stamp.sh stay
# not-needed. Case-insensitive, like the prefix test.
IOS_GATE_FILES=("Scripts/verify.sh" "Scripts/verify-ios-trigger.sh" "Scripts/verify-ios-count.sh")

# 0 when $1 is one of IOS_GATE_FILES (exact path, case-insensitive).
ios_path_is_gate_file() {
    local lp g
    lp="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    for g in "${IOS_GATE_FILES[@]}"; do
        g="$(printf '%s' "$g" | tr '[:upper:]' '[:lower:]')"
        [ "$lp" = "$g" ] && return 0
    done
    return 1
}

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
    # --no-renames: a rename lists BOTH paths (default rename detection lists
    # only the destination, so moving a file out of ios/ was invisible).
    # -z with core.quotepath=false: raw NUL-separated paths, never git's
    # quoted form ("ios/caf\303\251.swift"), which fails every prefix test.
    # The diff goes through a file, not a pipe, so its status is checked.
    local tmp n=0 lp
    tmp="$(mktemp)" || { echo "needed: mktemp failed"; return 0; }
    if ! git -c core.quotepath=false diff --no-renames --name-only -z "$base...HEAD" > "$tmp" 2>/dev/null; then
        rm -f "$tmp"; echo "needed: git diff against $base failed"; return 0
    fi
    while IFS= read -r -d '' f; do
        n=$((n + 1))
        # Uncertain: an empty name, or a name still in git's quoted form.
        case "$f" in
            ""|\"*) rm -f "$tmp"; echo "needed: unparseable path in the diff ($f)"; return 0;;
        esac
        if ios_path_is_gate_file "$f"; then
            rm -f "$tmp"; echo "needed: $f changed (iOS gate script)"; return 0
        fi
        # Lowercased for the prefix test: a case-insensitive volume maps Ios/ to ios/.
        lp="$(printf '%s' "$f" | tr '[:upper:]' '[:lower:]')"
        for p in "${IOS_TEST_PREFIXES[@]}" ${IOS_TEST_TESTS_PREFIXES[@]+"${IOS_TEST_TESTS_PREFIXES[@]}"}; do
            p="$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')"
            case "$lp" in "$p"*) rm -f "$tmp"; echo "needed: $f changed"; return 0;; esac
        done
    done < "$tmp"
    # Bytes but no complete NUL-terminated name: not parseable.
    if [ "$n" = 0 ] && [ -s "$tmp" ]; then
        rm -f "$tmp"; echo "needed: diff output could not be parsed"; return 0
    fi
    rm -f "$tmp"
    echo "not-needed: no iOS-compiled path changed against $base"
    return 1
}

# ios_coreai_needed: whether the iOS OwlinkCoreTests and OwlinkAITests must run
# in a day-to-day verify (HK-47 2026-12-05). Prints "needed: <why>" or
# "not-needed: <why>"; returns 0 when needed. Needed when the diff against the
# base touches ios/ or Tests/, or a changed Sources/ file has, or had at the
# merge-base, platform-conditional code (`#if os(iOS)`, `canImport(UIKit)`), or lists an IOS_GATE_FILES path.
# Fail safe like ios_tests_needed.
# Tag-time verify never asks: it always runs all three targets.
IOS_COREAI_PREFIXES=("ios/" "Tests/")
IOS_COREAI_PLATFORM_RE='#if[^/]*(os\(iOS\)|canImport\(UIKit\))|#elseif[^/]*(os\(iOS\)|canImport\(UIKit\))'
ios_coreai_needed() {
    local base="${VERIFY_IOS_BASE:-origin/main}" head mb f p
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
    # Same rules as ios_tests_needed: raw NUL-separated paths (core.quotepath=false,
    # -z), because git's quoted form of a non-ASCII name ("ios/caf\303\251.swift")
    # fails every prefix test and answered not-needed (astra-171); --no-renames so
    # a move out of ios/ or Tests/ lists both paths; status checked via a file.
    local tmp n=0
    tmp="$(mktemp)" || { echo "needed: mktemp failed"; return 0; }
    if ! git -c core.quotepath=false diff --no-renames --name-only -z "$base...HEAD" > "$tmp" 2>/dev/null; then
        rm -f "$tmp"; echo "needed: git diff against $base failed"; return 0
    fi
    while IFS= read -r -d '' f; do
        n=$((n + 1))
        case "$f" in
            ""|\"*) rm -f "$tmp"; echo "needed: unparseable path in the diff ($f)"; return 0;;
        esac
        if ios_path_is_gate_file "$f"; then
            rm -f "$tmp"; echo "needed: $f changed (iOS gate script)"; return 0
        fi
        for p in "${IOS_COREAI_PREFIXES[@]}"; do
            case "$f" in "$p"*) rm -f "$tmp"; echo "needed: $f changed"; return 0;; esac
        done
        case "$f" in
            Sources/*.swift)
                # The file at HEAD, and as it was at the merge-base: a change that removes the last
                # iOS-conditional code, or the file, changes what iOS compiles too (astra-705).
                # No `grep -q` here (tools-sigpipe-01): grep -q exits on the first match, git show
                # then dies of SIGPIPE (141) on a file bigger than the pipe buffer, and verify.sh's
                # pipefail turns that into "no match" (iOS Core/AI skipped). Plain grep reads it all.
                for p in "$head" "$mb"; do
                    if git cat-file -e "$p:$f" 2>/dev/null \
                        && git show "$p:$f" | grep -E "$IOS_COREAI_PLATFORM_RE" >/dev/null; then
                        rm -f "$tmp"; echo "needed: $f changed and has, or had, iOS-conditional code"; return 0
                    fi
                done;;
        esac
    done < "$tmp"
    if [ "$n" = 0 ] && [ -s "$tmp" ]; then
        rm -f "$tmp"; echo "needed: diff output could not be parsed"; return 0
    fi
    rm -f "$tmp"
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

# ios_stage_plan <tag-run 0|1>
# Composes stage 6. Call it directly (not in a command substitution) so these
# globals survive:
#   IOS_PLAN_WHY      the line ios_tests_needed printed
#   IOS_PLAN_CWHY     the line ios_coreai_needed printed
#   IOS_PLAN_SNAP     1 when OwlinkSnapshotTests is needed, else 0
#   IOS_PLAN_COREAI   1 when OwlinkCoreTests and OwlinkAITests are needed, else 0
#   IOS_PLAN_TARGETS  space-separated target list, empty when nothing runs
# Snapshot and Core/AI are independent: a Tests/-only diff is SNAP=0 and
# COREAI=1. A tag run (argument 1) forces both on. If ios_targets_to_run is
# missing, fail safe with all three targets.
ios_stage_plan() {
    local tag="${1:-0}" why need cwhy cneed snap coreai
    why="$(ios_tests_needed)" && need=0 || need=$?
    cwhy="$(ios_coreai_needed)" && cneed=0 || cneed=$?
    # Fail safe: only an exact status 1 means "not needed"; any other status (an error) runs the target.
    if [ "$tag" = 1 ] || [ "$need" != 1 ]; then snap=1; else snap=0; fi
    if [ "$tag" = 1 ] || [ "$cneed" != 1 ]; then coreai=1; else coreai=0; fi
    IOS_PLAN_WHY="$why"
    IOS_PLAN_CWHY="$cwhy"
    IOS_PLAN_SNAP=$snap
    IOS_PLAN_COREAI=$coreai
    if declare -F ios_targets_to_run >/dev/null 2>&1; then
        IOS_PLAN_TARGETS="$(ios_targets_to_run "$tag" "$coreai" "$snap")" \
            || IOS_PLAN_TARGETS="OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests"
    else
        IOS_PLAN_TARGETS="OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests"
    fi
    # Empty-plan guard: something is needed but the formatter printed nothing (rc 0): run everything.
    if [ -z "$IOS_PLAN_TARGETS" ] && { [ "$snap" = 1 ] || [ "$coreai" = 1 ]; }; then
        IOS_PLAN_TARGETS="OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests"
    fi
}
