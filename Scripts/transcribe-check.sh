#!/bin/bash
# Transcribe to Text with Apple's own transcriber, in the running app.
# Not part of verify.sh: it needs macOS 26 or later on Apple silicon with
# the English speech model installed, which CI's Macs lack.
#
#   Scripts/transcribe-check.sh [APP] [MEDIA_FILE...]
#
# Without files it transcribes speech made with `say`. The app is started
# through Launch Services, as from the Finder, so that macOS holds the app
# itself (not this terminal) to its privacy rules. A second run asks for
# French; where that model isn't installed, Owlink must ask before it
# downloads, and the check answers Cancel. Nothing is downloaded.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=${1:-dist/Owlink.app}; [ $# -eq 0 ] || shift
. Scripts/check-env.sh
cedric_require_check_build "$APP"
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cedric_isolate "$W"
OUT=${CEDRIC_CHECK_OUT:-$W/out}
mkdir -p "$OUT"
if [ $# -eq 0 ]; then
    # About two minutes of speech, so there is time to see progress and cancel.
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
        echo "This is a text editor for the Mac. It listens to a recording and writes down what was said. Nothing is sent anywhere. A text editor should never lose your words."
    done | say -v Samantha -o "$W/speech.m4a"
    set -- "$W/speech.m4a"
fi
# Copies: opening a file puts it in Open Recent, which leaves out files
# that no longer exist.
mkdir "$W/media"
media=()
for f in "$@"; do cp "$f" "$W/media/"; media+=("$W/media/$(basename "$f")"); done
fail=0
run() { # NAME ASK LANGUAGE FILES
    local name=$1 ask=$2 lang=$3; shift 3
    echo "== $name"
    perl -e 'alarm 300; exec @ARGV' open -n -W -g --stdout "$W/$name.txt" --stderr /dev/null \
        --env CEDRIC_CHECK=transcribe --env "CEDRIC_CHECK_ASK=$ask" --env "CEDRIC_CHECK_MEDIA=$(printf '%s\n' "$@")" \
        --env "CEDRIC_REPLACE_UNDO_DIR=$CEDRIC_REPLACE_UNDO_DIR" --env "CEDRIC_SESSION_DIR=$W/session" \
        --env CEDRIC_NO_RESTORE=1 --env CEDRIC_NO_SESSION_SAVE=1 --env "CEDRIC_CHECK_OUT=$OUT" \
        "$APP" --args -ApplePersistenceIgnoreState YES -AppleLanguages "($lang)" || fail=1
    grep "^check:" "$W/$name.txt" || true
    grep -q "check: done .* 0 failed" "$W/$name.txt" || { echo "transcribe-check: $name FAILED" >&2; fail=1; }
}
run transcribe 0 en-US "${media[@]}"
run ask 1 fr-FR "${media[0]}"
exit $fail
