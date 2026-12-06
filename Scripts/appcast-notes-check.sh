#!/bin/bash
# Self-test for the release-notes link in the appcast (runs locally, needs no
# secrets): builds a one-item feed with Scripts/appcast-item.sh from a fixture
# zip and a THROWAWAY Ed25519 key made here, and checks that
#   1. the item has <sparkle:releaseNotesLink> = the tag's GitHub release page,
#   2. the feed's signature verifies (sign_update --verify, the check
#      appcast-item.sh and the workflow rely on),
#   3. changing one byte of the signed feed (the link) makes that fail,
#   4. an item made without --notes-url has no link (the option is optional).
# sign_update: $SPARKLE_SIGN_UPDATE, else the one SwiftPM fetched under
# .build/artifacts (run `swift package resolve`). Exit 1 on any failure.
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
ok() { echo "ok: $*"; }
bad() { echo "FAIL: $*" >&2; fail=1; }

SU=${SPARKLE_SIGN_UPDATE:-$(find .build/artifacts -maxdepth 5 -type f -path '*Sparkle*/bin/sign_update' 2>/dev/null | head -1)}
[ -n "$SU" ] && [ -x "$SU" ] || { echo "appcast-notes-check: no Sparkle sign_update (set SPARKLE_SIGN_UPDATE, or run swift package resolve)" >&2; exit 1; }

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
umask 077
head -c 32 /dev/urandom | base64 > "$W/key"      # a throwaway seed, never a real key
head -c 4096 /dev/urandom > "$W/Owlink-9.9.9.zip"  # the fixture update
ATTRS=$("$SU" --ed-key-file "$W/key" "$W/Owlink-9.9.9.zip" 2>/dev/null) || { echo "appcast-notes-check: sign_update could not sign the fixture" >&2; exit 1; }
SIG=$(sed -n 's/.*sparkle:edSignature="\([A-Za-z0-9+/=]*\)".*/\1/p' <<<"$ATTRS")
LEN=$(sed -n 's/.*length="\([0-9]*\)".*/\1/p' <<<"$ATTRS")
[ -n "$SIG" ] && [ -n "$LEN" ] || { echo "appcast-notes-check: no signature from sign_update" >&2; exit 1; }

NOTES=https://github.com/d4rkwyng/owlink/releases/tag/v9.9.9
URL=https://github.com/d4rkwyng/owlink/releases/download/v9.9.9/Owlink-9.9.9.zip
Scripts/appcast-item.sh --out "$W/with.xml" --sign-update "$SU" --version 9.9.9 --url "$URL" \
    --length "$LEN" --signature "$SIG" --notes-url "$NOTES" -- --ed-key-file "$W/key" >"$W/item.out" 2>&1 \
    || { cat "$W/item.out" >&2; echo "appcast-notes-check: appcast-item.sh failed" >&2; exit 1; }

NS=http://www.andymatuschak.org/xml-namespaces/sparkle
Q="/rss/channel/item[*[namespace-uri()='$NS' and local-name()='version' and .='9.9.9']]/*[namespace-uri()='$NS' and local-name()='releaseNotesLink']/text()"
GOT=$(xmllint --nonet --xpath "$Q" "$W/with.xml" 2>/dev/null || true)
if [ "$GOT" = "$NOTES" ]; then ok "the item for 9.9.9 has releaseNotesLink $NOTES"; else bad "releaseNotesLink is [$GOT], want [$NOTES]"; fi
if [ "$(xmllint --nonet --xpath "count(/rss/channel/item/*[namespace-uri()='$NS' and local-name()='releaseNotesLink'])" "$W/with.xml")" = 1 ]; then
    ok "exactly one releaseNotesLink"; else bad "not exactly one releaseNotesLink"; fi

if "$SU" --verify --ed-key-file "$W/key" "$W/with.xml" >/dev/null 2>&1; then ok "the signed feed verifies (sign_update --verify)"; else bad "the signed feed does not verify"; fi

# One byte after signing: tag v9.9.9 -> v9.9.8 in the link only.
sed 's#releases/tag/v9.9.9#releases/tag/v9.9.8#' "$W/with.xml" > "$W/edited.xml"
if cmp -s "$W/with.xml" "$W/edited.xml"; then bad "the one-byte edit changed nothing"
elif [ "$(cmp -l "$W/with.xml" "$W/edited.xml" | wc -l | tr -d ' ')" != 1 ]; then bad "the edit was not exactly one byte"
elif "$SU" --verify --ed-key-file "$W/key" "$W/edited.xml" >/dev/null 2>&1; then bad "a feed edited by one byte after signing STILL verifies"
else ok "a feed edited by one byte after signing fails verification"; fi

Scripts/appcast-item.sh --out "$W/without.xml" --sign-update "$SU" --version 9.9.9 --url "$URL" \
    --length "$LEN" --signature "$SIG" -- --ed-key-file "$W/key" >"$W/item2.out" 2>&1 || bad "appcast-item.sh without --notes-url failed"
if [ "$(xmllint --nonet --xpath "count(//*[local-name()='releaseNotesLink'])" "$W/without.xml" 2>/dev/null)" = 0 ]; then
    ok "without --notes-url there is no link"; else bad "a link appeared without --notes-url"; fi

[ $fail = 0 ] && echo "appcast-notes-check: passed"
exit $fail
