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

# The release notes as the item's <description> (CDATA, from the CHANGELOG section as
# HTML), inside the signed feed; the workflow ships this and no link.
# shellcheck disable=SC2016  # the backticks are markdown
printf '### Fixed\n- **Bold** fix with `code` and <angle> & [a link](https://github.com/d4rkwyng/owlink).\n' | python3 Scripts/changelog-html.py > "$W/notes.html"
Scripts/appcast-item.sh --out "$W/desc.xml" --sign-update "$SU" --version 9.9.9 --url "$URL" \
    --length "$LEN" --signature "$SIG" --description-file "$W/notes.html" -- --ed-key-file "$W/key" >"$W/item3.out" 2>&1 \
    || { cat "$W/item3.out" >&2; echo "appcast-notes-check: appcast-item.sh failed with --description-file" >&2; exit 1; }
if grep -q '<description><!\[CDATA\[<h4>Fixed</h4>' "$W/desc.xml" && grep -q '<strong>Bold</strong>' "$W/desc.xml" \
    && [ "$(xmllint --nonet --xpath "count(//*[local-name()='releaseNotesLink'])" "$W/desc.xml")" = 0 ]; then
    ok "the item has the notes as a CDATA <description> and no link"; else bad "no CDATA description in the feed"; fi
if "$SU" --verify --ed-key-file "$W/key" "$W/desc.xml" >/dev/null 2>&1; then ok "the feed with a description verifies (sign_update --verify)"; else bad "the feed with a description does not verify"; fi
sed 's#<strong>Bold</strong>#<strong>Bolt</strong>#' "$W/desc.xml" > "$W/desc-edit.xml"
if [ "$(cmp -l "$W/desc.xml" "$W/desc-edit.xml" | wc -l | tr -d ' ')" != 1 ]; then bad "the description edit was not exactly one byte"
elif "$SU" --verify --ed-key-file "$W/key" "$W/desc-edit.xml" >/dev/null 2>&1; then bad "a feed with ONE byte of its description edited STILL verifies"
else ok "one byte edited inside the description fails verification"; fi
# The tag job's own verifier (Scripts/appcast-check.py) on this real sign_update feed.
PUBK=$(swift Scripts/sparkle-public-key.swift "$W/key") || bad "could not derive the fixture's public key"
if OUT=$(python3 Scripts/appcast-check.py "$W/desc.xml" 9.9.9 "$PUBK" "$W/Owlink-9.9.9.zip" 2>&1); then ok "appcast-check.py accepts the real signed feed ($OUT)"; else bad "appcast-check.py refused a real signed feed: $OUT"; fi
if python3 Scripts/appcast-check.py "$W/desc-edit.xml" 9.9.9 "$PUBK" "$W/Owlink-9.9.9.zip" >/dev/null 2>&1; then bad "appcast-check.py accepted the edited feed"; else ok "appcast-check.py refuses the one-byte-edited feed"; fi
# What follows the signature comment (astra-642): sign_update writes "-->" + one "\n"; nothing else may.
echo "feed tail as generated (tail -c 64):"; tail -c 64 "$W/desc.xml" | xxd
if [ "$(tail -c 4 "$W/desc.xml" | xxd -p)" = 2d2d3e0a ]; then ok "the generated feed ends with \"-->\" and exactly one newline"; else bad "the generated feed does not end with -->\\n"; fi
tail_case() { # NAME WANT(accept|refuse) TRAILING-BYTES(printf format) [STRIP-LAST-NEWLINE]
    local f="$W/tail-$1.xml"
    if [ -n "${4-}" ]; then head -c "$(( $(wc -c < "$W/desc.xml") - 1 ))" "$W/desc.xml" > "$f"; else cp "$W/desc.xml" "$f"; fi
    printf "$3" >> "$f"
    if python3 Scripts/appcast-check.py "$f" 9.9.9 "$PUBK" "$W/Owlink-9.9.9.zip" >/dev/null 2>&1; then got=accept; else got=refuse; fi
    if [ "$got" = "$2" ]; then ok "appcast-check.py ${got}s a signed feed with $1 after the signature comment"; else bad "appcast-check.py ${got}ed a signed feed with $1 after the signature comment (want $2)"; fi
}
tail_case "no extra bytes (one newline)" accept ''
tail_case "no trailing newline" accept '' strip
tail_case "a no-break space (C2 A0)" refuse '\xc2\xa0'
tail_case "a stray x" refuse 'x'
tail_case "a second newline" refuse '\n'
tail_case "a non-UTF-8 byte (FF)" refuse '\xff'

# --- CDATA safety of the <description> ---
# desc_text FEED -> prints the parsed <description> text, and "ELEMENTS=n" for child elements in it.
cat > "$W/desc.py" <<'PY'
import sys, xml.etree.ElementTree as ET
d = open(sys.argv[1], "rb").read()
body = d[:d.rfind(b"<!-- sparkle-signatures:")]
root = ET.fromstring(body)
desc = root.find("./channel/item/description")
kids = len(list(desc)) + len(list(root.iter("script")))
open(sys.argv[2], "w", encoding="utf-8").write(desc.text)
print(f"ELEMENTS={kids}")
PY
cdata_case() { # NAME HTMLFILE SED-EXPRESSION(one byte) : feed it, then parsed text == file text, no elements, verifies, one-byte edit fails
    local name=$1 html=$2 edit=$3 feed="$W/cd-$1.xml"
    if ! Scripts/appcast-item.sh --out "$feed" --sign-update "$SU" --version 9.9.9 --url "$URL" --length "$LEN" --signature "$SIG" \
        --description-file "$html" -- --ed-key-file "$W/key" >"$W/cd.out" 2>&1; then
        bad "$name: appcast-item.sh failed: $(tail -2 "$W/cd.out" | tr '\n' ' ')"; return
    fi
    local res; res=$(python3 "$W/desc.py" "$feed" "$W/cd-$name.txt" 2>&1) || { bad "$name: the feed is not well-formed XML: $res"; return; }
    if [ "$res" = "ELEMENTS=0" ] && [ "$(cat "$W/cd-$name.txt")" = "$(python3 -c 'import sys;print(open(sys.argv[1],encoding="utf-8").read().strip())' "$html")" ]; then
        ok "$name: well-formed XML, the parsed description text equals the original, no element node inside it"
    else bad "$name: parsed text differs or has elements ($res)"; fi
    if "$SU" --verify --ed-key-file "$W/key" "$feed" >/dev/null 2>&1; then ok "$name: the signed feed verifies"; else bad "$name: the signed feed does not verify"; fi
    sed "$edit" "$feed" > "$W/cd-$name-edit.xml"
    if [ "$(cmp -l "$feed" "$W/cd-$name-edit.xml" | wc -l | tr -d ' ')" != 1 ]; then bad "$name: the edit was not exactly one byte"
    elif "$SU" --verify --ed-key-file "$W/key" "$W/cd-$name-edit.xml" >/dev/null 2>&1; then bad "$name: a one-byte edit inside the description STILL verifies"
    else ok "$name: a one-byte edit inside the description fails verification"; fi
}
# (a) CHANGELOG bullets through the real renderer: both are escaped, so neither can end or leave the CDATA.
# shellcheck disable=SC2016  # markdown
printf -- '### Fixed\n- ZZ1 a bullet with ]]> in it\n- <script>alert(1)</script> stays text\n' | python3 Scripts/changelog-html.py > "$W/cd-a.html"
cdata_case changelog-bullets "$W/cd-a.html" 's/alert(1)/alert(2)/'
# (b) raw HTML that holds "]]>" and a script element literally (not from the renderer): split, never refused.
printf '<p>raw ZZ1 ]]> and <script>alert(1)</script> text</p>\n' > "$W/cd-b.html"
cdata_case raw-cdata-end-and-script "$W/cd-b.html" 's/ZZ1/ZZ2/'

[ $fail = 0 ] && echo "appcast-notes-check: passed"
exit $fail
