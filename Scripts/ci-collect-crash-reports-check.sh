#!/bin/bash
# Scripts/ci-collect-crash-reports-check.sh: tests Scripts/ci-collect-crash-reports.sh
# with temp-dir fixtures. COLLECT=<script> runs another implementation with the
# same arguments (used to show RED against the old one-shot find).
# Prints the SHA-256 of every script it executes first and again at the end; any
# difference is a FAILURE (freeze rule). Exit 0 when every case behaved.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
collect="${COLLECT:-$here/ci-collect-crash-reports.sh}"
self="$here/$(basename "$0")"
hashes() { shasum -a 256 "$self" "$collect"; }
h0="$(hashes)"; echo "$h0"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ccr-check.XXXXXX")" || { echo "FAIL mktemp -d failed"; exit 2; }
trap 'rm -rf "$tmp"' EXIT
bad=0
check() { if [ "$2" = ok ]; then echo "PASS: $1"; else echo "FAIL: $1 ($2)"; bad=$((bad + 1)); fi; }

export POLL_SECS=1 SETTLE_SECS=2
fixture() { # name -> sets $d (crash dir), $dest, $marker
    d="$tmp/$1/DiagnosticReports"; dest="$tmp/$1/out"; marker="$tmp/$1/job-start"
    mkdir -p "$d"; touch "$marker"; sleep 1
}
listing() { find "$dest" -type f 2>/dev/null | tr '\n' ' '; }
run() { # sets rc, out, secs
    local t0=$SECONDS
    out="$(CRASH_DIRS="$d" "$collect" "$dest" "$@" 2>&1)"; rc=$?
    secs=$((SECONDS - t0))
}

# a: a report that appears 3 s after the call is copied
fixture a
( sleep 3; echo late > "$d/test-late.ips" ) &
bg=$!
run --wait 10 --since "$marker"
wait "$bg"
{ [ "$rc" = 0 ] && [ -f "$dest/test-late.ips" ]; } && r=ok || r="rc=$rc, copied: $(listing)"
check "a report appearing 3 s after the call is copied" "$r"

# b: a report older than the marker is not copied
fixture b
echo old > "$d/old.ips"; touch -t 202001010000 "$d/old.ips"
run --wait 3 --since "$marker"
{ [ "$rc" = 0 ] && [ ! -e "$dest/old.ips" ]; } && r=ok || r="rc=$rc, copied: $(listing)"
check "an older report (before the marker) is not copied" "$r"

# c: no report: returns 0 after about --wait, says so
fixture c
run --wait 4 --since "$marker"
{ [ "$rc" = 0 ] && [ "$secs" -ge 3 ] && [ "$secs" -le 8 ] && case "$out" in *"no crash report"*) true ;; *) false ;; esac; } && r=ok || r="rc=$rc secs=$secs out=$out"
check "no report: returns 0 after about --wait and prints 'no crash report'" "$r"

# d: .crash and .ips both, also from Retired/
fixture d
mkdir -p "$d/Retired"
echo 1 > "$d/x.ips"; echo 2 > "$d/y.crash"; echo 3 > "$d/Retired/z.ips"; echo 4 > "$d/ignore.txt"
run --wait 6 --since "$marker"
{ [ "$rc" = 0 ] && [ -f "$dest/x.ips" ] && [ -f "$dest/y.crash" ] && [ -f "$dest/z.ips" ] && [ ! -e "$dest/ignore.txt" ]; } && r=ok || r="rc=$rc, copied: $(listing)"
check ".ips, .crash and Retired/ reports copied, other files not" "$r"

# e: a filename with spaces
fixture e
echo 1 > "$d/My Test Process-2026-12-15 101010.ips"
run --wait 6 --since "$marker"
{ [ "$rc" = 0 ] && [ -f "$dest/My Test Process-2026-12-15 101010.ips" ]; } && r=ok || r="rc=$rc, copied: $(listing)"
check "a filename with spaces is copied" "$r"

# f: an existing report stops the wait early (settle), not the full --wait
fixture f
echo 1 > "$d/now.ips"
run --wait 30 --since "$marker"
{ [ "$rc" = 0 ] && [ -f "$dest/now.ips" ] && [ "$secs" -ge 2 ] && [ "$secs" -lt 10 ]; } && r=ok || r="rc=$rc secs=$secs"
check "an existing report settles after SETTLE_SECS, well under --wait 30" "$r"

# g: a known (pre-existing) report with a bumped mtime must not end the wait; the real one 4 s later is copied
fixture g
echo old > "$d/old-known.ips"; touch -t 202001010000 "$d/old-known.ips"
CRASH_DIRS="$d" "$collect" --list-names "$tmp/g/names" >/dev/null 2>&1
touch "$d/old-known.ips"   # ReportCrash bumps the old report's mtime after the marker
( sleep 4; echo real > "$d/real.ips" ) &
bg=$!
run --wait 12 --since "$marker" --known "$tmp/g/names"
wait "$bg"
{ [ "$rc" = 0 ] && [ -f "$dest/real.ips" ] && [ "$secs" -ge 4 ]; } && r=ok || r="rc=$rc secs=$secs, copied: $(listing)"
check "bumped known report does not end the wait; real report 4 s later is copied (elapsed >= 4)" "$r"

# h: the bumped known report is the only one: waits the full --wait
fixture h
echo old > "$d/old-known.ips"; touch -t 202001010000 "$d/old-known.ips"
CRASH_DIRS="$d" "$collect" --list-names "$tmp/h/names" >/dev/null 2>&1
touch "$d/old-known.ips"
run --wait 4 --since "$marker" --known "$tmp/h/names"
{ [ "$rc" = 0 ] && [ "$secs" -ge 4 ]; } && r=ok || r="rc=$rc secs=$secs"
check "bumped known report is the only one: waits the full --wait 4" "$r"

h1="$(hashes)"
if [ "$h0" != "$h1" ]; then echo "FAIL: scripts changed during the run (freeze rule)"; echo "$h1"; bad=$((bad + 1)); fi
if [ "$bad" = 0 ]; then echo "ALL PASS"; exit 0; fi
echo "FAILED: $bad case(s)"; exit 1
