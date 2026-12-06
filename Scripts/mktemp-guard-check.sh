#!/bin/bash
# Scripts/mktemp-guard-check.sh: the self-tests that build a throwaway repo
# (verify-ios-trigger-check.sh, verify-stamp-check.sh, verify-ios-count-check.sh)
# must STOP when `mktemp -d` fails. Without a guard, `cd ""` succeeds in bash and
# stays put, and their git init / config / commit / update-ref / rm -rf run in the
# developer's real checkout (astra-202, astra-441, astra-482).
#
# Each script is run with a stub mktemp that always fails, from inside a decoy
# repo that stands in for the real checkout. It must exit non-zero and leave the
# decoy exactly as it was (same HEAD, one commit, clean, no origin/main ref, no
# verify-stamps).
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout, to show it
# failing against the unguarded scripts.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${OWLINK_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
mkdir -p "$tmp/bin"; printf '#!/bin/bash\necho "mktemp: stub failure" >&2\nexit 1\n' > "$tmp/bin/mktemp"; chmod +x "$tmp/bin/mktemp"
for s in verify-ios-trigger-check verify-stamp-check verify-ios-count-check; do
    if [ ! -f "$ROOT/Scripts/$s.sh" ]; then echo "FAIL $s: $ROOT/Scripts/$s.sh not found"; fails=$((fails+1)); continue; fi
    d="$tmp/decoy-$s"; mkdir -p "$d"
    ( cd "$d" && git init -q -b main && git config user.email t@t && git config user.name t && echo decoy > keep.txt && git add -A && git commit -q -m decoy ) || { echo "FAIL decoy setup"; exit 1; }
    head0="$(git -C "$d" rev-parse HEAD)"
    ( cd "$d" && PATH="$tmp/bin:$PATH" bash "$ROOT/Scripts/$s.sh" >"$tmp/$s.out" 2>&1 ); rc=$?
    bad=""
    [ "$rc" != 0 ] || bad="$bad exit0"
    [ "$(git -C "$d" rev-parse HEAD)" = "$head0" ] || bad="$bad head-moved"
    [ "$(git -C "$d" rev-list --all --count)" = 1 ] || bad="$bad extra-commits"
    [ -z "$(git -C "$d" status --porcelain --untracked-files=all)" ] || bad="$bad dirty-tree"
    git -C "$d" rev-parse -q --verify refs/remotes/origin/main >/dev/null && bad="$bad origin-main-ref"
    [ ! -e "$d/.git/verify-stamps" ] || bad="$bad verify-stamps"
    if [ -z "$bad" ]; then echo "ok   $s stops when mktemp -d fails and leaves the checkout alone (exit $rc)"
    else echo "FAIL $s: mktemp -d failure not handled:$bad (exit $rc)"; fails=$((fails+1)); fi
done
[ "$fails" = 0 ] && echo "mktemp-guard-check: all ok" || echo "mktemp-guard-check: $fails FAILED"
exit "$fails"
