#!/bin/bash
# Scripts/perf-compare-check.sh: checks that Scripts/perf-compare.sh does not
# throw away the exit status of the checks it runs (astra-510). In a temporary
# copy of the scripts, with stub launch-speed-check.sh / perf-check.sh and stub
# apps, it must FAIL (exit 1, naming the tool and the exit code) when a tool
# exited non-zero on either side, even though metrics were printed, and pass
# when every run was clean. The real app never runs.
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout, to show it
# failing against the unfixed script.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${OWLINK_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
want() { # name want-rc got-rc
    if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi
}
mkdir -p "$tmp/t/Scripts" || exit 1
cp "$ROOT/Scripts/perf-compare.sh" "$tmp/t/Scripts/perf-compare.sh" || { echo "FAIL no perf-compare.sh in $ROOT"; exit 1; }
# Stubs: print the metrics perf-compare parses, exit with the code the environment asks for per side.
cat > "$tmp/t/Scripts/perf-check.sh" <<'S'
#!/bin/bash
echo "== many.txt (6200000 bytes)"
echo "  PASS open_total_ms = 120.0 (< 300)"
echo "  PASS type_start_median_ms = 4.0 (< 16)"
case "$1" in */B/*) exit "${STUB_PERF_RC_B:-0}";; *) exit "${STUB_PERF_RC_A:-0}";; esac
S
cat > "$tmp/t/Scripts/launch-speed-check.sh" <<'S'
#!/bin/bash
case "$*" in */B/*) exit "${STUB_LAUNCH_RC_B:-0}";; *) exit "${STUB_LAUNCH_RC_A:-0}";; esac
S
chmod +x "$tmp/t/Scripts/"*.sh
for side in A B; do mkdir -p "$tmp/$side/Owlink.app/Contents/MacOS"; printf '#!/bin/bash\nexit 0\n' > "$tmp/$side/Owlink.app/Contents/MacOS/Cedric"; chmod +x "$tmp/$side/Owlink.app/Contents/MacOS/Cedric"; done
run() { # name want-rc expect-text  (env STUB_* set by the caller)
    local out rc
    out="$(cd "$tmp/t" && PERF_COMPARE_MAX_LOAD=100000 bash Scripts/perf-compare.sh --rounds 2 "$tmp/A/Owlink.app" "$tmp/B/Owlink.app" 2>&1)"; rc=$?
    echo "$out" | tail -4 | sed 's/^/       | /'
    want "$1" "$2" "$rc"
    if [ -n "${3:-}" ] && ! grep -q -- "$3" <<<"$out"; then echo "FAIL $1: output does not say '$3'"; fails=$((fails+1)); fi
}
run "happy: every run clean -> pass" 0
STUB_PERF_RC_B=3 run "astra-510: candidate perf-check exited 3 after printing metrics -> FAIL" 1 "perf-check round 1 side B exited 3"
STUB_PERF_RC_A=1 run "astra-510: baseline perf-check exited 1 -> FAIL" 1 "perf-check round 1 side A exited 1"
STUB_LAUNCH_RC_B=2 run "astra-510: candidate launch-speed-check exited 2 -> FAIL" 1 "launch-speed-check round 1 side B exited 2"
[ "$fails" = 0 ] && echo "perf-compare-check: all ok" || echo "perf-compare-check: $fails FAILED"
exit "$fails"
