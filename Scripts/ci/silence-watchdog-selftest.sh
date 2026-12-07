#!/bin/bash
# Scripts/ci/silence-watchdog-selftest.sh: tests silence-watchdog.sh without
# xcodebuild. Each case shows the exit status and, for kills, the ::error::
# line. Uses a 2 s limit. Exit 0 when every case behaved.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
wd="$here/silence-watchdog.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/wd-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
bad=0
check() { # name, ok-condition result
    if [ "$2" = ok ]; then echo "PASS: $1"; else echo "FAIL: $1 ($2)"; bad=$((bad + 1)); fi
}
run() { # sets rc, out, secs
    local t0=$SECONDS
    out="$(bash "$wd" "$@" 2>&1)"; rc=$?
    secs=$((SECONDS - t0))
}

run 2 -- bash -c 'for i in 1 2 3 4; do echo "line $i"; sleep 1; done'
{ [ "$rc" = 0 ] && case "$out" in *"line 4"*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc"
check "1 steady output, exit 0 -> 0" "$r"

run 2 -- bash -c 'echo hi; exit 3'
[ "$rc" != 0 ] && [ "$rc" = 3 ] && r=ok || r="rc=$rc"
check "2 command exits 3 -> non-zero (3)" "$r"

run 2 -- bash -c "echo \"Test Case '-[A b]' passed (0.1 seconds).\"; echo \"Test Case '-[A c]' started.\"; sleep 30"
{ [ "$rc" = 1 ] && case "$out" in *"::error::ios-test silent for 2 s after Test Case '-[A c]' started."*"(last passed: Test Case '-[A b]' passed"*) true ;; *) false ;; esac && [ "$secs" -lt 12 ]; } && r=ok || r="rc=$rc secs=$secs"
check "3 silent past limit -> killed, ::error::, non-zero" "$r"
echo "$out" | sed 's/^/    | /'

run 2 -- bash -c 'trap "exit 0" TERM; echo hi; sleep 30 & wait'
{ [ "$rc" = 1 ] && case "$out" in *"::error::ios-test silent"*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc"
check "4 killed command that exits 0 on TERM -> still non-zero" "$r"

run 2 -- bash -c 'echo hi; perl -e "setpgrp(0,0); \$SIG{TERM}=q(IGNORE); sleep 25" & sleep 30'
{ [ "$rc" = 1 ] && [ "$secs" -lt 15 ]; } && r=ok || r="rc=$rc secs=$secs"
check "5 grandchild survives the kill -> still non-zero, prompt (${secs}s)" "$r"

run 2 -- /nonexistent/command
[ "$rc" != 0 ] && r=ok || r="rc=$rc"
check "6 command not found -> non-zero" "$r"

d="$tmp/ev"
run --evidence-dir "$d" --evidence-cmd 'echo evidence-ran > "$WATCHDOG_EVIDENCE_DIR/ev.txt"' 2 -- bash -c 'echo one; echo two; sleep 30'
{ [ "$rc" = 1 ] && [ "$(cat "$d/ev.txt" 2>/dev/null)" = evidence-ran ] && [ "$(tail -1 "$d/last-lines.txt")" = two ]; } && r=ok || r="rc=$rc"
check "7 evidence dir: last-lines.txt and evidence command written before kill" "$r"

[ "$bad" = 0 ] && echo "silence-watchdog-selftest: all passed" || echo "silence-watchdog-selftest: $bad FAILED" >&2
exit "$bad"
