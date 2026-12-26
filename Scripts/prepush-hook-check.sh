#!/bin/bash
# Scripts/prepush-hook-check.sh: checks .githooks/pre-push in a throwaway repo.
# Cases: an annotated tag on a dev stamp fails, and passes on a tag-time stamp (verify_kind=tag, every iOS stage ran); an annotated tag on
# another commit fails; a branch push of an unstamped HEAD fails; a skipped iOS
# stage in the stamp fails without its *_skip_approval= line and passes with it.
set -u
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
hook="$(cd "$(dirname "$0")/.." && pwd)/.githooks/pre-push"
# Fail closed: an empty temp dir would leave `cd ""` in the caller's checkout (astra-202 family).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || { echo "FAIL cd $tmp failed"; exit 1; }
git init -q && git config user.email t@t && git config user.name t
git commit -q --allow-empty -m one && first=$(git rev-parse HEAD)
git commit -q --allow-empty -m two && head=$(git rev-parse HEAD)
common="$(git rev-parse --path-format=absolute --git-common-dir)"
mkdir -p "$common/verify-stamps"
printf 'sha=%s\nclean=1\ntree=%s\n' "$head" "$(git rev-parse "$head^{tree}")" > "$common/verify-stamps/$head"
zeros=0000000000000000000000000000000000000000
run() { printf '%s %s %s %s\n' "$1" "$2" "$1" "$zeros" | bash "$hook" origin x >/dev/null 2>&1; }
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (exit $1, want $2)"; fails=$((fails+1)); fi; }
# A tag push needs a tag-time stamp (verify_kind=tag and every iOS stage ran); the stamp above is a day-to-day one.
git tag -a v1 -m v1 "$head"
printf 'ios_core=not-run\nios_ai=not-run\nios_tests=not-needed\n' >> "$common/verify-stamps/$head"
run refs/tags/v1 "$(git rev-parse v1)"; check $? 1 "annotated tag on a dev stamp (ios not-run/not-needed) fails"
printf 'sha=%s\nclean=1\ntree=%s\nios_build=ran\nios_core=ran\nios_ai=ran\nios_tests=ran\nverify_kind=dev\n' "$head" "$(git rev-parse "$head^{tree}")" > "$common/verify-stamps/$head"
run refs/tags/v1 "$(git rev-parse v1)"; check $? 1 "annotated tag on a dev stamp with every iOS stage ran fails (release-candidate.sh refuses it too)"
printf 'sha=%s\nclean=1\ntree=%s\nios_build=ran\nios_core=ran\nios_ai=ran\nios_tests=ran\nverify_kind=tag\n' "$head" "$(git rev-parse "$head^{tree}")" > "$common/verify-stamps/$head"
run refs/tags/v1 "$(git rev-parse v1)"; check $? 0 "annotated tag on verified HEAD with a tag-time stamp passes"
git tag -a v0 -m v0 "$first"; run refs/tags/v0 "$(git rev-parse v0)"; check $? 1 "annotated tag on another commit fails"
git commit -q --allow-empty -m three; run refs/heads/main "$(git rev-parse HEAD)"; check $? 1 "unstamped HEAD fails"
stamp_case() { # name want stamp-extra-lines...
    local name="$1" want="$2"; shift 2
    git commit -q --allow-empty -m "stamp case"; local h; h=$(git rev-parse HEAD)
    { printf 'sha=%s\nclean=1\ntree=%s\n' "$h" "$(git rev-parse "$h^{tree}")"; printf '%s\n' "$@"; } > "$common/verify-stamps/$h"
    run refs/heads/main "$h"; check $? "$want" "$name"
}
stamp_case "ios_tests=skipped without approval fails" 1 ios_build=ran ios_tests=skipped
stamp_case "ios_build=skipped without approval fails" 1 ios_build=skipped ios_tests=not-needed
stamp_case "ios_tests=skipped with approval passes" 0 ios_build=ran ios_tests=skipped "ios_tests_skip_approval=HK-47 2026-12-04 test"
stamp_case "both skipped with approvals passes" 0 ios_build=skipped ios_tests=skipped "ios_build_skip_approval=HK-47 x" "ios_tests_skip_approval=HK-47 x"
stamp_case "ran stamp passes" 0 ios_build=ran ios_tests=ran
exit $fails
