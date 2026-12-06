#!/bin/bash
# Scripts/verify-ios-trigger-check.sh: checks ios_tests_needed (verify.sh stage 6)
# in a throwaway repo with a fake origin/main.
set -u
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
        for p in "${IOS_TEST_PREFIXES[@]}" ${IOS_TEST_GEN_EXCLUDED[@]+"${IOS_TEST_GEN_EXCLUDED[@]}"}; do [ "$p" = "$top" ] && covered=1; done
        if [ $covered = 1 ]; then echo "ok   generator path ../$top is covered"; else echo "FAIL generator path ../$top is neither a trigger nor excluded"; drift=1; fi
    done
fi
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cd "$tmp" && git init -q -b main && git config user.email t@t && git config user.name t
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
case_ "docs-only diff -> not-needed" 1 docs/a.md
case_ "Scripts-only diff -> not-needed" 1 Scripts/a.sh
case_ "ios/ diff -> ran" 0 ios/Owlink/A.swift
case_ "Sources/ diff -> ran" 0 Sources/CedricCore/A.swift
case_ "Package.swift diff -> ran" 0 Package.swift
case_ "Resources/AI/models.json diff -> ran (bundled into the snapshot target)" 0 Resources/AI/models.json
case_ "Tests/CedricCoreTests diff -> needed (Core tests run on iOS)" 0 Tests/CedricCoreTests/A.swift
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
