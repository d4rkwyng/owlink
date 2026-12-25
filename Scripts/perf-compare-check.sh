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
# STUB_PERF_KIND_<side>: ok (default) | over (a metric over its absolute limit, as perf-check prints it,
# exit 1) | nometric (the app printed no metrics: "FAIL no metrics", exit 1) | missing (a metric never
# printed: "FAIL ... missing or not a number", exit 1).
cat > "$tmp/t/Scripts/perf-check.sh" <<'S'
#!/bin/bash
case "$1" in */B/*) kind="${STUB_PERF_KIND_B:-ok}"; rc="${STUB_PERF_RC_B:-0}";; *) kind="${STUB_PERF_KIND_A:-ok}"; rc="${STUB_PERF_RC_A:-0}";; esac
echo "== many.txt (6200000 bytes)"
case "$kind" in
  ok)       echo "  PASS open_total_ms = 120.0 (< 300)"; echo "  PASS type_start_median_ms = 4.0 (< 16)";;
  over)     echo "  FAIL open_total_ms = 450.0 (limit 300)"; echo "  PASS type_start_median_ms = 4.0 (< 16)"; echo "perf-check: FAILED" >&2; rc=1;;
  nometric) echo "  FAIL no metrics (crashed?)"; echo "perf-check: FAILED" >&2; rc=1;;
  missing)  echo "  PASS open_total_ms = 120.0 (< 300)"; echo "  FAIL idle_cpu_pct missing or not a number (got ''; limit 3)"; echo "perf-check: FAILED" >&2; rc=1;;
esac
exit "$rc"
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
# Baseline vs candidate failure kinds: the baseline over an absolute limit is only the comparison
# point; the baseline failing to measure, or the candidate over a limit, invalidates the run.
STUB_PERF_KIND_A=over run "astra-510: baseline over an absolute limit, candidate fine -> not INVALID" 0
STUB_PERF_KIND_A=nometric run "astra-510: baseline measured no metrics -> INVALID" 1 "perf-check round 1 side A exited 1"
STUB_PERF_KIND_A=missing run "astra-510: baseline metric missing -> INVALID" 1 "perf-check round 1 side A exited 1"
STUB_PERF_KIND_A=over STUB_PERF_KIND_B=over run "astra-510: candidate over an absolute limit -> INVALID" 1 "perf-check round 1 side B exited 1"
STUB_PERF_KIND_B=nometric run "astra-510: candidate measured no metrics -> INVALID" 1 "perf-check round 1 side B exited 1"
STUB_LAUNCH_RC_A=2 run "astra-510: baseline launch-speed-check exited 2 (it runs with no limits) -> INVALID" 1 "launch-speed-check round 1 side A exited 2"
# astra-643: --build with a baseline that does not build must stop, not compare the apps of an earlier build.
base="$tmp/home/GitHub/cedric-wt/baseline"; mkdir -p "$base/Scripts" || exit 1
printf '#!/bin/bash\nexit "${STUB_BUILD_RC_A:-0}"\n' > "$base/Scripts/bundle-app.sh"
printf '#!/bin/bash\nexit "${STUB_BUILD_RC_B:-0}"\n' > "$tmp/t/Scripts/bundle-app.sh"
chmod +x "$base/Scripts/bundle-app.sh" "$tmp/t/Scripts/bundle-app.sh"
build() { # name want-rc
    local rc
    (cd "$tmp/t" && HOME="$tmp/home" PERF_COMPARE_MAX_LOAD=100000 bash Scripts/perf-compare.sh --build --rounds 2 "$tmp/A/Owlink.app" "$tmp/B/Owlink.app" >/dev/null 2>&1); rc=$?
    want "$1" "$2" "$rc"
}
build "happy: --build, both build -> pass" 0
STUB_BUILD_RC_A=7 build "astra-643: --build, the baseline does not build -> stops" 7
STUB_BUILD_RC_B=8 build "astra-643: --build, the candidate does not build -> stops" 8
[ "$fails" = 0 ] && echo "perf-compare-check: all ok" || echo "perf-compare-check: $fails FAILED"
exit "$fails"
