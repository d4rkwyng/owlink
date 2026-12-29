#!/bin/bash
# Scripts/verify-ios-trigger-check.sh: checks ios_tests_needed (verify.sh stage 6)
# in a throwaway repo with a fake origin/main, and ios_stage_plan's target list
# (astra-484).
set -u
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
# Hermetic: verify.sh runs this check with the caller's environment; a VERIFY_IOS_BASE set for the real iOS stage
# (a ref that does not exist in the scratch repo below) would make every case answer "needed".
unset VERIFY_IOS_BASE
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=verify-ios-trigger.sh
. "$here/verify-ios-trigger.sh"
# shellcheck source=verify-ios-count.sh
. "$here/verify-ios-count.sh"
# Drift guard: every top-level folder ios/Scripts/gen-xcodeproj.py references
# as ../X/ must be a trigger prefix or a deliberate exclusion.
gen="$here/../ios/Scripts/gen-xcodeproj.py"
drift=0
if [ ! -f "$gen" ]; then echo "FAIL generator not found: $gen"; drift=1
else
    for top in $(grep -oE '\.\./[A-Za-z0-9_.-]+/' "$gen" | sed 's|^\.\./||' | sort -u); do
        covered=0
        for p in "${IOS_TEST_PREFIXES[@]}" "${IOS_TEST_GEN_EXCLUDED[@]}"; do [ "$p" = "$top" ] && covered=1; done
        if [ $covered = 1 ]; then echo "ok   generator path ../$top is covered"; else echo "FAIL generator path ../$top is neither a trigger nor excluded"; drift=1; fi
    done
fi
# astra-470-l1: IOS_GATE_FILES is a hand list. Every Scripts/*.sh that verify.sh sources or runs
# (comment lines ignored) must be in IOS_GATE_FILES or in VERIFY_SH_EXEMPT below, else a change
# to that script would skip the iOS stage. VERIFY_SH_UNDER_TEST overrides the file scanned.
# Exempt = runs only in the macOS stages or after them, deliberately not an iOS trigger:
#   Scripts/test.sh                 stages 1-2 (macOS build and suite); its own changes are not iOS changes
#   Scripts/appcast-notes-check.sh  stage 3 release-script check
#   Scripts/release-candidate.sh    stage 3 release-script self-test
#   Scripts/mac-jobs-needed.sh, bundle-app.sh, sign-adhoc.sh, owl-check-bundle.sh
#                                   stage 4b, the macOS release build
#   Scripts/verify-stamp.sh         writes the stamp; the astra-470 cases above pin it as not-needed
VERIFY_SH_EXEMPT=("Scripts/test.sh" "Scripts/appcast-notes-check.sh" "Scripts/release-candidate.sh" "Scripts/verify-stamp.sh"
    "Scripts/mac-jobs-needed.sh" "Scripts/bundle-app.sh" "Scripts/sign-adhoc.sh" "Scripts/owl-check-bundle.sh")
vsh="${VERIFY_SH_UNDER_TEST:-$here/verify.sh}"
if [ ! -f "$vsh" ]; then echo "FAIL verify.sh not found: $vsh"; drift=1
else
    vcalled="$(grep -vE '^[[:space:]]*#' "$vsh" | grep -oE 'Scripts/[A-Za-z0-9_.-]+\.sh' | sort -u)"
    [ -n "$vcalled" ] || { echo "FAIL found no Scripts/*.sh in $vsh (scan broken?)"; drift=1; }
    for s in $vcalled; do
        covered=0
        for p in "${IOS_GATE_FILES[@]}" "${VERIFY_SH_EXEMPT[@]}"; do [ "$p" = "$s" ] && covered=1; done
        if [ $covered = 1 ]; then echo "ok   verify.sh script $s is a gate file or exempt"; else echo "FAIL verify.sh runs $s: neither in IOS_GATE_FILES nor VERIFY_SH_EXEMPT"; drift=1; fi
    done
fi
# astra-484: no whole test target is Mac-only. Every Package.swift .testTarget
# name must have a sync('<name>', '../Tests/<name>' ...) line in
# gen-xcodeproj.py, so a Tests/<name> change is a Core/AI trigger only for a
# target iOS compiles. Fail closed if no .testTarget( is found. Per-file
# MAC_ONLY_TESTS exclusions are deliberately not part of the trigger.
pkg="$here/../Package.swift"
if [ ! -f "$pkg" ] || [ ! -f "$gen" ]; then
    echo "FAIL test-target drift guard: missing Package.swift or gen-xcodeproj.py"; drift=1
else
    tt_names="$(awk '
        BEGIN { grab = 0 }
        /\.testTarget[[:space:]]*\(/ {
            grab = 1
            if ($0 ~ /name:[[:space:]]*"/) {
                s = $0
                sub(/^.*name:[[:space:]]*"/, "", s)
                sub(/".*$/, "", s)
                print s
                grab = 0
            }
            next
        }
        grab && /name:[[:space:]]*"/ {
            s = $0
            sub(/^.*name:[[:space:]]*"/, "", s)
            sub(/".*$/, "", s)
            print s
            grab = 0
        }
    ' "$pkg")"
    if [ -z "$tt_names" ]; then
        echo "FAIL no .testTarget( found in Package.swift"; drift=1
    else
        for tname in $tt_names; do
            if grep -q "sync('${tname}', '../Tests/${tname}'" "$gen"; then
                echo "ok   test target ${tname} is compiled for iOS (so a Tests/${tname} change is a Core/AI trigger)"
            else
                echo "FAIL test target ${tname} is not compiled for iOS (no sync('${tname}', '../Tests/${tname}' ...) in gen-xcodeproj.py)"; drift=1
            fi
        done
    fi
fi
# Fail closed: with no usable temp dir, `cd ""` would stay in the caller's checkout and the
# git init/commit/update-ref below would run there (astra-202).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not touching the current directory"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || { echo "FAIL cd $tmp failed"; exit 1; }
git init -q -b main && git config user.email t@t && git config user.name t
mkdir -p docs ios/Owlink Sources/CedricCore Tests/CedricCoreTests Tests/CedricAITests Scripts
for f in docs/a.md ios/Owlink/A.swift Sources/CedricCore/A.swift Tests/CedricCoreTests/A.swift Tests/CedricAITests/A.swift Scripts/a.sh; do echo 0 > "$f"; done
git add -A && git commit -q -m base && git update-ref refs/remotes/origin/main HEAD
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (got $1, want $2)"; fails=$((fails+1)); fi; }
case_() { # name want-rc file...
    local name="$1" want="$2" f out rc; shift 2
    git checkout -q -B work origin/main
    for f in "$@"; do mkdir -p "$(dirname "$f")"; echo "$RANDOM" >> "$f"; done
    git add -A && git commit -q -m c
    out="$(ios_tests_needed)"; rc=$?
    echo "     -> $out"; check "$rc" "$want" "$name"
}
# case_ calls ios_tests_needed only. Same shape for ios_coreai_needed.
case_coreai() { # name want-rc file...
    local name="$1" want="$2" f out rc; shift 2
    git checkout -q -B work origin/main
    for f in "$@"; do mkdir -p "$(dirname "$f")"; echo "$RANDOM" >> "$f"; done
    git add -A && git commit -q -m c
    out="$(ios_coreai_needed)"; rc=$?
    echo "     -> $out"; check "$rc" "$want" "$name"
}
# case_plan calls ios_stage_plan 0 in this shell (globals must survive).
case_plan() { # name want-targets file...
    local name="$1" want="$2" f; shift 2
    git checkout -q -B work origin/main
    for f in "$@"; do mkdir -p "$(dirname "$f")"; echo "$RANDOM" >> "$f"; done
    git add -A && git commit -q -m c
    ios_stage_plan 0
    echo "     -> snap=$IOS_PLAN_SNAP coreai=$IOS_PLAN_COREAI targets=$IOS_PLAN_TARGETS"
    check "$IOS_PLAN_TARGETS" "$want" "$name"
}
case_ "docs-only diff -> not-needed" 1 docs/a.md
case_ "Scripts-only diff -> not-needed" 1 Scripts/a.sh
case_ "ios/ diff -> ran" 0 ios/Owlink/A.swift
case_ "Sources/ diff -> ran" 0 Sources/CedricCore/A.swift
case_ "Package.swift diff -> ran" 0 Package.swift
case_ "Resources/AI/models.json diff -> ran (bundled into the snapshot target)" 0 Resources/AI/models.json
case_ "Tests/CedricCoreTests diff -> Snapshot not needed" 1 Tests/CedricCoreTests/A.swift
case_coreai "Tests/CedricCoreTests diff -> Core/AI needed" 0 Tests/CedricCoreTests/A.swift
# astra-470: a change to an iOS gate script runs Snapshot and Core/AI.
# Unrelated Scripts/ paths, including Scripts/verify-stamp.sh, stay not-needed.
case_ "astra-470 Scripts/verify.sh -> needed" 0 Scripts/verify.sh
case_coreai "astra-470 Scripts/verify.sh -> coreai needed" 0 Scripts/verify.sh
case_ "astra-470 Scripts/verify-ios-trigger.sh -> needed" 0 Scripts/verify-ios-trigger.sh
case_coreai "astra-470 Scripts/verify-ios-trigger.sh -> coreai needed" 0 Scripts/verify-ios-trigger.sh
case_ "astra-470 Scripts/verify-ios-count.sh -> needed" 0 Scripts/verify-ios-count.sh
case_coreai "astra-470 Scripts/verify-ios-count.sh -> coreai needed" 0 Scripts/verify-ios-count.sh
case_ "astra-470 Scripts/a.sh -> not-needed" 1 Scripts/a.sh
case_coreai "astra-470 Scripts/a.sh -> coreai not-needed" 1 Scripts/a.sh
case_ "astra-470 Scripts/verify-stamp.sh -> not-needed" 1 Scripts/verify-stamp.sh
case_coreai "astra-470 Scripts/verify-stamp.sh -> coreai not-needed" 1 Scripts/verify-stamp.sh
# astra-484: Snapshot and Core/AI are separate. Tests-only runs Core and AI.
case_plan "astra-484 Tests/CedricCoreTests diff -> Core and AI only" "OwlinkCoreTests OwlinkAITests" Tests/CedricCoreTests/A.swift
check "$IOS_PLAN_SNAP" "0" "astra-484 Tests-only IOS_PLAN_SNAP is 0"
check "$IOS_PLAN_COREAI" "1" "astra-484 Tests-only IOS_PLAN_COREAI is 1"
case_plan "astra-484 Tests/CedricAITests diff -> Core and AI only" "OwlinkCoreTests OwlinkAITests" Tests/CedricAITests/A.swift
case_plan "astra-484 docs-only diff -> no iOS targets" "" docs/a.md
case_plan "astra-484 Sources/ without platform code -> Snapshot only" "OwlinkSnapshotTests" Sources/CedricCore/A.swift
case_plan "astra-484 ios/ diff -> all three" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" ios/Owlink/A.swift
case_plan "astra-484 Tests plus Sources -> all three" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" Tests/CedricCoreTests/A.swift Sources/CedricCore/A.swift
case_plan "astra-484 Scripts/verify.sh -> all three" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" Scripts/verify.sh
case_plan "astra-484 Scripts/a.sh -> no iOS targets" "" Scripts/a.sh
git checkout -q -B work origin/main
echo "$RANDOM" >> docs/a.md
git add -A && git commit -q -m c
ios_stage_plan 1
echo "     -> snap=$IOS_PLAN_SNAP coreai=$IOS_PLAN_COREAI targets=$IOS_PLAN_TARGETS"
check "$IOS_PLAN_TARGETS" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "astra-484 tag run on a docs-only diff -> all three"
# astra-484 (driver, after review): ios_stage_plan fails safe. A trigger that errors (status 2) or a
# target formatter that fails must run everything, never "not needed".
( ios_tests_needed() { echo "boom"; return 2; }; ios_coreai_needed() { echo "boom"; return 2; }
  ios_stage_plan 0; echo "$IOS_PLAN_SNAP $IOS_PLAN_COREAI $IOS_PLAN_TARGETS" ) > "$tmp/failsafe.out"
check "$(cat "$tmp/failsafe.out")" "1 1 OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "astra-484 trigger error status -> all three (fail safe)"
( ios_tests_needed() { echo "no"; return 1; }; ios_coreai_needed() { echo "yes"; return 0; }; ios_targets_to_run() { return 2; }
  ios_stage_plan 0; echo "$IOS_PLAN_TARGETS" ) > "$tmp/failsafe2.out"
check "$(cat "$tmp/failsafe2.out")" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "astra-484 ios_targets_to_run failure -> all three (fail safe)"
# astra-484 empty-plan guard: a formatter that prints nothing with rc 0 while a target is needed -> all three.
( ios_tests_needed() { echo "yes"; return 0; }; ios_coreai_needed() { echo "no"; return 1; }; ios_targets_to_run() { return 0; }
  ios_stage_plan 0; echo "$IOS_PLAN_TARGETS" ) > "$tmp/empty1.out"
check "$(cat "$tmp/empty1.out")" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "astra-484 empty plan with snap=1 -> all three"
( ios_tests_needed() { echo "no"; return 1; }; ios_coreai_needed() { echo "yes"; return 0; }; ios_targets_to_run() { return 0; }
  ios_stage_plan 0; echo "$IOS_PLAN_TARGETS" ) > "$tmp/empty2.out"
check "$(cat "$tmp/empty2.out")" "OwlinkSnapshotTests OwlinkCoreTests OwlinkAITests" "astra-484 empty plan with coreai=1 -> all three"
( ios_tests_needed() { echo "no"; return 1; }; ios_coreai_needed() { echo "no"; return 1; }; ios_targets_to_run() { return 0; }
  ios_stage_plan 0; echo "[$IOS_PLAN_TARGETS]" ) > "$tmp/empty3.out"
check "$(cat "$tmp/empty3.out")" "[]" "astra-484 empty plan with nothing needed stays empty"
# AC-07: a non-ASCII name under ios/ (git quotes it by default: "ios/caf\303\251.swift").
git checkout -q -B work origin/main
printf 'x\n' > "ios/Owlink/caf$(printf '\303\251').swift"; git add -A; git commit -q -m nonascii
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "AC-07 non-ASCII file under ios/ -> ran"
# AC-07: a non-ASCII name under docs/ only is still not a trigger.
git checkout -q -B work origin/main
printf 'x\n' > "docs/caf$(printf '\303\251').md"; git add -A; git commit -q -m nonascii-docs
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 1 "non-ASCII file under docs/ -> not-needed"
# astra-171 (ios_coreai_needed): the Core/AI trigger must also see non-ASCII names.
git checkout -q -B work origin/main
printf 'x\n' > "ios/Owlink/caf$(printf '\303\251').swift"; git add -A; git commit -q -m nonascii-ios
out="$(ios_coreai_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "astra-171 Core/AI: non-ASCII file under ios/ -> needed"
git checkout -q -B work origin/main
mkdir -p "Tests/CedricCoreTests"; printf 'x\n' > "Tests/CedricCoreTests/caf$(printf '\303\251')Tests.swift"; git add -A; git commit -q -m nonascii-tests
out="$(ios_coreai_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "astra-171 Core/AI: non-ASCII file under Tests/ -> needed"
git checkout -q -B work origin/main
printf 'x\n' > "docs/caf$(printf '\303\251').md"; git add -A; git commit -q -m nonascii-docs2
out="$(ios_coreai_needed)"; rc=$?; echo "     -> $out"; check $rc 1 "Core/AI: non-ASCII file under docs/ only -> not-needed"
git checkout -q -B work origin/main
git mv ios/Owlink/A.swift docs/moved-B.swift; git commit -q -m rename-out2
out="$(ios_coreai_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "Core/AI: rename out of ios/ -> needed"
# tools-sigpipe-01: verify.sh runs under `set -euo pipefail`. A changed Sources/ file bigger than the pipe
# buffer with iOS code at the top must still be seen: `git show | grep -q` made git show die of SIGPIPE (141)
# and pipefail then called it "no match". Each case runs in a subshell with those options, like verify.sh.
sigpipe_case() { # name want-rc head-lines(iOS|none) size-lines
    local name="$1" want="$2" kind="$3" n="$4" out rc
    git checkout -q -B work origin/main
    mkdir -p Sources/CedricCore
    { if [ "$kind" = iOS ]; then printf '#if os(iOS)\nlet x = 1\n#endif\n'; fi
      i=0; while [ $i -lt "$n" ]; do echo "let filler$i = $i // padding padding padding padding padding padding"; i=$((i+1)); done
    } > Sources/CedricCore/Big.swift
    git add -A && git commit -q -m big
    out="$(set -euo pipefail; ios_coreai_needed)"; rc=$?
    echo "     -> $out ($(wc -c < Sources/CedricCore/Big.swift | tr -d ' ') bytes)"; check "$rc" "$want" "$name"
}
sigpipe_case "tools-sigpipe-01 large (>=200 KB) Sources file, iOS code first -> needed" 0 iOS 3500
sigpipe_case "tools-sigpipe-01 guard: large Sources file, no iOS code -> not-needed" 1 none 3500
sigpipe_case "tools-sigpipe-01 guard: small Sources file with iOS code -> needed" 0 iOS 5
# astra-705: a change that removes a file's last iOS-conditional code, or deletes the file, changes what iOS compiles too.
git checkout -q -B with-ios origin/main
printf '#if os(iOS)\nlet x = 1\n#endif\n' > Sources/CedricCore/Cond.swift; git add -A; git commit -q -m cond
real_main="$(git rev-parse origin/main)"; git update-ref refs/remotes/origin/main HEAD
git checkout -q -B work origin/main; echo 'let x = 1' > Sources/CedricCore/Cond.swift; git add -A; git commit -q -m cond-out
out="$(ios_coreai_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "astra-705 the last #if os(iOS) removed -> needed"
git checkout -q -B work origin/main; git rm -q Sources/CedricCore/Cond.swift; git commit -q -m cond-gone
out="$(ios_coreai_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "astra-705 a file with #if os(iOS) deleted -> needed"
git checkout -q -B work origin/main; git rm -q Sources/CedricCore/A.swift; git commit -q -m plain-gone
out="$(ios_coreai_needed)"; rc=$?; echo "     -> $out"; check $rc 1 "astra-705 guard: a file without iOS code deleted -> not-needed"
git update-ref refs/remotes/origin/main "$real_main"
# AJ-05: a pure rename out of ios/ (default detection lists only the destination).
git checkout -q -B work origin/main
git mv ios/Owlink/A.swift docs/moved-A.swift; git commit -q -m rename-out
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "AJ-05 rename out of ios/ -> ran"
# A rename between two non-trigger paths stays not-needed.
git checkout -q -B work origin/main
git mv docs/a.md docs/b.md; git commit -q -m rename-docs
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 1 "rename within docs/ -> not-needed"
git checkout -q -B work origin/main
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "HEAD == origin/main -> ran"
git checkout -q -B work origin/main; git commit -q --allow-empty -m e
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 1 "empty commit on top of origin/main -> not-needed"
git checkout -q -B work origin/main~0; git update-ref refs/remotes/origin/main HEAD
echo 1 >> docs/a.md; git commit -qam later; git update-ref refs/remotes/origin/main HEAD; git checkout -q -B work HEAD~1
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "HEAD behind origin/main (tag commit) -> ran"
out="$(VERIFY_IOS_BASE=origin/nope ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "base unresolved -> ran"
git checkout -q --orphan lone; git commit -q --allow-empty -m lone
out="$(ios_tests_needed)"; rc=$?; echo "     -> $out"; check $rc 0 "no merge-base -> ran"
exit $(( fails + drift ))
