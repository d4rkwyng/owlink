#!/bin/bash
# Scripts/verify-ios-trigger-check.sh: checks ios_tests_needed (verify.sh stage 6)
# in a throwaway repo with a fake origin/main.
set -u
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=verify-ios-trigger.sh
. "$here/verify-ios-trigger.sh"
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
#   Scripts/verify-stamp.sh         writes the stamp; the astra-470 cases above pin it as not-needed
VERIFY_SH_EXEMPT=("Scripts/test.sh" "Scripts/appcast-notes-check.sh" "Scripts/release-candidate.sh" "Scripts/verify-stamp.sh")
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
# Fail closed: with no usable temp dir, `cd ""` would stay in the caller's checkout and the
# git init/commit/update-ref below would run there (astra-202).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not touching the current directory"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || { echo "FAIL cd $tmp failed"; exit 1; }
git init -q -b main && git config user.email t@t && git config user.name t
mkdir -p docs ios/Owlink Sources/CedricCore Tests/CedricCoreTests Scripts
for f in docs/a.md ios/Owlink/A.swift Sources/CedricCore/A.swift Tests/CedricCoreTests/A.swift Scripts/a.sh; do echo 0 > "$f"; done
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
case_ "docs-only diff -> not-needed" 1 docs/a.md
case_ "Scripts-only diff -> not-needed" 1 Scripts/a.sh
case_ "ios/ diff -> ran" 0 ios/Owlink/A.swift
case_ "Sources/ diff -> ran" 0 Sources/CedricCore/A.swift
case_ "Package.swift diff -> ran" 0 Package.swift
case_ "Resources/AI/models.json diff -> ran (bundled into the snapshot target)" 0 Resources/AI/models.json
case_ "Tests/CedricCoreTests diff -> not-needed (not in snapshot target)" 1 Tests/CedricCoreTests/A.swift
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
