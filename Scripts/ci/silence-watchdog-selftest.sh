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
    out="$("$wd" "$@" 2>&1)"; rc=$?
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

# 15: an evidence command that hangs, with a child of its own: the whole
# evidence group is killed at the (scaled) limit, so no child survives.
d=$(mktemp -d); pf="$d/ev-child.pid"
WATCHDOG_EVIDENCE_LIMIT=2 run --evidence-dir "$d" --evidence-cmd "sleep 300 & echo \$! > '$pf'; wait" 2 -- bash -c 'echo one; sleep 30'
sleep 1
evpid=$(cat "$pf" 2>/dev/null)
{ [ "$rc" = 1 ] && [ -n "$evpid" ] && ! ps -p "$evpid" >/dev/null 2>&1; } && r=ok || r="rc=$rc evpid=${evpid:-none} alive=$(ps -p "${evpid:-0}" -o pid= 2>/dev/null)"
check "15 hung evidence command: its process group is killed, no child survives" "$r"

run 5 -- bash -c "printf 'abc'; sleep 2; printf 'def\\n'"
{ [ "$rc" = 0 ] && case "$out" in *abcdef*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc out=$out"
check "8 partial line kept and joined (abcdef), exit 0" "$r"

run 20 -- bash -c 'bash -c "for i in \$(seq 120); do echo child \$i; sleep 0.5; done" & echo main; exit 0'
{ [ "$rc" = 0 ] && [ "$secs" -le 10 ]; } && r=ok || r="rc=$rc secs=$secs"
check "9 chatty surviving grandchild: drain bounded, command status 0 (${secs}s)" "$r"

run --first-test-limit 6 2 -- bash -c "sleep 4; echo \"Test Suite 'All tests' started\"; echo done"
{ [ "$rc" = 0 ] && case "$out" in *done*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc out=$out"
check "10 4 s silence before any test line, first-limit 6 -> no fire, exit 0" "$r"

run --first-test-limit 6 2 -- bash -c "echo \"Test Suite 'All tests' started\"; sleep 30"
{ [ "$rc" = 1 ] && [ "$secs" -le 5 ] && case "$out" in *"::error::"*"after Test Suite 'All tests' started"*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc secs=$secs"
check "11 silence after Test Suite started -> short limit fires, names the suite line (${secs}s)" "$r"

run --first-test-limit 6 2 -- bash -c 'echo "◇ Test foo() started."; sleep 30'
{ [ "$rc" = 1 ] && [ "$secs" -le 5 ] && case "$out" in *"after ◇ Test foo() started."*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc secs=$secs"
check "12 Swift Testing started line, 4 s silence -> short limit fires (${secs}s)" "$r"

run --first-test-limit 3 10 -- bash -c 'echo boot; sleep 30'
{ [ "$rc" = 1 ] && case "$out" in *"before the first test"*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc"
check "13 no test line ever -> first-test limit, 'before the first test'" "$r"

# 14: throughput and fidelity. ~5 MB of numbered lines, byte for byte.
in="$tmp/in14"; o="$tmp/out14"
perl -e 'print "$_ some numbered test output line\n" for 1..135000' > "$in"
sz=$(wc -c < "$in")
t0=$SECONDS
"$wd" 30 -- cat "$in" > "$o"; rc=$?
secs=$((SECONDS - t0))
{ [ "$rc" = 0 ] && [ "$secs" -lt 5 ] && cmp -s "$in" "$o"; } && r=ok || r="rc=$rc secs=$secs"
check "14a $sz bytes, many small writes: identical, ${secs}s (< 5), exit 0" "$r"
t0=$SECONDS
"$wd" 30 -- perl -e 'local $/; open F, "<", $ARGV[0]; my $d = <F>; $| = 1; print $d' "$in" > "$o"; rc=$?
secs=$((SECONDS - t0))
{ [ "$rc" = 0 ] && [ "$secs" -lt 5 ] && cmp -s "$in" "$o"; } && r=ok || r="rc=$rc secs=$secs"
check "14b one burst write of $sz bytes: identical, ${secs}s (< 5), exit 0" "$r"
echo "    cksum in : $(cksum < "$in")"; echo "    cksum out: $(cksum < "$o")"

[ "$bad" = 0 ] && echo "silence-watchdog-selftest: all passed" || echo "silence-watchdog-selftest: $bad FAILED" >&2
exit "$bad"
