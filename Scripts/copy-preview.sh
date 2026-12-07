#!/bin/bash
# Scripts/copy-preview.sh DEST [--require-clean]
# Copies the Markdown preview's bundled assets (Resources/Preview) into DEST,
# git-TRACKED files only (astra-453): `ditto` of the whole folder also shipped a
# git-ignored stray (a .env, a scratch file) in the signed, notarized app.
# With --require-clean (a release build) it also fails if anything under
# Resources/Preview is modified, untracked or ignored, so an uncommitted edit to a
# tracked asset cannot ship either. Fails (non-zero, nothing half-claimed) when git
# cannot list the files or no tracked file is found.
# PREVIEW_SRC overrides the source folder (checks only).
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${1:?usage: copy-preview.sh DEST [--require-clean]}"
mode="${2:-}"
src="${PREVIEW_SRC:-Resources/Preview}"
fail() { echo "copy-preview.sh: $*" >&2; exit 1; }
list="$(mktemp)" && [ -n "$list" ] || fail "mktemp failed"
trap 'rm -f "$list"' EXIT
git ls-files -z -- "$src" > "$list" || fail "git ls-files failed for $src; refusing to copy an unchecked folder"
[ -s "$list" ] || fail "no git-tracked files under $src"
if [ "$mode" = "--require-clean" ]; then
    st="$(git status --porcelain --untracked-files=all --ignored -- "$src")" || fail "git status failed for $src"
    [ -z "$st" ] || fail "release build: $src is not clean (modified, untracked or ignored files would ship or be dropped silently):
$st"
elif [ -n "$mode" ]; then
    fail "unknown option $mode"
fi
mkdir -p "$dest"
while IFS= read -r -d '' f; do
    rel="${f#"$src"/}"
    mkdir -p "$dest/$(dirname "$rel")"
    cp -p "$f" "$dest/$rel" || fail "could not copy $f"
done < "$list"
