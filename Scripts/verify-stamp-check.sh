#!/bin/bash
# Scripts/verify-stamp-check.sh: checks Scripts/verify-stamp.sh and .githooks/pre-push
# in a throwaway repo. Cases: the happy path stamps and pre-push accepts; HEAD moved
# mid-run writes no stamp and exits non-zero; a dirty tree mid-run (tracked edit or
# untracked file) does the same; a stamp whose tree= does not match is refused by
# pre-push; a stamp with the correct tree= and the older field set still passes.
# A failed git status (corrupt index) must not read as a clean tree, and a failed
# verify.sh rerun must not leave an older passing stamp valid (cases 6 and 7).
# Override STAMP_SCRIPT / HOOK to point at other copies of the two files, or
# OWLINK_SCRIPTS_ROOT at another checkout (to show the checks failing on old scripts).
set -u
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
root="${OWLINK_SCRIPTS_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
stamp_script="${STAMP_SCRIPT:-$root/Scripts/verify-stamp.sh}"
hook="${HOOK:-$root/.githooks/pre-push}"
# Fail closed: with no usable temp dir, `cd ""` would stay in the caller's checkout and the
# git config, commits and rm -rf of verify-stamps below would run there (astra-441).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not touching the current directory"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || { echo "FAIL cd $tmp failed"; exit 1; }
git init -q && git config user.email t@t && git config user.name t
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

# --- helpers for cases 6 and 7: separate throwaway repos, so the cases above are undisturbed
mkrepo() { # dir
    mkdir -p "$1" && ( cd "$1" && git init -q && git config user.email t@t && git config user.name t && echo a > f && git add f && git commit -q -m one )
}
push_in() { # dir sha
    ( cd "$1" && printf 'refs/heads/main %s refs/heads/main %s\n' "$2" "$zeros" | bash "$hook" origin x >/dev/null 2>&1 )
}
write_stamp() { # dir sha
    local d="$1" sha="$2"
    mkdir -p "$d/.git/verify-stamps"
    printf 'sha=%s\nclean=1\ntree=%s\nverified_at=2026-12-01T00:00:00Z\n' "$sha" "$(git -C "$d" rev-parse "$sha^{tree}")" > "$d/.git/verify-stamps/$sha"
}

# 6. astra-483: `git status` failing (corrupt index) is not a clean tree
r6="$tmp/r6"; mkrepo "$r6" || { echo "FAIL case 6 setup"; exit 1; }
sha6=$(git -C "$r6" rev-parse HEAD); tree6=$(git -C "$r6" rev-parse "$sha6^{tree}")
echo changed >> "$r6/f"; printf 'garbage, not an index\n' > "$r6/.git/index"
( cd "$r6" && git status --porcelain >/dev/null 2>&1 ); check $? 128 "case 6 premise: git status fails on the corrupt index"
( cd "$r6" && bash "$stamp_script" "$sha6" "$tree6" >/dev/null 2>&1 ); check $? 1 "corrupt index: verify-stamp.sh exits non-zero"
[ ! -e "$r6/.git/verify-stamps/$sha6" ]; check $? 0 "corrupt index: verify-stamp.sh writes no stamp"
write_stamp "$r6" "$sha6"
push_in "$r6" "$sha6"; check $? 1 "corrupt index: pre-push refuses even with a stamp"

# 7. verify.sh itself, run for real in a throwaway repo whose Scripts/test.sh is a stub that fails
mkverifyrepo() { # dir  (committed copies of verify.sh and what it sources; test.sh stub writes $marker and fails)
    local d="$1"
    mkrepo "$d" || return 1
    mkdir -p "$d/Scripts"
    for f in verify.sh verify-ios-trigger.sh verify-ios-count.sh verify-stamp.sh; do cp "$root/Scripts/$f" "$d/Scripts/$f"; done
    printf '#!/bin/bash\necho ran > "%s"\nexit 1\n' "$d.marker" > "$d/Scripts/test.sh"; chmod +x "$d/Scripts/test.sh"
    ( cd "$d" && git add -A && git commit -q -m scripts )
}
r7="$tmp/r7"; mkverifyrepo "$r7" || { echo "FAIL case 7 setup"; exit 1; }
sha7=$(git -C "$r7" rev-parse HEAD)
write_stamp "$r7" "$sha7"
push_in "$r7" "$sha7"; check $? 0 "case 7 premise: an older passing stamp lets pre-push accept"
( cd "$r7" && bash Scripts/verify.sh >/dev/null 2>&1 ); check $? 1 "astra-443: a failing verify.sh rerun exits 1"
[ -f "$r7.marker" ]; check $? 0 "astra-443: the rerun did start (the stub test.sh ran)"
[ ! -e "$r7/.git/verify-stamps/$sha7" ]; check $? 0 "astra-443: the failed rerun left no stamp for the same HEAD"
push_in "$r7" "$sha7"; check $? 1 "astra-443: pass then fail on the same HEAD: pre-push refuses"

r8="$tmp/r8"; mkverifyrepo "$r8" || { echo "FAIL case 7b setup"; exit 1; }
echo changed >> "$r8/f"; printf 'garbage, not an index\n' > "$r8/.git/index"
( cd "$r8" && bash Scripts/verify.sh >/dev/null 2>&1 ); check $? 1 "astra-483: verify.sh on a corrupt index exits 1"
[ ! -e "$r8.marker" ]; check $? 0 "astra-483: verify.sh stopped before the build and tests (the stub test.sh never ran)"
exit $fails
