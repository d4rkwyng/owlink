#!/bin/bash
# Scripts/release-zip-check.sh: checks that Scripts/release.sh will not rewrite
# the ZIP a prepared signed appcast describes (AJ-02). In a temporary copy of
# the scripts (so the real dist/ is never touched) it runs
# `release.sh --dry-run --skip-notarize` with an ad-hoc identity: with a
# dist/appcast.xml that has an item for the version and dist/Owlink-<v>.zip
# present, it must refuse (exit 1, ZIP untouched); with no appcast, an appcast
# for another version, or no ZIP yet, it must go on past that check.
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout, to show it
# failing against the unfixed script.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${OWLINK_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
# Fail closed: an empty $tmp would turn "$tmp/dist" into "/dist" (astra-202 family).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
want() { # name want-rc got-rc
    if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi
}
mkdir -p "$tmp/Sources/CedricCore"; cp -R "$ROOT/Scripts" "$tmp/Scripts"; cp "$ROOT/Sources/CedricCore/Version.swift" "$tmp/Sources/CedricCore/"
V=$(awk -F'"' '/static let source = "/ { print $2; exit }' "$tmp/Sources/CedricCore/Version.swift")
[ -n "$V" ] || { echo "FAIL no version in Version.swift"; exit 1; }
feed() { # file version
    cat > "$1" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>Owlink</title>
<item><title>$2</title><sparkle:version>$2</sparkle:version><sparkle:shortVersionString>$2</sparkle:shortVersionString>
<enclosure url="https://example.invalid/Owlink-$2.zip" length="5" type="application/octet-stream" sparkle:edSignature="AAAA"/></item>
</channel></rss>
XML
}
run() { # name want-rc : release.sh --dry-run --skip-notarize with an ad-hoc identity, in the temp copy (REAL=1: no --dry-run)
    local out rc dry=--dry-run
    [ "${REAL:-0}" = 0 ] || dry=
    # shellcheck disable=SC2086  # $dry is one word or none
    out="$(cd "$tmp" && CEDRIC_SIGN_ID=- CEDRIC_VERSION="$V" Scripts/release.sh $dry --skip-notarize --skip-launch-check 2>&1)"; rc=$?
    echo "$out" | awk '/release.sh:|Version:/ { print "       | " $0 }' | head -3
    LAST_OUT="$out"
    [ "$rc" != 0 ] && rc=1
    want "$1" "$2" "$rc"
}
reset() { rm -rf "$tmp/dist"; mkdir -p "$tmp/dist"; }
zip="$tmp/dist/Owlink-$V.zip"

reset; echo "signed bytes" > "$zip"; feed "$tmp/dist/appcast.xml" "$V"
run "AJ-02 prepared appcast for $V + its ZIP present -> refused" 1
grep -q "prepared appcast" <<<"$LAST_OUT" || { echo "FAIL the refusal does not say why"; fails=$((fails+1)); }
[ "$(cat "$zip")" = "signed bytes" ] || { echo "FAIL the ZIP was touched"; fails=$((fails+1)); }

# astra-644: the same without --dry-run, so a guard that works in dry runs only is seen. It is refused before
# anything is built; past the guard, a build in this copy (Scripts and Version.swift only) fails.
reset; echo "signed bytes" > "$zip"; feed "$tmp/dist/appcast.xml" "$V"
REAL=1 run "AJ-02 the same in a real run -> refused" 1
grep -q "prepared appcast" <<<"$LAST_OUT" || { echo "FAIL the real run's refusal does not say why"; fails=$((fails+1)); }
[ "$(cat "$zip")" = "signed bytes" ] || { echo "FAIL the real run touched the ZIP"; fails=$((fails+1)); }

# astra-97: a feed the app would turn updates off for.
reset
for bad in "https:///appcast.xml" "https://user@owlink.app/appcast.xml" "https://:443/a.xml"; do
    CEDRIC_SPARKLE_FEED_URL=$bad run "astra-97 feed $bad -> refused" 1
    grep -q "with a host" <<<"$LAST_OUT" || { echo "FAIL release.sh does not say what is wrong with $bad"; fails=$((fails+1)); }
    (cd "$tmp" && CEDRIC_SPARKLE_FEED_URL=$bad Scripts/bundle-app.sh 2>&1) | grep -q "with a host" \
        || { echo "FAIL bundle-app.sh takes the feed $bad"; fails=$((fails+1)); }
done
CEDRIC_SPARKLE_FEED_URL="https://updates.example.com:8443/a@b.xml" run "happy: a feed with a port and a path -> goes on" 0

reset; echo "signed bytes" > "$zip"; echo "<not xml" > "$tmp/dist/appcast.xml"
run "AJ-02 appcast present but unreadable + ZIP present -> refused (fail closed)" 1

reset; echo "old test zip" > "$zip"
run "happy: ZIP present, no prepared appcast -> goes on" 0
reset; echo "signed bytes" > "$zip"; feed "$tmp/dist/appcast.xml" "0.0.1-other"
run "happy: appcast lists another version only -> goes on" 0
reset; feed "$tmp/dist/appcast.xml" "$V"
run "happy: appcast for $V but no ZIP yet -> goes on" 0
exit $fails
