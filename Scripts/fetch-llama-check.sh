#!/bin/bash
# Scripts/fetch-llama-check.sh: ios/Scripts/fetch-llama.sh takes the framework Package.swift pins now, not one left from an
# earlier pin (astra-94). Runs in a made-up repo with made-up zips in SwiftPM's cache; nothing is downloaded.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
script="${FETCH_LLAMA_UNDER_CHECK:-$here/../ios/Scripts/fetch-llama.sh}"
d=$(mktemp -d) && [ -n "$d" ] && [ -d "$d" ] || { echo "FAIL mktemp -d failed; not continuing"; exit 1; }
trap 'rm -r "$d"' EXIT
bad=0
expect() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (got '$2', want '$3')"; bad=$((bad + 1)); fi; }
mkdir -p "$d/repo/ios/Scripts" "$d/home/Library/Caches/org.swift.swiftpm/artifacts" "$d/bin"
cp "$script" "$d/repo/ios/Scripts/fetch-llama.sh"
printf '#!/bin/sh\necho "no downloads in this check" >&2\nexit 1\n' > "$d/bin/curl"
chmod +x "$d/bin/curl" "$d/repo/ios/Scripts/fetch-llama.sh"
pin() { # $1 = build number: its zip in the cache, and Package.swift naming it
    local url="https://github.com/ggml-org/llama.cpp/releases/download/b$1/llama-b$1-xcframework.zip"
    local fw="$d/zip$1/build/llama.xcframework/ios-arm64/llama.framework"
    mkdir -p "$fw"; echo "build $1" > "$fw/llama"
    local zip; zip="$d/home/Library/Caches/org.swift.swiftpm/artifacts/$(echo "$url" | sed 's/[^A-Za-z0-9]/_/g')"
    [ -f "$zip" ] || (cd "$d/zip$1" && zip -qr "$zip" build && mv "$zip.zip" "$zip" 2>/dev/null)
    printf '            name: "llama",\n            url: "%s",\n            checksum: "%s"\n' "$url" "$(shasum -a 256 "$zip" | cut -d' ' -f1)" > "$d/repo/Package.swift"
}
fetch() { HOME="$d/home" PATH="$d/bin:$PATH" "$d/repo/ios/Scripts/fetch-llama.sh" > "$d/out" 2>&1; rc=$?; }
lib="$d/repo/ios/Vendor/llama.xcframework/ios-arm64/llama.framework/llama"
have() { cat "$lib" 2>/dev/null; }
pin 100; fetch
expect "the first fetch succeeds" "$rc" 0
expect "it is the pinned build" "$(have)" "build 100"
fetch
expect "the same pin again does nothing" "$rc:$(cat "$d/out")" "0:"
pin 200; fetch
expect "a new pin succeeds" "$rc" 0
expect "a new pin replaces the framework" "$(have)" "build 200"
rm "$lib.sha256" "$(dirname "$lib").sha256" 2>/dev/null
echo "from before the stamp" > "$lib"; fetch
expect "one from before the stamp is replaced" "$(have)" "build 200"
[ "$bad" = 0 ] && echo "=== fetch-llama-check: PASS" || echo "=== fetch-llama-check: $bad FAILED"
exit "$bad"
