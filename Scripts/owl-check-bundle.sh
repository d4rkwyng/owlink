#!/bin/bash
# Bundled-resources check: runs the app inside a bundle-app.sh build with
# CEDRIC_OWL_CHECK_RESOURCES=1 (OwlResourcesCheck.swift) and fails unless the
# owl art (every pose and strip) and AI/models.json, with a default model,
# are found in the bundle's own Contents/Resources. It catches a bundle-app.sh
# change that stops copying them, and a lookup that falls back to a source path.
#
#   Scripts/owl-check-bundle.sh [--no-build] [PATH.app]
#       Default: builds a CHECKS-release bundle with bundle-app.sh (ad-hoc
#       signed, host architecture) into dist/checks/ and checks that. PATH.app
#       checks an existing check build and skips the build. Runs the app's
#       own executable, so it needs a Mac that can launch it (the CI runner;
#       never the geonosis host: a VM or CI only).
#   Scripts/owl-check-bundle.sh --absent PATH.app
#       The converse, for a true --release app: it must NOT contain the
#       CEDRIC_OWL_CHECK_RESOURCES switch (it is compiled under CEDRIC_CHECKS
#       only). Static, never launches the app.
#
# NOT covered: the AI and chat sections of owl-check (a release build has no
# fake AI), and the true --release binary itself (the lookup code is shared,
# but this runs a CHECKS-release build of it).
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "${1:-}" = "--absent" ]; then
    APP=${2:?usage: owl-check-bundle.sh --absent PATH.app}
    EXE=$(find "$APP/Contents/MacOS" -type f -perm -u+x | head -1)
    [ -n "$EXE" ] || { echo "owl-check-bundle: no executable in $APP/Contents/MacOS" >&2; exit 2; }
    if LC_ALL=C grep -aq "CEDRIC_OWL_CHECK_RESOURCES" "$EXE"; then
        echo "owl-check-bundle: FAIL $EXE contains CEDRIC_OWL_CHECK_RESOURCES (a release build must not)" >&2
        exit 1
    fi
    if ! LC_ALL=C grep -aq "CEDRIC_LLAMA_CHECK" "$EXE"; then
        echo "owl-check-bundle: FAIL $EXE has no CEDRIC_LLAMA_CHECK (control string): the absence above proves nothing" >&2
        exit 1
    fi
    echo "owl-check-bundle: ok $EXE has no CEDRIC_OWL_CHECK_RESOURCES (control CEDRIC_LLAMA_CHECK present)"
    exit 0
fi

BUILD=1
APP=dist/checks/Owlink.app
while [ $# -gt 0 ]; do
    case "$1" in
        --no-build) BUILD=0 ;;
        -*) echo "owl-check-bundle: unknown option $1" >&2; exit 2 ;;
        *) APP=$1; BUILD=0 ;;
    esac
    shift
done
[ $BUILD = 1 ] && Scripts/bundle-app.sh --out dist/checks
[ -d "$APP" ] || { echo "owl-check-bundle: no app at $APP" >&2; exit 2; }
EXE=$(find "$APP/Contents/MacOS" -type f -perm -u+x | head -1)
[ -n "$EXE" ] || { echo "owl-check-bundle: no executable in $APP/Contents/MacOS" >&2; exit 2; }

. Scripts/check-env.sh
cedric_require_check_build "$APP"
OUT=$(mktemp -d -t cedric-owl-bundle)
trap 'rm -rf "$OUT"' EXIT
cedric_isolate "$OUT"
set +e
env -u CEDRIC_OWL_DIR CEDRIC_OWL_CHECK_RESOURCES=1 CEDRIC_NO_RESTORE=1 CEDRIC_NO_SESSION_SAVE=1 \
    CEDRIC_SESSION_DIR="$OUT/session" "$EXE" > "$OUT/out.txt" 2>&1
rc=$?
set -e
cat "$OUT/out.txt"
if [ $rc -ne 0 ] || ! grep -q '^owlresources: PASS' "$OUT/out.txt"; then
    echo "owl-check-bundle: FAIL (exit $rc) $APP" >&2
    exit 1
fi
echo "owl-check-bundle: ok $APP"
