#!/bin/bash
# Reflow Paragraph check: Text › Text Tools › Reflow Paragraph (⌃⌘H) driven
# through the menu in a check build (CEDRIC_CHECK=reflow,
# Sources/CedricApp/ReflowCheck.swift): the caret's paragraph is filled to
# Settings › Writing's Readable Width column, one Undo puts it back, a
# selection fills every paragraph it touches, a blank line does nothing, a
# list and a quote keep their markers, and no shortcut clashes. Throwaway
# session; needs a GUI session (works with the screen locked).
#
#   Scripts/reflow-check.sh [APP]     default "dist/Owlink.app" (a check build: Scripts/bundle-app.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
APP=${1:-dist/Owlink.app}
APP=${APP%/}
BIN="$APP/Contents/MacOS/Cedric"
[ -x "$BIN" ] || { echo "no app at $APP: run Scripts/bundle-app.sh first" >&2; exit 1; }
. Scripts/check-env.sh
cedric_require_check_build "$APP"
W=$(mktemp -d "${TMPDIR:-/tmp}/cedric-reflow.XXXXXX")
trap 'rm -rf "$W"' EXIT
cedric_isolate "$W"
export CEDRIC_SESSION_DIR="$W/session" CEDRIC_NO_RESTORE=1 CEDRIC_NO_SESSION_SAVE=1 CEDRIC_CHECK_OUT="$W/out"
out=$(env CEDRIC_CHECK=reflow perl -e 'alarm 120; exec @ARGV' "$BIN" -ApplePersistenceIgnoreState YES 2>/dev/null || true)
echo "$out" | grep -E "^check:" || true
echo "$out" | grep -q "check: done .* 0 failed" || { echo "reflow-check: FAILED (a FAIL line, or no result)" >&2; exit 1; }
echo "reflow-check: PASS"
