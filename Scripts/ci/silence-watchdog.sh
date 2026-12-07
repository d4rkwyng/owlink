#!/bin/bash
# Scripts/ci/silence-watchdog.sh: run a command; if it prints NO output line
# for SECONDS, capture evidence, kill it and FAIL. It can only fail: the kill
# path exits 1 even when the command then exits 0.
#
#   Scripts/ci/silence-watchdog.sh [--first-test-limit S] [--evidence-dir DIR] [--evidence-cmd CMD] SECONDS -- cmd args...
#
# Two phases: until the first test line the limit is --first-test-limit
# (default: SECONDS), after it SECONDS. A test line is any line matching
# "Test Suite '...' started", "Test Case '...' started", "◇ Test ... started"
# or "Test run started". If no test line ever appears, the first-test limit
# applies throughout (a run with no test lines has not started tests).
# Only full lines reset the silence clock, not partial text without a newline,
# but partial text is kept and printed (bash 3.2 loses it on a read timeout, so
# the reader takes one character at a time).
#
# stdout and stderr of the command are merged onto this script's stdout.
# On silence, in this order:
#   1. DIR/last-lines.txt gets the last 40 output lines (DIR defaults to none),
#   2. CMD runs under bash with WATCHDOG_EVIDENCE_DIR=DIR, bounded to 150 s,
#   3. the command's whole process group gets TERM, then KILL after 5 s,
#   4. "::error::..." names the last started and last passed test,
#   5. exit 1.
# Otherwise the exit status is the command's own. No retry. No `timeout`
# (absent on macOS runners): perl and bash only.
set -u
dir=""; ecmd=""; first=""
while [ $# -gt 0 ]; do
    case "$1" in
        --first-test-limit) first="$2"; shift 2 ;;
        --evidence-dir) dir="$2"; shift 2 ;;
        --evidence-cmd) ecmd="$2"; shift 2 ;;
        *) break ;;
    esac
done
limit="${1:-}"; shift || true
case "$limit$first" in ''|*[!0-9]*) echo "usage: silence-watchdog.sh [--first-test-limit S] [--evidence-dir D] [--evidence-cmd C] SECONDS -- cmd..." >&2; exit 2 ;; esac
[ "${1:-}" = "--" ] && shift
[ -n "$first" ] || first="$limit"
[ $# -gt 0 ] || { echo "silence-watchdog: no command" >&2; exit 2; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/silence-watchdog.XXXXXX")" || exit 2
fifo="$tmp/out"
mkfifo "$fifo" || exit 2
trap 'rm -rf "$tmp"' EXIT

# Own process group (setpgrp, then exec keeps the pid), so the kill reaches
# the command's children. exec failure exits 127, never 0.
perl -e 'setpgrp(0,0); exec @ARGV or exit 127' "$@" >"$fifo" 2>&1 &
pid=$!
exec 3<"$fifo"

alive() { local s; s="$(ps -o stat= -p "$1" 2>/dev/null)"; [ -n "$s" ] && case "$s" in Z*) return 1 ;; esac; [ -n "$s" ]; }

ring=(); n=0; last_started="(none)"; last_passed="(none)"; seen=0
last=$SECONDS; silent=0; c=""; pending=""; checked=$SECONDS
emit() { # one finished line: print, keep in the ring, note test names
    printf '%s\n' "$1"
    ring[$((n % 40))]="$1"; n=$((n + 1))
    case "$1" in
        *"Test Suite '"*"' started"*|*"Test run started"*) seen=1 ;;
    esac
    case "$1" in
        *"Test Case '"*"' started"*|*"◇ Test "*" started"*) seen=1; last_started="$1" ;;
        *"Test Case '"*"' passed"*|*"✔ Test "*" passed"*) last_passed="$1" ;;
    esac
}
flush() { [ -n "$pending" ] && { emit "$pending"; pending=""; }; return 0; }
while :; do
    t0=$SECONDS; c=""; rc=0
    IFS= read -r -n 1 -t 1 c <&3 || rc=$?
    if [ "$rc" = 0 ]; then
        if [ -z "$c" ]; then emit "$pending"; pending=""; last=$SECONDS   # newline
        else pending="$pending$c"; fi
    else
        # Timeout or EOF (both status 1 in bash 3.2). At EOF read returns at
        # once: do not spin.
        [ "$SECONDS" = "$t0" ] && sleep 1
    fi
    # At most once a second: is the command gone? (A surviving grandchild
    # that keeps writing would otherwise hide it.)
    if [ "$SECONDS" != "$checked" ]; then
        checked=$SECONDS
        if ! alive "$pid"; then
            # Print what is still buffered, for at most 5 s, then finish.
            dl=$((SECONDS + 5))
            while [ "$SECONDS" -lt "$dl" ]; do
                c=""; IFS= read -r -n 1 -t 1 c <&3 || break
                if [ -z "$c" ]; then emit "$pending"; pending=""; else pending="$pending$c"; fi
            done
            flush
            break
        fi
    fi
    if [ "$seen" = 1 ]; then cur=$limit; else cur=$first; fi
    [ $((SECONDS - last)) -ge "$cur" ] && { silent=1; break; }
done

if [ "$silent" = 1 ]; then
    flush
    if [ -n "$dir" ]; then
        mkdir -p "$dir"
        {
            start=$(( n > 40 ? n - 40 : 0 ))
            i=$start
            while [ "$i" -lt "$n" ]; do printf '%s\n' "${ring[$((i % 40))]}"; i=$((i + 1)); done
        } > "$dir/last-lines.txt"
    fi
    if [ -n "$ecmd" ]; then
        WATCHDOG_EVIDENCE_DIR="$dir" perl -e 'alarm 150; exec @ARGV or exit 127' bash -c "$ecmd" >&2 || echo "silence-watchdog: evidence command failed or timed out" >&2
    fi
    kill -TERM -- "-$pid" 2>/dev/null
    i=0; while alive "$pid" && [ "$i" -lt 5 ]; do sleep 1; i=$((i + 1)); done
    alive "$pid" && { kill -KILL -- "-$pid" 2>/dev/null; sleep 1; }
    alive "$pid" || wait "$pid" 2>/dev/null
    if [ $((cur % 60)) = 0 ]; then span="$((cur / 60)) min"; else span="${cur} s"; fi
    if [ "$seen" = 1 ]; then
        echo "::error::ios-test silent for ${span} after ${last_started} (last passed: ${last_passed})"
    else
        echo "::error::ios-test silent for ${span} before the first test (no test line yet)"
    fi
    exit 1
fi

wait "$pid"
exit $?
