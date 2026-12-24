#!/bin/bash
# 3D model tabs (.stl, .3mf), end to end, in the running app
# (ModelCheck.swift): makes its own files, opens them, checks the status
# bar, turning, zoom, Open as Text, reload after another program saves,
# Reopen Closed Tab, a damaged file, a 980,000-triangle STL, and that no
# file is written. Then it relaunches and checks the tabs come back, the
# unselected one not loaded until shown. Throwaway session.
#
#   Scripts/model-check.sh [--out DIR] [APP]     default "dist/Owlink.app"
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${TMPDIR:-/tmp}/cedric-model-check
APP="dist/Owlink.app"
while [ $# -gt 0 ]; do
    case "$1" in
        --out) OUT=$2; shift ;;
        *) APP=$1 ;;
    esac
    shift
done
BIN="$APP/Contents/MacOS/Cedric"
[ -x "$BIN" ] || { echo "no app at $APP: run Scripts/bundle-app.sh first" >&2; exit 1; }
. Scripts/check-env.sh
cedric_require_check_build "$APP"
mkdir -p "$OUT"
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cedric_isolate "$W"
export CEDRIC_SESSION_DIR="$W/session" CEDRIC_IMAGE_DIR="$W/models" CEDRIC_CHECK_OUT="$OUT" CEDRIC_THEME=${CEDRIC_THEME:-dark}
fail=0
run() { # name, extra env...
    local name=$1; shift
    echo "== $name"
    if ! env "$@" CEDRIC_CHECK=$name perl -e 'alarm 120; exec @ARGV' "$BIN" -ApplePersistenceIgnoreState YES 2>/dev/null \
        | grep -E "^check:" | tee "$OUT/$name.txt"; then fail=1; fi
    grep -q "check: done .* 0 failed" "$OUT/$name.txt" || { echo "model-check: $name FAILED" >&2; fail=1; }
}
# First run: no restore, but the session is saved (for the second).
run model CEDRIC_NO_RESTORE=1
run modelrestore CEDRIC_NO_SESSION_SAVE=1
echo "model-check: $(cat "$OUT"/model.txt "$OUT"/modelrestore.txt | grep -c 'check: PASS') passed, $(cat "$OUT"/model.txt "$OUT"/modelrestore.txt | grep -c 'check: FAIL') failed; pictures in $OUT"
exit $fail
