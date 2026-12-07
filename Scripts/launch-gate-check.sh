#!/bin/bash
# Scripts/launch-gate-check.sh: checks that Scripts/launch-check.sh fails closed
# on the app's exit status (AJ-04): an app that exits non-zero after the Quit
# event must FAIL with its code, never print "quit cleanly". Uses a stub
# executable as the app, a stub osascript (it only raises a flag file, which the
# stub app polls) and a `kill` shell function (a liveness probe via ps), so the
# real app, the real osascript and real signals are never involved.
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout, to show it
# failing against the unfixed script.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${OWLINK_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
# Fail closed: an empty $tmp would turn "$tmp/x" into "/x" (astra-202 family).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
outside="$(mktemp -d)" && [ -n "$outside" ] && [ -d "$outside" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
trap 'rm -rf "$tmp" "$outside"' EXIT
fails=0
want() { # name want-rc got-rc
    if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi
}
app="$tmp/Owlink.app"; mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CedricCheckBuild</key><true/></dict></plist>
PL
cat > "$app/Contents/MacOS/Cedric" <<'STUB'
#!/bin/bash
if [ "${CEDRIC_LLAMA_CHECK:-}" = 1 ]; then echo "llama: ok"; echo "dev hooks: ${STUB_HOOKS:-on}"; exit 0; fi
# Run until the (stub) Quit event raises the flag, save a session, exit with $STUB_EXIT.
while [ ! -e "$STUB_QUIT_FLAG" ]; do sleep 0.2; done
[ -n "${CEDRIC_SESSION_DIR:-}" ] && { mkdir -p "$CEDRIC_SESSION_DIR"; echo '{}' > "$CEDRIC_SESSION_DIR/session.json"; }
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$app/Contents/MacOS/Cedric"
# The stub's marker: a random token this script writes now. The release launch below is allowed by
# Scripts/check-isolation-lint.sh only because it runs a stub; stub_guard refuses anything else.
token="stub-$$-$RANDOM$RANDOM$RANDOM-$(date +%s)"
printf '%s\n' "$token" > "$app/Contents/.launch-gate-stub"
stub_guard() { # APP: 0 only for an app inside this script's own temp dir that carries this run's marker
    local real base m
    real="$(cd "$1" 2>/dev/null && pwd -P)" || { echo "launch-gate-check: refusing the release launch: $1 does not exist" >&2; return 1; }
    base="$(cd "$tmp" && pwd -P)"
    case "$real/" in
        "$base"/*) ;;
        *) echo "launch-gate-check: refusing the release launch: $1 ($real) is outside this script's temp dir $base" >&2; return 1 ;;
    esac
    m="$real/Contents/.launch-gate-stub"
    if [ -L "$m" ] || [ ! -f "$m" ] || [ "$(cat "$m")" != "$token" ]; then
        echo "launch-gate-check: refusing the release launch: $real has no stub marker written by this run (a real build must never get the release-gate opt-in here)" >&2; return 1
    fi
}
mkdir -p "$tmp/bin"
printf '#!/bin/bash\ntouch "$STUB_QUIT_FLAG"\n' > "$tmp/bin/osascript"; chmod +x "$tmp/bin/osascript"
kill() { if [ "${1:-}" = -0 ]; then ps -p "$2" > /dev/null 2>&1; else return 0; fi; }
export -f kill

run() { # name want-rc stub-exit [expect-text]
    local out rc
    rm -f "$tmp/quit.flag"
    out="$(cd "$ROOT" && PATH="$tmp/bin:$PATH" STUB_QUIT_FLAG="$tmp/quit.flag" STUB_EXIT="$3" Scripts/launch-check.sh --seconds 1 --runs 1 "$app" 2>&1)"; rc=$?
    echo "$out" | awk '/launch-check: (run|FAILED)/ { print "       | " $0 }'
    [ "$rc" != 0 ] && rc=1
    want "$1" "$2" "$rc"
    if [ -n "${4:-}" ] && ! grep -q -- "$4" <<<"$out"; then echo "FAIL $1: output does not contain '$4'"; fails=$((fails+1)); fi
}
# --release (the plutil marker check): a release bundle has no CedricCheckBuild key. macOS 15's plutil
# prints "Could not extract value..." on STDOUT and exits non-zero for a missing key; a stub does the same.
mkdir -p "$tmp/pl-missing" "$tmp/pl-present"
printf '#!/bin/bash\necho "$2/Contents/Info.plist: Could not extract value, error: No value at that key path or invalid key path: CedricCheckBuild"\nexit 1\n' > "$tmp/pl-missing/plutil"
printf '#!/bin/bash\necho true\nexit 0\n' > "$tmp/pl-present/plutil"
chmod +x "$tmp/pl-missing/plutil" "$tmp/pl-present/plutil"
run_release() { # name want-rc plutil-stub-dir [expect-text] [app-dir]
    local out rc app="${5:-$app}"
    rm -f "$tmp/quit.flag"
    stub_guard "$app" || { want "$1" "$2" 1; return; }
    out="$(cd "$ROOT" && PATH="$3:$tmp/bin:$PATH" STUB_HOOKS=off OWLINK_RELEASE_GATE=1 STUB_QUIT_FLAG="$tmp/quit.flag" STUB_EXIT=0 Scripts/launch-check.sh --release --seconds 1 --runs 1 "$app" 2>&1)"; rc=$?
    echo "$out" | awk '/launch-check: (run|FAILED|release)/ { print "       | " $0 }'
    [ "$rc" != 0 ] && rc=1
    want "$1" "$2" "$rc"
    if [ -n "${4:-}" ] && ! grep -q -- "$4" <<<"$out"; then echo "FAIL $1: output does not contain '$4'"; fails=$((fails+1)); fi
}
run_release "macOS 15 plutil (key missing: error text on stdout, exit 1) -> release accepted" 0 "$tmp/pl-missing" "quit cleanly"
run_release "plutil finds CedricCheckBuild (exit 0) -> release refused" 1 "$tmp/pl-present" "carries CedricCheckBuild=true"
run "happy: app exits 0 after Quit" 0 0 "quit cleanly"
run "AJ-04 app exits 3 after Quit -> FAIL with the code" 1 3 "exited 3"
# The guard: an app outside the temp dir, and a temp-dir app without this run's marker, are refused and never launched.
mkdir -p "$outside/Owlink.app/Contents/MacOS" "$tmp/nomark.app/Contents/MacOS"
for a in "$outside/Owlink.app" "$tmp/nomark.app"; do
    printf '#!/bin/bash\ntouch "%s/ran"\n' "$tmp" > "$a/Contents/MacOS/Cedric"; chmod +x "$a/Contents/MacOS/Cedric"
    cp "$app/Contents/Info.plist" "$a/Contents/Info.plist"
done
rm -f "$tmp/ran"
# The three exit-code cases below also pass WITHOUT the guard (a non-quitting
# stub fails the run with exit 1 anyway); the "no refused app was launched"
# check after them is what catches a missing guard.
run_release "guard: app outside the temp dir -> refused" 1 "$tmp/pl-missing" "" "$outside/Owlink.app"
run_release "guard: temp-dir app without the marker -> refused" 1 "$tmp/pl-missing" "" "$tmp/nomark.app"
ln -s "$outside/Owlink.app" "$tmp/link.app"
run_release "guard: symlink in the temp dir to an outside app -> refused" 1 "$tmp/pl-missing" "" "$tmp/link.app"
if [ -e "$tmp/ran" ]; then echo "FAIL guard: a refused app was launched"; fails=$((fails+1)); else echo "ok   guard: no refused app was launched"; fi
exit $fails
