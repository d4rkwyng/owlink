#!/bin/bash
# Scripts/verify-ios-count-check.sh: checks the iOS stage of Scripts/verify.sh.
#  1. verify runs the same test targets as CI's ios-test job (-only-testing set);
#  2. the iOS derived-data default is per work tree, not a shared cache;
#  3. the iOS test log is kept next to the stamp and per-target counts and the
#     .xctest hash are written to it;
#  4. ios_count_log counts XCTest and Swift Testing, and a log with one more test
#     counts exactly one more (the "+1 branch" case).
#  5. Core/AI trigger (day-to-day): Sources-only diff without iOS-conditional code
#     is not-run; ios/, Tests/ or `#if os(iOS)` runs them; the stamp says
#     ios_core=/ios_ai= explicitly;
#  6. tag path: VERIFY_TAG=1 or HEAD at a tag is a tag run, a tag run runs all
#     three targets, and a not-run stamp fails verify and the pre-push tag check.
#  7. astra-484: ios_targets_to_run takes a snapshot flag, so Core/AI can run
#     without Snapshot. verify.sh calls ios_stage_plan (not ios_coreai_needed)
#     and sets ios_tests=ran only for OwlinkSnapshotTests.
# Override VERIFY_SH / WORKFLOW / COUNT_SH / TRIGGER_SH / HOOK to point at other copies.
set -u
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
# Hermetic: a VERIFY_IOS_BASE set by the caller for the real iOS stage must not reach the scratch repos below.
unset VERIFY_IOS_BASE
root="$(cd "$(dirname "$0")/.." && pwd)"
verify="${VERIFY_SH:-$root/Scripts/verify.sh}"
workflow="${WORKFLOW:-$root/.github/workflows/tests.yml}"
count_sh="${COUNT_SH:-$root/Scripts/verify-ios-count.sh}"
trigger_sh="${TRIGGER_SH:-$root/Scripts/verify-ios-trigger.sh}"
hook="${HOOK:-$root/.githooks/pre-push}"
# Fail closed (astra-482): an empty or missing temp dir would make `cd ""` stay in the caller's
# checkout, where the git commit/update-ref/checkout below would run.
mkdtemp() { local d; d="$(mktemp -d)" && [ -n "$d" ] && [ -d "$d" ] || { echo "FAIL mktemp -d failed; not touching the current directory" >&2; exit 1; }; printf '%s' "$d"; }
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (got $1, want $2)"; fails=$((fails+1)); fi; }

# 1. target sets
# Since tools-07 the ios-test step runs Scripts/ci/ios-connect-retry.sh, whose `all=` line names the
# bundles (and ios-connect-retry.py's DEFAULT_BUNDLES must match it). Read the set from there when the
# workflow calls it; otherwise from the workflow's -only-testing lines. Fails closed: an empty set never matches.
ci_driver="$root/Scripts/ci/ios-connect-retry.sh"
ci_py="$root/Scripts/ci/ios-connect-retry.py"
if grep -q 'Scripts/ci/ios-connect-retry.sh' "$workflow"; then
    ci_set="$(grep -E '^all="' "$ci_driver" 2>/dev/null | head -1 | cut -d'"' -f2 | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')"
    py_set="$(grep -E '^DEFAULT_BUNDLES = ' "$ci_py" 2>/dev/null | grep -oE '"[A-Za-z]+"' | tr -d '"' | sort -u | tr '\n' ' ')"
    if [ "$py_set" = "$ci_set" ]; then same=0; else same=1; fi
    check "$same" 0 "ios-connect-retry.py DEFAULT_BUNDLES == the driver's bundles (py: $py_set; driver: $ci_set)"
else
    ci_set="$(grep -E '^\s*-only-testing:' "$workflow" | grep -oE 'only-testing:[A-Za-z]+' | cut -d: -f2 | sort -u | tr '\n' ' ')"
fi
[ -n "$ci_set" ] || ci_set="<none found>"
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
    tmp="$(mkdtemp)" || exit 1; trap 'rm -rf "$tmp"' EXIT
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

# 5. Core/AI trigger and 6. tag path
have() { declare -F "$1" >/dev/null; }
# shellcheck source=verify-ios-trigger.sh
. "$trigger_sh"
grep -q 'ios_core=\$IOS_CORE' "$verify" && grep -q 'ios_ai=\$IOS_AI' "$verify"; check $? 0 "stamp records ios_core= and ios_ai= explicitly"
grep -q 'tag-time verify FAILED' "$verify"; check $? 0 "tag-time verify fails when a target did not run"
if have ios_coreai_needed; then
    t2="$(mkdtemp)" || exit 1; trap 'rm -rf "$tmp" "$t2"' EXIT
    ( cd "$t2" && git init -q -b main && git config user.email t@t && git config user.name t
      mkdir -p docs ios/Owlink Sources/CedricCore Tests/CedricCoreTests
      for f in docs/a.md ios/Owlink/A.swift Sources/CedricCore/Plain.swift Sources/CedricCore/Plat.swift Tests/CedricCoreTests/A.swift; do echo 0 > "$f"; done
      git add -A && git commit -q -m base && git update-ref refs/remotes/origin/main HEAD )
    cz() { # name want files... ; the file written gets $CONTENT
        local name="$1" want="$2" f; shift 2
        ( cd "$t2" && git checkout -q -B work origin/main
          for f in "$@"; do mkdir -p "$(dirname "$f")"; printf '%s\n' "${CONTENT:-$RANDOM}" >> "$f"; done
          git add -A && git commit -q -m c && ios_coreai_needed >/dev/null ); check $? "$want" "$name"
    }
    cz "docs-only diff -> Core/AI not-run" 1 docs/a.md
    cz "Sources diff without platform code -> Core/AI not-run" 1 Sources/CedricCore/Plain.swift
    CONTENT='#if os(iOS)' cz "Sources diff with #if os(iOS) -> Core/AI run" 0 Sources/CedricCore/Plat.swift
    CONTENT='#if canImport(UIKit)' cz "Sources diff with canImport(UIKit) -> Core/AI run" 0 Sources/CedricCore/Plat.swift
    cz "ios/ diff -> Core/AI run" 0 ios/Owlink/A.swift
    cz "Tests/ diff -> Core/AI run" 0 Tests/CedricCoreTests/A.swift
    # tag detection
    ( cd "$t2" && git checkout -q -B work origin/main 2>&1 && unset VERIFY_TAG && verify_is_tag_run ); check $? 1 "plain branch is not a tag run"
    ( cd "$t2" && VERIFY_TAG=1 verify_is_tag_run ); check $? 0 "VERIFY_TAG=1 is a tag run"
    ( cd "$t2" && git checkout -q -B untagged origin/main && [ -z "$(git tag --points-at HEAD)" ] && VERIFY_TAG=1 verify_is_tag_run ); check $? 0 "VERIFY_TAG=1 on a commit with no tag yet is a tag run"
    ( cd "$t2" && git tag v0.0.1 && unset VERIFY_TAG && verify_is_tag_run ); check $? 0 "HEAD exactly at a tag is a tag run"
else
    for n in "docs-only" "Sources plain" "Sources #if os(iOS)" "ios/" "Tests/" "VERIFY_TAG" "at a tag"; do echo "FAIL Core/AI trigger / tag detection missing: $n"; fails=$((fails+1)); done
fi
if [ -f "$count_sh" ] && have ios_targets_to_run; then
    check "$(ios_targets_to_run 0 0)" "OwlinkSnapshotTests" "day-to-day, no Core/AI need: Snapshot only"
    check "$(ios_targets_to_run 0 1)" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "day-to-day, Core/AI needed: all three"
    check "$(ios_targets_to_run 1 0)" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "tag run: all three even without a Core/AI diff"
    check "$(ios_targets_to_run 0 1 0)" "OwlinkCoreTests OwlinkAITests" "astra-484 coreai without snapshot: Core and AI only"
    check "$(ios_targets_to_run 0 0 0)" "" "astra-484 neither flag: no targets"
    check "$(ios_targets_to_run 0 0 1)" "OwlinkSnapshotTests" "astra-484 snapshot flag only: OwlinkSnapshotTests"
    check "$(ios_targets_to_run 1 0 0)" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "astra-484 tag run forces all three even when both flags are 0"
    st="$(mkdtemp)" || exit 1
    printf 'ios_tests=ran\nios_core=not-run\nios_ai=not-run\n' > "$st/dev"
    printf 'ios_tests=ran\nios_core=ran\nios_ai=ran\n' > "$st/tag"
    ios_tag_stamp_ok "$st/dev"; check $? 1 "tag stamp check: not-run fails"
    ios_tag_stamp_ok "$st/tag"; check $? 0 "tag stamp check: all ran passes"
    rm -rf "$st"
else
    for n in "targets 0 0" "targets 0 1" "targets tag" "targets 0 1 0" "targets 0 0 0" "targets 0 0 1" "targets 1 0 0" "tag stamp not-run" "tag stamp ran"; do echo "FAIL missing: $n"; fails=$((fails+1)); done
fi
# astra-484: non-comment lines. Stage 6 calls ios_stage_plan; Core/AI stays
# inside that function. ios_tests=ran is the OwlinkSnapshotTests arm only.
grep -vE '^[[:space:]]*#' "$verify" | grep -q 'ios_stage_plan'; check $? 0 "astra-484 verify.sh calls ios_stage_plan"
grep -vE '^[[:space:]]*#' "$verify" | grep -q 'ios_coreai_needed'; check $? 1 "astra-484 verify.sh does not call ios_coreai_needed directly"
grep -vE '^[[:space:]]*#' "$verify" | grep -q 'iOS tests (.*IOS_TEST_TARGETS'; check $? 1 "astra-484 stage 6 header does not name the static target list"
grep -vE '^[[:space:]]*#' "$verify" | grep -q 'iOS targets planned: \${IOS_PLAN_TARGETS'; check $? 0 "astra-484 stage 6 prints the planned targets"
grep -q 'OwlinkSnapshotTests) IOS_TESTS=ran' "$verify"; check $? 0 "astra-484 ios_tests=ran is set only under OwlinkSnapshotTests"
# pre-push on a tag push, in a throwaway repo
t3="$(mkdtemp)" || exit 1; trap 'rm -rf "$tmp" "${t2:-}" "$t3"' EXIT
( cd "$t3" && git init -q -b main && git config user.email t@t && git config user.name t && echo a > f && git add f && git commit -q -m one )
sha="$(git -C "$t3" rev-parse HEAD)"; tree="$(git -C "$t3" rev-parse "$sha^{tree}")"; mkdir -p "$t3/.git/verify-stamps"
zeros=0000000000000000000000000000000000000000
tagpush() { ( cd "$t3" && printf 'refs/tags/v1 %s refs/tags/v1 %s\n' "$sha" "$zeros" | bash "$hook" origin x >/dev/null 2>&1 ); }
branchpush() { ( cd "$t3" && printf 'refs/heads/x %s refs/heads/x %s\n' "$sha" "$zeros" | bash "$hook" origin x >/dev/null 2>&1 ); }
printf 'sha=%s\nclean=1\ntree=%s\nios_tests=ran\nios_core=not-run\nios_ai=not-run\n' "$sha" "$tree" > "$t3/.git/verify-stamps/$sha"
tagpush; check $? 1 "pre-push: tag push with ios_core=not-run is refused"
( cd "$t3" && printf 'refs/tags/v1 %s refs/tags/v1 %s\n' "$sha" "$zeros" | bash "$hook" origin x 2>&1 ) | grep -q 'VERIFY_TAG=1'; check $? 0 "pre-push: tag refusal says to re-run verify with VERIFY_TAG=1"
branchpush; check $? 0 "pre-push: branch push with ios_core=not-run is accepted"
printf 'sha=%s\nclean=1\ntree=%s\nios_build=ran\nios_tests=ran\nios_core=ran\nios_ai=ran\nverify_kind=dev\n' "$sha" "$tree" > "$t3/.git/verify-stamps/$sha"
tagpush; check $? 1 "pre-push: tag push with all three ran but no VERIFY_TAG=1 is refused, as release-candidate.sh does"
printf 'sha=%s\nclean=1\ntree=%s\nios_build=ran\nios_tests=ran\nios_core=ran\nios_ai=ran\nverify_kind=tag\n' "$sha" "$tree" > "$t3/.git/verify-stamps/$sha"
tagpush; check $? 0 "pre-push: tag push with a VERIFY_TAG=1 stamp and all three ran is accepted"

[ "$fails" = 0 ] && echo "verify-ios-count-check: all ok" || { echo "verify-ios-count-check: $fails FAILED"; exit 1; }
