#!/bin/bash
# Scripts/mktemp-guard-check.sh: the scripts that build a scratch folder with `mktemp -d`
# and are not protected by `set -e` must STOP when `mktemp -d` fails. Without a guard,
# `cd ""` succeeds in bash and stays put (their git init / commit / update-ref / rm -rf then
# run in the developer's real checkout), and "$tmp/x" becomes "/x" (astra-202, astra-441,
# astra-482 and the same pattern in every other self-test below).
#
# 1. Behaviour: each script in GUARDED is run, from a fresh copy of the scripts (so one that
#    deletes its own root cannot hurt the next), with a stub mktemp that always fails, from
#    inside a decoy repo that stands in for the real checkout. It must exit non-zero, say
#    "mktemp -d failed" (or the like), and leave the decoy
#    exactly as it was (same HEAD, one commit, clean, no origin/main ref, no verify-stamps).
# 2. Drift: every script under Scripts/ and .githooks/ that calls mktemp must either have
#    `set -e` (a failing mktemp then aborts it) or be in GUARDED (or be a sourced library
#    that handles the failure itself); and none may feed `$(mktemp ...)` to another command
#    inside `$(...)` or "...", where its failure is lost (crash-check.sh did).
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout, to show it
# failing against the unguarded scripts.
set -u
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
# An unguarded script run under the stub can fall through into gate-tests.sh, which runs this check
# again: stop that recursion (it is itself a failure of the guard being checked).
if [ -n "${MKTEMP_GUARD_NESTED:-}" ]; then echo "FAIL mktemp-guard-check: nested run (an unguarded script ran gate-tests under the failing mktemp stub); stopping"; exit 1; fi
export MKTEMP_GUARD_NESTED=1
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${OWLINK_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
# script[|args]
GUARDED="
verify-ios-trigger-check.sh
verify-stamp-check.sh
verify-ios-count-check.sh
prepush-hook-check.sh
verify-git-env-check.sh
ios-gate-check.sh
perf-gate-check.sh
launch-gate-check.sh
release-zip-check.sh
gate-tests-check.sh
fetch-llama-check.sh
updates-check.sh
crash-check.sh|--self-test-paths
preview-copy-check.sh
perf-compare-check.sh
release-candidate-check.sh
verify-owl-bin-info-check.sh
verify-mac-jobs-check.sh
verify-test-width-check.sh
ci-collect-crash-reports-check.sh
"
# Sourced libraries that guard mktemp themselves ("|| { ...; return 0; }"), mac-jobs-needed.sh (a failed
# mktemp means "everything is needed", exit 0), and this script (its own first line
# does, and running it under the stub would only hit the nested-run stop above).
SELF_GUARDED=" verify-ios-trigger.sh mac-jobs-needed.sh mktemp-guard-check.sh "
mkdir -p "$tmp/bin"; printf '#!/bin/bash\necho "stub: no temp dir for you" >&2\nexit 1\n' > "$tmp/bin/mktemp"; chmod +x "$tmp/bin/mktemp"
n=0
for entry in $GUARDED; do
    s="${entry%%|*}"; args=""; [ "$entry" != "$s" ] && args="${entry#*|}"
    n=$((n+1))
    if [ ! -f "$ROOT/Scripts/$s" ]; then echo "FAIL $s: $ROOT/Scripts/$s not found"; fails=$((fails+1)); continue; fi
    r="$tmp/root-$n"; mkdir -p "$r/ios" "$r/Sources/CedricCore"
    cp -R "$ROOT/Scripts" "$ROOT/.githooks" "$r/" 2>/dev/null
    [ -d "$ROOT/.github" ] && cp -R "$ROOT/.github" "$r/"
    [ -d "$ROOT/ios/Scripts" ] && cp -R "$ROOT/ios/Scripts" "$r/ios/"
    [ -f "$ROOT/Sources/CedricCore/Version.swift" ] && cp "$ROOT/Sources/CedricCore/Version.swift" "$r/Sources/CedricCore/"
    d="$tmp/decoy-$n"; mkdir -p "$d"
    ( cd "$d" && git init -q -b main && git config user.email t@t && git config user.name t && echo decoy > keep.txt && git add -A && git commit -q -m decoy ) || { echo "FAIL decoy setup"; exit 1; }
    head0="$(git -C "$d" rev-parse HEAD)"
    # No `timeout` here: macOS runners have no GNU coreutils (exit 127 on CI, 2026-12-06). perl's alarm is portable.
    ( cd "$d" && PATH="$tmp/bin:$PATH" perl -e 'alarm shift; exec @ARGV or exit 127' 30 bash "$r/Scripts/$s" $args >"$tmp/out-$n" 2>&1 ); rc=$?
    bad=""
    # 127 = a command the check itself needs is missing: a broken harness, not a verdict on the script.
    [ "$rc" != 127 ] || bad="$bad harness-command-not-found"
    [ "$rc" != 0 ] || bad="$bad exit0"
    grep -q "mktemp -d failed" "$tmp/out-$n" || bad="$bad no-guard-message"
    [ "$(git -C "$d" rev-parse HEAD)" = "$head0" ] || bad="$bad head-moved"
    [ "$(git -C "$d" rev-list --all --count)" = 1 ] || bad="$bad extra-commits"
    [ -z "$(git -C "$d" status --porcelain --untracked-files=all)" ] || bad="$bad dirty-tree"
    git -C "$d" rev-parse -q --verify refs/remotes/origin/main >/dev/null && bad="$bad origin-main-ref"
    [ ! -e "$d/.git/verify-stamps" ] || bad="$bad verify-stamps"
    if [ -z "$bad" ]; then echo "ok   $s stops when mktemp -d fails and leaves the checkout alone (exit $rc)"
    else echo "FAIL $s: mktemp -d failure not handled:$bad (exit $rc)"; fails=$((fails+1)); fi
done
# 2. drift: every mktemp user is covered
cnt=0
for f in "$ROOT"/Scripts/* "$ROOT"/.githooks/*; do
    [ -f "$f" ] || continue
    b="$(basename "$f")"
    grep -v '^[[:space:]]*#' "$f" | grep -qE '(\$\(|[[:space:];&|])mktemp([[:space:])"]|$)' || continue
    cnt=$((cnt+1))
    bad=""
    if ! grep -qE '^set -[a-z]*e' "$f"; then
        case " $(echo $GUARDED | tr ' ' '\n' | sed 's/|.*//' | tr '\n' ' ')$SELF_GUARDED" in *" $b "*) ;; *) bad="$bad no-set-e-and-not-in-GUARDED";; esac
    fi
    # $(mktemp) used as an argument inside another $(...) or "...": its failure is lost.
    if grep -E '[A-Za-z_]+ "\$\(mktemp' "$f" | grep -v '^[[:space:]]*#' | grep -q .; then bad="$bad mktemp-failure-lost-in-argument"; fi
    if [ -z "$bad" ]; then :; else echo "FAIL $b:$bad"; fails=$((fails+1)); fi
done
[ "$fails" = 0 ] && echo "ok   drift: all $cnt scripts that call mktemp are covered (set -e, GUARDED or self-guarded)"
[ "$fails" = 0 ] && echo "mktemp-guard-check: all ok" || echo "mktemp-guard-check: $fails FAILED"
exit "$fails"
