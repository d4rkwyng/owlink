#!/bin/bash
# Scripts/prepush-hook-check.sh: checks .githooks/pre-push in a throwaway repo.
# Cases: an annotated tag on the verified HEAD passes; an annotated tag on
# another commit fails; a branch push of an unstamped HEAD fails.
set -u
hook="$(cd "$(dirname "$0")/.." && pwd)/.githooks/pre-push"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cd "$tmp" && git init -q && git config user.email t@t && git config user.name t
git commit -q --allow-empty -m one && first=$(git rev-parse HEAD)
git commit -q --allow-empty -m two && head=$(git rev-parse HEAD)
common="$(git rev-parse --path-format=absolute --git-common-dir)"
mkdir -p "$common/verify-stamps"
printf 'sha=%s\nclean=1\n' "$head" > "$common/verify-stamps/$head"
zeros=0000000000000000000000000000000000000000
run() { printf '%s %s %s %s\n' "$1" "$2" "$1" "$zeros" | bash "$hook" origin x >/dev/null 2>&1; }
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (exit $1, want $2)"; fails=$((fails+1)); fi; }
git tag -a v1 -m v1 "$head"; run refs/tags/v1 "$(git rev-parse v1)"; check $? 0 "annotated tag on verified HEAD passes"
git tag -a v0 -m v0 "$first"; run refs/tags/v0 "$(git rev-parse v0)"; check $? 1 "annotated tag on another commit fails"
git commit -q --allow-empty -m three; run refs/heads/main "$(git rev-parse HEAD)"; check $? 1 "unstamped HEAD fails"
exit $fails
