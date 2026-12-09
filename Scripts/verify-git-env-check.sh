#!/bin/bash
# Scripts/verify-git-env-check.sh (astra-638): the script self-tests that build a scratch git repo
# must not act on the CALLER'S repo when GIT_DIR / GIT_WORK_TREE / GIT_INDEX_FILE are exported
# (as they are inside a git hook, or when a caller sets them). Each helper below is run with those
# variables pointing at a THROWAWAY "victim" repo made here; afterwards the victim must be
# unchanged: same HEAD, refs, index, config, object list, and no verify-stamps directory.
# Nothing here ever points GIT_DIR at a real repo.
#
#   Scripts/verify-git-env-check.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
trap 'rm -rf "$tmp"' EXIT

# The helpers that create or run git on a scratch repo (astra-638). Add new ones here.
helpers="verify-stamp-check prepush-hook-check verify-ios-trigger-check verify-ios-count-check preview-copy-check mktemp-guard-check release-candidate-check"

victim="$tmp/victim"
mkdir -p "$victim" || { echo "FAIL victim mkdir"; exit 1; }
(
    # clean env for building the victim, so nothing outside leaks in
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
    cd "$victim" && git init -q -b main && git config user.email v@v && git config user.name v \
        && echo victim > v.txt && git add v.txt && git commit -q -m victim
) || { echo "FAIL victim setup"; exit 1; }
case "$(cd "$victim" && pwd -P)" in "$(cd "$tmp" && pwd -P)"/*) ;; *) echo "FAIL victim is not inside the temp dir"; exit 1 ;; esac

# Snapshot of the victim, read through the victim's own .git directory (never via the environment).
snap() {
    (
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
        g="$victim/.git"
        echo "HEAD $(cat "$g/HEAD")"
        git -C "$victim" for-each-ref
        echo "index $(shasum "$g/index" | cut -d' ' -f1)"
        echo "config $(shasum "$g/config" | cut -d' ' -f1)"
        ( cd "$g/objects" && find . -type f | sort )
        ( cd "$g" && find . -maxdepth 1 | sort )
        ls "$g/verify-stamps" 2>&1
        git -C "$victim" status --porcelain
    )
}

bad=0
for h in $helpers; do
    f="$here/$h.sh"
    if [ ! -f "$f" ]; then echo "FAIL $h: $f not found"; bad=$((bad+1)); continue; fi
    snap > "$tmp/before" 2>&1
    ( cd "$tmp" && GIT_DIR="$victim/.git" GIT_WORK_TREE="$victim" GIT_INDEX_FILE="$victim/.git/index" bash "$f" >"$tmp/out-$h" 2>&1 )
    snap > "$tmp/after" 2>&1
    if cmp -s "$tmp/before" "$tmp/after"; then
        echo "ok   $h: the exported-GIT_DIR victim repo is untouched"
    else
        echo "FAIL $h: the exported-GIT_DIR victim repo was TOUCHED:"
        diff "$tmp/before" "$tmp/after" | head -8 | sed 's/^/       /'
        bad=$((bad+1))
        # put the victim back so the next helper is judged on its own
        ( unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE; rm -rf "$victim"; mkdir -p "$victim" && cd "$victim" && git init -q -b main && git config user.email v@v && git config user.name v && echo victim > v.txt && git add v.txt && git commit -q -m victim )
    fi
done
[ "$bad" = 0 ] && echo "=== verify-git-env-check: PASS" || echo "=== verify-git-env-check: $bad FAILED"
exit "$bad"
