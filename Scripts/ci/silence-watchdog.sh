#!/bin/bash
# Scripts/ci/silence-watchdog.sh: run a command; if it prints NO output line
# for SECONDS, capture evidence, kill it and FAIL. It can only fail: the kill
# path exits 1 even when the command then exits 0.
#
#   Scripts/ci/silence-watchdog.sh [--evidence-dir DIR] [--evidence-cmd CMD] SECONDS -- cmd args...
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
dir=""; ecmd=""
while [ $# -gt 0 ]; do
    case "$1" in
        --evidence-dir) dir="$2"; shift 2 ;;
        --evidence-cmd) ecmd="$2"; shift 2 ;;
        *) break ;;
    esac
done
limit="${1:-}"; shift || true
case "$limit" in ''|*[!0-9]*) echo "usage: silence-watchdog.sh [--evidence-dir D] [--evidence-cmd C] SECONDS -- cmd..." >&2; exit 2 ;; esac
[ "${1:-}" = "--" ] && shift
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

ring=(); n=0; last_started="(none)"; last_passed="(none)"
last=$SECONDS; silent=0; line=""
while :; do
    if IFS= read -r -t 1 line <&3; then
        printf '%s\n' "$line"
        last=$SECONDS
        ring[$((n % 40))]="$line"; n=$((n + 1))
        case "$line" in
            *"Test Case '"*"' started"*|*"◇ Test "*" started"*) last_started="$line" ;;
            *"Test Case '"*"' passed"*|*"✔ Test "*" passed"*) last_passed="$line" ;;
        esac
        continue
    fi
    # Timeout (status > 128) or EOF (status 1).
    if ! alive "$pid"; then
        # Command is gone: print what is still buffered, then finish.
        while IFS= read -r -t 1 line <&3; do printf '%s\n' "$line"; done
        break
    fi
    [ $((SECONDS - last)) -ge "$limit" ] && { silent=1; break; }
done

if [ "$silent" = 1 ]; then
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
    if [ $((limit % 60)) = 0 ]; then span="$((limit / 60)) min"; else span="${limit} s"; fi
    echo "::error::ios-test silent for ${span} after ${last_started} (last passed: ${last_passed})"
    exit 1
fi

wait "$pid"
exit $?
