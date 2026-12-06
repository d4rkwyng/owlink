#!/bin/bash
# Scripts/verify-stamp-check.sh: checks Scripts/verify-stamp.sh and .githooks/pre-push
# in a throwaway repo. Cases: the happy path stamps and pre-push accepts; HEAD moved
# mid-run writes no stamp and exits non-zero; a dirty tree mid-run (tracked edit or
# untracked file) does the same; a stamp whose tree= does not match is refused by
# pre-push; a stamp with the correct tree= and the older field set still passes.
# Override STAMP_SCRIPT / HOOK to point at other copies of the two files.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
stamp_script="${STAMP_SCRIPT:-$root/Scripts/verify-stamp.sh}"
hook="${HOOK:-$root/.githooks/pre-push}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cd "$tmp" && git init -q && git config user.email t@t && git config user.name t
echo a > f && git add f && git commit -q -m one
common="$(git rev-parse --path-format=absolute --git-common-dir)"
zeros=0000000000000000000000000000000000000000
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (exit $1, want $2)"; fails=$((fails+1)); fi; }
push() { printf 'refs/heads/main %s refs/heads/main %s\n' "$1" "$zeros" | bash "$hook" origin x >/dev/null 2>&1; }
stamp() { bash "$stamp_script" "$@" >/dev/null 2>&1; }
reset_stamps() { rm -rf "$common/verify-stamps"; }

# 1. happy path
sha=$(git rev-parse HEAD); tree=$(git rev-parse "$sha^{tree}")
stamp "$sha" "$tree" ios_build=ran; check $? 0 "happy path: stamp script exits 0"
[ -f "$common/verify-stamps/$sha" ]; check $? 0 "happy path: stamp file written"
grep -q "^tree=$tree$" "$common/verify-stamps/$sha"; check $? 0 "happy path: stamp records tree="
grep -q "^ios_build=ran$" "$common/verify-stamps/$sha"; check $? 0 "happy path: extra stamp lines kept"
push "$sha"; check $? 0 "happy path: pre-push accepts"

# 2. HEAD moved mid-run (verified $sha, then a commit lands)
reset_stamps
echo b > f && git commit -q -am two
stamp "$sha" "$tree"; check $? 1 "HEAD moved mid-run: non-zero exit"
[ ! -e "$common/verify-stamps/$sha" ]; check $? 0 "HEAD moved mid-run: no stamp for the old sha"
new=$(git rev-parse HEAD)
[ ! -e "$common/verify-stamps/$new" ]; check $? 0 "HEAD moved mid-run: no stamp for the new sha"

# 3. dirty mid-run
reset_stamps
sha=$(git rev-parse HEAD); tree=$(git rev-parse "$sha^{tree}")
echo dirty >> f
stamp "$sha" "$tree"; check $? 1 "tracked edit mid-run: non-zero exit"
[ ! -e "$common/verify-stamps/$sha" ]; check $? 0 "tracked edit mid-run: no stamp"
git checkout -q -- f
echo x > untracked.txt
stamp "$sha" "$tree"; check $? 1 "untracked file mid-run: non-zero exit"
[ ! -e "$common/verify-stamps/$sha" ]; check $? 0 "untracked file mid-run: no stamp"
rm -f untracked.txt

# a failed recheck leaves other stamps alone
mkdir -p "$common/verify-stamps"; echo keep > "$common/verify-stamps/other"
echo dirty >> f; stamp "$sha" "$tree"
grep -q '^keep$' "$common/verify-stamps/other"; check $? 0 "failed recheck leaves other stamps alone"
git checkout -q -- f

# 4. stamp with a mismatched tree= is refused by pre-push
reset_stamps; mkdir -p "$common/verify-stamps"
printf 'sha=%s\nclean=1\ntree=%s\n' "$sha" "$(git rev-parse "$sha~1^{tree}")" > "$common/verify-stamps/$sha"
push "$sha"; check $? 1 "mismatched tree= : pre-push refuses"
printf 'sha=%s\nclean=1\n' "$sha" > "$common/verify-stamps/$sha"
push "$sha"; check $? 1 "missing tree= : pre-push refuses"

# 5. correct old-format stamp (fields as the previous verify.sh wrote them) still passes
printf 'sha=%s\nclean=1\ntree=%s\nverified_at=2026-12-01T00:00:00Z\nhost=h\nworktree=/w\n' "$sha" "$tree" > "$common/verify-stamps/$sha"
push "$sha"; check $? 0 "old-format stamp with correct tree= passes"
exit $fails
