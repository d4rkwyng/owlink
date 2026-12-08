#!/bin/bash
# Scripts/ios-gate-check.sh: checks that the iOS gate's screenshot step fails
# closed (AJ-06): an export that yields 0 images (or the wrong number, or no
# manifest) must FAIL, never read as "nothing changed". Builds temporary
# inputs only; runs no simulator, no xcodebuild and no app.
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout's Scripts/
# (used to show the check failing against the unfixed scripts).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
S="${OWLINK_SCRIPTS_ROOT:-$here}"
# Fail closed: an empty $tmp would turn "$tmp/x" into "/x" (astra-202 family).
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
want() { # name want-rc got-rc
    if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi
}
png() { python3 -I - "$1" "$2" <<'PY'
import struct, sys, zlib
w = h = 4
shade = int(sys.argv[2])
raw = b"".join(b"\x00" + bytes([shade, shade, shade]) * w for _ in range(h))
def chunk(k, d): return struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d) & 0xffffffff)
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
PY
}
# run_import ATT OUT DEVICE EXPECTED: the fixed importer, or (unfixed tree) the
# heredoc importer that ios-gate.sh carried inline, which knows no count.
run_import() {
    if [ -f "$S/ios-gate-import.py" ]; then
        python3 -I "$S/ios-gate-import.py" "$1" "$2" "$3" "$4"
    else
        awk "/^[[:space:]]*python3 -I - .*<<'EOF'/{f=1;next} /^EOF\$/{f=0} f" "$S/ios-gate.sh" > "$tmp/old-import.py"
        [ -s "$tmp/old-import.py" ] || { echo "no inline importer found in ios-gate.sh" >&2; return 99; }
        python3 -I "$tmp/old-import.py" "$1" "$2" "$3"
    fi
}
mkatt() { # dir count: an exported-attachments folder with <count> gate images
    local d=$1 n=$2 i att=""
    mkdir -p "$d"
    for i in $(seq 1 "$n"); do [ "$n" -ge 1 ] || break; png "$d/EXP-$i.png" $((i * 40)); att="$att{\"suggestedHumanReadableName\":\"gate-$i-screen_0_ABCD-1234.png\",\"exportedFileName\":\"EXP-$i.png\"},"; done
    echo "[{\"attachments\":[${att%,}]}]" > "$d/manifest.json"
}

echo "-- importer"
mkatt "$tmp/a6" 6; mkdir -p "$tmp/o6"
run_import "$tmp/a6" "$tmp/o6" gate-iphone 6; want "happy: 6 exported, 6 expected" 0 $?
[ "$(ls "$tmp/o6" | wc -l | tr -d ' ')" = 6 ] || { echo "FAIL happy path copied the wrong number of files"; fails=$((fails+1)); }
mkatt "$tmp/a0" 0; mkdir -p "$tmp/o0"
run_import "$tmp/a0" "$tmp/o0" gate-iphone 6; want "AJ-06 export produced 0 images -> FAIL" 1 $?
mkatt "$tmp/a3" 3; mkdir -p "$tmp/o3"
run_import "$tmp/a3" "$tmp/o3" gate-iphone 6; want "AJ-06 export produced 3 of 6 images -> FAIL" 1 $?
mkdir -p "$tmp/anone" "$tmp/onone"
run_import "$tmp/anone" "$tmp/onone" gate-iphone 6; want "AJ-06 no manifest.json (export failed) -> FAIL" 1 $?

echo "-- pixdiff"
mkdir -p "$tmp/prev" "$tmp/cur" "$tmp/empty"
for i in 1 2; do png "$tmp/prev/gate-iphone-$i.png" $((i * 40)); png "$tmp/cur/gate-iphone-$i.png" $((i * 40)); done
python3 -I "$S/ios-gate-pixdiff.py" "$tmp/prev" "$tmp/cur" 2.0 > "$tmp/pd.out" 2>&1; want "happy: identical images -> pass" 0 $?
python3 -I "$S/ios-gate-pixdiff.py" "$tmp/prev" "$tmp/empty" 2.0 > "$tmp/pd.out" 2>&1; rc=$?
tail -n 2 "$tmp/pd.out"; want "AJ-06 0 current images over a baseline of 2 -> FAIL" 1 $rc
exit $fails
