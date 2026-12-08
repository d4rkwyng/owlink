#!/bin/bash
# Scripts/perf-gate-check.sh: checks that Scripts/perf-check.sh fails closed
# (AJ-07): a metric that never arrived, or an app that exits non-zero, must
# FAIL (naming the metric / the exit code), and a complete in-limit run must
# pass. Uses a stub executable as the "app" and a stub perl (so the real perl
# and the real app never run); builds temporary inputs only.
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout (its
# Scripts/perf-check.sh and Scripts/check-env.sh), to show it failing against
# the unfixed script.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${OWLINK_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
# Fail closed: an empty $tmp would turn "$tmp/x" into "/x" (astra-202 family).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
want() { # name want-rc got-rc
    if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi
}
# A stub "app": a check-build bundle whose Cedric prints $STUB_OUT and exits $STUB_RC.
app="$tmp/Owlink.app"; mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CedricCheckBuild</key><true/></dict></plist>
PL
printf '#!/bin/bash\ncat "$STUB_OUT"\nexit "${STUB_RC:-0}"\n' > "$app/Contents/MacOS/Cedric"; chmod +x "$app/Contents/MacOS/Cedric"
# The script wraps the app in `perl -e 'alarm 120; exec @ARGV'`: this stub just runs the command.
mkdir -p "$tmp/bin"; printf '#!/bin/bash\nshift 2\nexec "$@"\n' > "$tmp/bin/perl"; chmod +x "$tmp/bin/perl"

good="$tmp/good.txt"
cat > "$good" <<'M'
perf: opened
metric open_total_ms=120.0
metric type_start_median_ms=4.0
metric type_middle_median_ms=5.0
metric type_end_median_ms=6.0
metric scroll_max_ms=20.0
metric scroll_backsteps=0.0
metric idle_cpu_pct=1.0
M
run() { # name want-rc metrics-file stub-rc [expect-text]
    local out rc
    out="$(cd "$ROOT" && PATH="$tmp/bin:$PATH" STUB_OUT="$3" STUB_RC="$4" Scripts/perf-check.sh "$app" 2>&1)"; rc=$?
    echo "$out" | awk '/FAIL|PASS|perf-check/ { print "       | " $0 }' | head -6
    if [ "$2" = 0 ]; then want "$1" 0 $((rc != 0)) ; else
        [ "$rc" != 0 ] && rc=1
        want "$1" 1 "$rc"
    fi
    if [ -n "${5:-}" ] && ! grep -q -- "$5" <<<"$out"; then echo "FAIL $1: output does not name '$5'"; fails=$((fails+1)); fi
}
run "happy: all metrics present and in limits" 0 "$good" 0
grep -v '^metric type_middle_median_ms' "$good" > "$tmp/no-middle.txt"
run "AJ-07 type_middle_median_ms missing -> FAIL naming it" 1 "$tmp/no-middle.txt" 0 type_middle_median_ms
grep -v '^metric idle_cpu_pct' "$good" > "$tmp/no-idle.txt"
run "AJ-07 idle_cpu_pct missing (idle sample never arrived) -> FAIL naming it" 1 "$tmp/no-idle.txt" 0 idle_cpu_pct
grep -v '^metric scroll_max_ms' "$good" > "$tmp/no-scroll.txt"
run "AJ-07 scroll_max_ms missing -> FAIL naming it" 1 "$tmp/no-scroll.txt" 0 scroll_max_ms
run "AJ-07 all metrics printed but the app exited 3 -> FAIL" 1 "$good" 3 "exited 3"
exit $fails
